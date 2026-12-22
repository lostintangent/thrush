// Rebuild reference states from the recorded PTY events. See shell-and-vim/README.md.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import { applyPalette, reference as pinned, source, terminal, write } from './reference.mjs';
import { Pool as StatePool, pack } from './conformance/state.mjs';
import { create, state } from './conformance/xterm.mjs';
import { pointerInput, encodePointer } from './workflows/pointer.mjs';
import { hardwareKeys } from './workflows/hardware-keys.mjs';

const { evaluateKeyboardEvent } = await source('common/input/Keyboard');
const { bracketTextForPaste, prepareTextForTerminal } = await source('browser/Clipboard');
// Every terminal answers color queries with the browser package's own report handler and theme service.
const reference = {...pinned, colorReports:'@xterm/xterm CoreBrowserTerminal._handleColorEvent and ThemeService'};
const utf8 = s => Buffer.from(s, 'utf8');
const base64 = bytes => Buffer.from(bytes).toString('base64');
const focusReports = new Set(['\x1b[I', '\x1b[O']);
// The reference doesn't answer XTVERSION. Thrush answers with its name, as
// Tests/ThrushConformanceTests/ReferenceDefects.json records, so the recordings carry its answer too.
const versionReply = '\x1bP>|Thrush\x1b\\';
const sha256 = bytes => createHash('sha256').update(bytes).digest('hex');
// A short shell transcript whose reads split a mode, a query, a UTF-8 scalar and a string terminator.
// The offsets are its delivery schedule, in microseconds from attach.
function firstBytes() {
  const events = [];
  const output = (offsetMicroseconds, name, bytes, pressUp = false) => {
    events.push({name, offsetMicroseconds, bytes:base64(typeof bytes === 'string' ? utf8(bytes) : bytes), checkpoint:true});
    if (pressUp) events.push({name:'Press Up', offsetMicroseconds, action:{kind:'key', value:'up'}});
  };
  output(0, 'Shell prompt', 'thrush$ ', true);
  output(2000, 'Begin cursor mode', '\x1b[?1');
  output(2200, 'Enable cursor mode', 'h', true);
  output(4000, 'Begin cursor query', '\x1b[6');
  output(5000, 'Answer cursor query', 'n');
  output(6000, 'Disable cursor mode', '\x1b[?1l', true);
  output(8000, 'Colored output', '\r\n\x1b[32mcaf');
  output(8100, 'Begin UTF-8 scalar', [0xc3]);
  output(8200, 'Finish UTF-8 scalar', [0xa9, ...utf8('\x1b[0m')]);
  output(9000, 'Backspace and overwrite', 'x\b!');
  output(10000, 'Unknown CSI and OSC', '\x1b[999z\x1b]777;hidden');
  output(10200, 'Begin string terminator', '\x1b');
  output(10400, 'Finish string and query', '\\>\x1b[6n');
  output(12000, 'Carriage return', '\rC');
  output(13000, 'Line feed and query', '\n$ \x1b[6n');
  return {name:'first-bytes', columns:80, rows:24, events};
}
// The recorded Vim session, seen by a client that detaches while Vim shows its edited buffer, then resumes. A new
// terminal takes a server's replay of that screen, which workflows/README.md describes, then the rest of the session.
async function vimResume() {
  const session = await capture('shell-and-vim/vim-edit');
  const at = session.events.findIndex(event => event.name === 'Restored alternate grid');
  const {offsetMicroseconds} = session.events[at], away = 250_000, id = 'r5-vim';
  const later = event => ({...event, offsetMicroseconds:event.offsetMicroseconds + away,
    ...(event.replyOffsetMicroseconds !== undefined && {replyOffsetMicroseconds:event.replyOffsetMicroseconds + away})});
  const replay = await readFile(new URL('workflows/vim-resume.replay', import.meta.url));
  return {...session, name:'vim-resume', events:[...session.events.slice(0, at),
    {...session.events[at], name:'Vim before detach'},
    {name:'Vim detached', offsetMicroseconds, lifecycle:{type:'detach', id}},
    later({name:'Vim resumed ready', offsetMicroseconds, lifecycle:{type:'ready', resumed:true, id}, checkpoint:true}),
    later({name:'Vim serialized replay', offsetMicroseconds, bytes:base64(replay), checkpoint:true}),
    ...session.events.slice(at + 1).map(later)]};
}
const keyCodes = {up:38,left:37,right:39,down:40,escape:27,tab:9,backspace:8,enter:13,
  home:36,end:35,pageUp:33,pageDown:34,delete:46,'[':219,'\\':220,']':221};
// The reference doesn't know the kitty keyboard protocol, which Codex pushes flags for. Thrush keeps
// each screen's flags, answers the query and reports keys the way the program asked, as
// Tests/ThrushConformanceTests/ReferenceDefects.json records, so the recordings carry what Thrush sends.
const keyReports = {escape:27, enter:13, tab:9, backspace:127};
const keyboardReply = /^\x1b\[\?\d+u$/;
function keyboardFlags(t, reply) {
  let stacks = {normal:[], alternate:[]};
  const stack = () => stacks[t.buffer.active.type];
  const flags = () => stack().at(-1) ?? 0;
  const csi = (prefix, handler) => t.parser.registerCsiHandler({prefix, final:'u'}, params => (handler(params[0] || 0), true));
  csi('>', pushed => stack().push(pushed & 5) > 8 && stack().shift());
  csi('<', count => stack().splice(-Math.max(count, 1)));
  csi('=', () => assert.fail('Set keyboard flags when a recording sends CSI = u'));
  csi('?', () => reply(`\x1b[?${flags()}u`));
  const reset = () => (stacks = {normal:[], alternate:[]}, false);
  t.parser.registerEscHandler({final:'c'}, reset);
  t.parser.registerCsiHandler({intermediates:'!', final:'p'}, reset);
  return flags;
}
function encodedInput(t, action, flags = 0) {
  switch (action.kind) {
    case 'pointer': return encodePointer(t, action);
    case 'text': return utf8(action.value);
    case 'paste': return utf8(bracketTextForPaste(prepareTextForTerminal(action.value), t.modes.bracketedPasteMode));
    case 'key': {
      const key = action.value;
      const modifiers = new Set(action.modifiers);
      const keyCode = keyCodes[key] ?? (key.length === 1 ? key.toUpperCase().charCodeAt(0) : undefined);
      assert.notEqual(keyCode, undefined, 'Unknown recorded key ' + key);
      assert(flags === 0 || flags & 1, 'Report keys under alternate keys alone when a recording needs it');
      if (flags) {
        // Escape and chords that would send a control character report as CSI u.
        const code = keyReports[key] ?? (key.length === 1 ? key.codePointAt(0) : undefined);
        const bits = modifiers.has('shift') + 2 * modifiers.has('alt') + 4 * modifiers.has('control');
        if (code !== undefined && (key === 'escape' || bits & 6 || bits && keyReports[key])) {
          assert(!(bits & 1) || keyReports[key], 'Report the shifted key when a recording sends ' + key);
          return utf8(`\x1b[${code}${bits ? ';' + (bits + 1) : ''}u`);
        }
      }
      // Under keyboard flags, cursor keys report the same way in either cursor key mode.
      const result = evaluateKeyboardEvent({keyCode, key, altKey:modifiers.has('alt'),
        shiftKey:modifiers.has('shift'), ctrlKey:modifiers.has('control'), metaKey:false},
        t.modes.applicationCursorKeysMode && !flags, true, false);
      if (result.key === undefined && !action.modifiers?.length && key.length === 1) return utf8(key);
      // Local viewport commands such as Shift+PageUp have no outbound bytes.
      return utf8(result.key ?? '');
    }
    default: throw Error('Unknown input ' + action.kind);
  }
}
const capture = async path => JSON.parse(await readFile(new URL(path + '.capture.json', import.meta.url)));
async function generate(name) {
  const from = recordings[name], isCapture = typeof from === 'string';
  const recording = isCapture ? await capture(from) : await from();
  let replies, keyboard, predatesFlags = false;
  const open = (columns, rows) => {
    // The conformance reference keeps each command's marks, as Thrush does.
    const t = create([columns, rows], undefined, recording.unicode);
    t.onData(value => replies.push(utf8(value)));
    keyboard = keyboardFlags(t, value => replies.push(utf8(value)));
    t.parser.registerCsiHandler({prefix:'>', final:'q'}, params => ((params[0] || 0) || replies.push(utf8(versionReply)), true));
    return t;
  };
  let t = open(recording.columns, recording.rows);
  let palette;
  const cells = new StatePool(), lines = new StatePool();
  const events = [];
  for (const source of recording.events) {
    const event = {...source};
    if (events.length) assert(event.offsetMicroseconds >= events.at(-1).offsetMicroseconds);
    if (event.lifecycle?.type === 'ready') {
      const {cols, rows} = t;
      t.dispose();
      t = open(cols, rows);
      if (palette) applyPalette(t, palette);
    }
    if (event.palette) {
      palette = event.palette;
      applyPalette(t, palette);
    }
    if (event.resize) {
      event.normalHistoryRowsBefore = t.buffer.normal.baseY;
      event.historyRowsBefore = t.buffer.active.baseY;
      t.resize(event.resize.columns,event.resize.rows);
    }
    replies = [];
    if (event.bytes) await write(t, Buffer.from(event.bytes,'base64'));
    const reply = base64(Buffer.concat(replies));
    if (isCapture || event.reply !== undefined) {
      // A capture's program heard the reference, which never names itself. Programs in recordings that
      // predate keyboard flags or focus reports never received them either.
      const observed = event.reply ?? '';
      const heard = replies.filter(value => value.toString() !== versionReply);
      const keyboardless = heard.filter(value => !keyboardReply.test(value.toString()));
      const live = [heard, keyboardless, keyboardless.filter(value => !focusReports.has(value.toString()))]
        .map(sent => base64(Buffer.concat(sent))).find(sent => sent === observed) ?? base64(Buffer.concat(heard));
      assert.equal(live, observed, event.name + ' live PTY reply');
      // A capture that never answered the keyboard query predates flags, so its keys sent the reference's bytes.
      if (keyboardless.length < heard.length) predatesFlags = live !== base64(Buffer.concat(heard));
    }
    delete event.reply;
    if (reply) event.reply = reply;
    if (event.action) {
      const encoded = base64(encodedInput(t,event.action,keyboard()));
      const captured = predatesFlags ? base64(encodedInput(t,event.action)) : encoded;
      if (event.input) assert.equal(event.input, captured, event.name);
      event.input = encoded;
    }
    if (event.checkpoint) {
      // Each event carries its own replies, so the checkpoint leaves them out.
      const { replies: _, ...checkpoint } = pack(state(t, event.name, undefined, ''), {cells, lines});
      event.checkpoint = checkpoint;
    }
    else delete event.checkpoint;
    events.push(event);
  }
  t.dispose();
  const json = {version:1, name, reference:recording.unicode ? {...reference, unicode:recording.unicode} : reference,
    columns:recording.columns, rows:recording.rows, cells:cells.values, lines:lines.values, events};
  // Keep each checkpoint or recorded read on its own line to make diffs reviewable.
  const { cells:cellList, lines:rowList, events:eventList, ...header } = json;
  const linesOf = array => array.map(value => JSON.stringify(value)).join(',\n');
  const data = JSON.stringify(header).slice(0,-1)
    + ',\n"cells":[\n' + linesOf(cellList) + '\n],\n"lines":[\n' + linesOf(rowList)
    + '\n],\n"events":[\n' + linesOf(eventList) + '\n]}\n';
  await writeFile(new URL('../recordings/' + name + '.json', import.meta.url),data);
  console.log(name, events.length, sha256(data));
}
// Each recording's capture, or the script that makes it.
const recordings = {
  'first-bytes': firstBytes,
  'shell-log': 'shell-and-vim/shell-log',
  'vim-edit': 'shell-and-vim/vim-edit',
  'vim-swift-dark': 'styled-vim/vim-swift-dark',
  'vim-swift-light': 'styled-vim/vim-swift-light',
  'hardware-keys': hardwareKeys,
  'pointer-input': pointerInput,
  'shell-workflow': 'workflows/shell-workflow',
  'vim-resume': vimResume,
  'codex-session': 'workflows/codex-session',
  'fish-click': 'workflows/fish-click',
  // Claude Code laying out emoji sequences.
  'claude-emoji': 'conformance/programs/claude-emoji',
};
const requested = process.argv.slice(2);
for (const name of requested.length ? requested : Object.keys(recordings)) {
  assert(recordings[name], 'Unknown recording: ' + name);
  await generate(name);
}

// Validate the benchmark's sustained, directly generated ASCII workload.
const line = 'abcdefghij'.repeat(8).slice(0,78);
const bulk = utf8((line+'\r\n').repeat(13_108));
assert.equal(bulk.length, 1_048_640);
for (const [columns, rows, scrollback] of [[80,24,1000],[40,32,1000],[80,14,1000],[240,60,1000],[240,60,10000],[80,24,10000]]) {
  const t = terminal(columns, rows), replies = [];
  t.options.scrollback = scrollback;
  t.onData(value => replies.push(value));
  for (let i=0; i<bulk.length; i+=4096) await write(t,bulk.subarray(i,i+4096));
  await write(t,'\x1b[6n');
  const b=t.buffer.active, prior=b.getLine(b.baseY+rows-2);
  assert.equal(b.baseY,scrollback);
  assert.equal(prior.translateToString(true),columns===40?line.slice(40):line);
  assert.equal(prior.isWrapped,columns===40);
  assert.equal(b.getLine(b.baseY+rows-1).translateToString(true),'');
  assert.deepEqual(replies,['\x1b['+rows+';1R']);
  t.dispose();
}
// The browser bundle retains its process-wide scheduler after terminal disposal.
process.exit(0);
