// The conformance view of the pinned reference: cases run through it, and every checkpoint reads
// its state the same way. See ../reference.mjs for the reference itself.
import { setFocus, terminal } from '../reference.mjs';
import { withEnd } from './state.mjs';

const mouseTracking = { none: 'off', x10: 'x10', vt200: 'press', drag: 'drag', any: 'all' };
const mouseEncoding = { DEFAULT: 'default', SGR: 'sgr', SGR_PIXELS: 'sgrPixels' };

/** A reference terminal for a case, with the widths it names. */
export function create([columns, rows], palette, unicode) {
  const t = terminal(columns, rows, palette, unicode);
  t.options.logLevel = 'off'; // Malformed input is part of the corpus, and logging changes nothing else.
  markCommands(t);
  return t;
}

// The reference parses OSC 133 and keeps nothing, so the harness keeps each command mark on the reference's own
// line, which carries it wherever the reference moves that line. A line erased whole, or reused for a new one,
// loses its mark. The rules are docs/emulator.md's, except that a prompt starts no fresh line here.
const marks = new WeakMap();
const running = new WeakMap();
// Whether the prompt the shell last started still holds its mark for its command's end.
const promptMarked = new WeakMap();
let reusedLinesLoseMarks = false;

function markCommands(t) {
  const core = t._core;
  const line = row => core.buffer.lines.get(row);
  const isPrompt = row => marks.get(line(row))?.startsWith('prompt');
  if (!reusedLinesLoseMarks) {
    const lines = Object.getPrototypeOf(core.buffer.lines), recycle = lines.recycle;
    lines.recycle = function () { const reused = recycle.call(this); marks.delete(reused); return reused; };
    reusedLinesLoseMarks = true;
  }
  t.parser.registerOscHandler(133, data => {
    if (!data || (data.length > 1 && data[1] !== ';')) return true;
    const letter = data[0], options = data.slice(2).split(';');
    const cursor = core.buffer.ybase + core.buffer.y;
    if (letter === 'A') {
      marks.set(line(cursor), 'prompt');
      running.set(t, false);
      promptMarked.set(t, true);
    } else if (letter === 'C') {
      if (!isPrompt(cursor)) marks.set(line(cursor), 'output');
      running.set(t, true);
    } else if (letter === 'D' && running.get(t)) {
      running.set(t, false);
      const status = /^[0-9]+$/.test(options[0]) ? Number(options[0]) : undefined, marked = promptMarked.get(t);
      promptMarked.set(t, false);
      if (status === undefined || !marked) return true;
      let prompt = cursor;
      while (prompt >= 0 && !isPrompt(prompt)) prompt--;
      const mark = prompt >= 0 ? marks.get(line(prompt)) : undefined;
      if (mark === 'prompt' || mark === 'prompt erased') {
        marks.set(line(prompt), `${mark} ${status === 0 || status === 130 ? 'succeeded' : 'failed'}`);
      }
    }
    return true;
  });
  // Erasing in the display erases whole the rows past the cursor's, and declines so the reference's erase still runs,
  // in place on the same lines. Erasing the lowest prompt on the screen while the shell waits at it moves the prompt to
  // the cursor's row, as ⌃L in zsh and bash redraws it there. While its command runs, the cursor's row is erased whole
  // too when the erase empties all of it, and erasing the command's prompt or the row its output starts on moves that
  // start to the first row erased, the prompt as erased. ED 3 with no prompt on the screen moves it to the top row.
  for (const prefix of ['', '?']) {
    t.parser.registerCsiHandler({ prefix, final: 'J' }, params => {
      const { ybase, y, x } = core.buffer, mode = params[0] ?? 0, marked = promptMarked.get(t), runs = running.get(t);
      let lowest = t.rows - 1;
      while (lowest >= 0 && !isPrompt(ybase + lowest)) lowest--;
      if (mode === 3) {
        if (marked && runs && ybase > 0 && lowest < 0) marks.set(line(ybase), 'prompt erased');
        return false;
      }
      const [start, end] = { 0: [y + 1, t.rows], 1: [0, y], 2: [0, t.rows] }[mode] ?? [0, 0];
      const widens = marked && runs;
      const first = widens && mode === 0 && x === 0 ? y : start;
      const last = widens && mode === 1 && x + 1 >= t.cols ? y + 1 : end;
      const erasesPrompt = marked && lowest >= first && lowest < last;
      let erasesOutput = false;
      for (let row = Math.max(first, lowest + 1); row < last; row++) {
        erasesOutput ||= marks.get(line(ybase + row)) === 'output';
      }
      for (let row = first; row < last; row++) marks.delete(line(ybase + row));
      if (erasesPrompt && !runs) marks.set(line(ybase + y), 'prompt');
      else if (erasesPrompt) marks.set(line(ybase + first), 'prompt erased');
      else if (marked && runs && erasesOutput) marks.set(line(ybase + first), 'output');
      return false;
    });
  }
  // A reset forgets the prompt, so a command still running ends without marking one.
  t.parser.registerEscHandler({ final: 'c' }, () => { promptMarked.set(t, false); return false; });
}

/** Every handler identity the reference registers, such as `csi ?h` or `osc 4`, for coverage. */
export function registered() {
  const t = create([10, 4]);
  const parser = t._core._inputHandler._parser;
  const ids = handlers => Object.keys(handlers).map(key => parser.identToString(Number(key)));
  const result = [
    ...Object.keys(parser._executeHandlers).map(code => `execute ${code}`),
    ...ids(parser._escHandlers).map(identity => `esc ${identity}`),
    ...ids(parser._csiHandlers).map(identity => `csi ${identity}`),
    ...Object.keys(parser._oscParser._handlers).map(id => `osc ${id}`),
    ...ids(parser._dcsParser._handlers).map(identity => `dcs ${identity}`),
  ];
  t.dispose();
  return result;
}

/**
 * Runs a case: { size, palette?, unicode?, steps: [{ write: Uint8Array } | { resize: [columns, rows] } |
 * { focus: boolean } | { checkpoint: name, scope?: 'visible' }] }. A final checkpoint named "end" is implied.
 * With `observe`, the run also returns every handler identity it reached, for coverage.
 *
 * Writes go through xterm's synchronous write path, which runs the same parser action as `write`
 * without a timer per chunk. A write that throws inside xterm is a reference defect: the run records
 * the error on the next checkpoint and continues with whatever state xterm was left in.
 */
export function run(testCase, { observe = false } = {}) {
  const t = create(testCase.size, testCase.palette, testCase.unicode);
  const sent = collect(t);
  let error;
  const identities = observe ? instrument(t) : undefined;
  const checkpoints = [];
  for (const step of withEnd(testCase.steps)) {
    if (step.checkpoint) {
      checkpoints.push({ ...state(t, step.checkpoint, step.scope, sent()), ...(error && { error }) });
      error = undefined;
      continue;
    }
    error ??= perform(t, step);
  }
  t.dispose();
  return observe ? { checkpoints, identities } : checkpoints;
}

/** Applies a write, resize or focus step, and returns what xterm threw, if anything. */
export function perform(t, step) {
  if (step.write) return write(t, step.write);
  if (step.resize) t.resize(...step.resize);
  else if (step.focus !== undefined) setFocus(t, step.focus);
}

/** Writes through xterm's synchronous write path, and returns what xterm threw, if anything. */
function write(t, bytes) {
  const writes = t._core._writeBuffer;
  try {
    writes.writeSync(bytes);
  } catch (thrown) {
    writes._isSyncWriting = false;
    writes._writeBuffer.length = 0;
    writes._callbacks.length = 0;
    return `${thrown.name}: ${thrown.message}`;
  }
}

/**
 * Collects what the terminal sends back, one character per byte, and the bells and notifications it hears, and
 * returns a function that takes them as `{ replies, bells?, notifications? }`.
 *
 * The reference rings the bell but leaves OSC 9 and OSC 777 to its app, as Thrush's do, so these handlers read the
 * payloads it hands over as iTerm2 and urxvt define them. OSC 9's text is the body, unless it starts with a number,
 * alone or before a semicolon, which makes it a ConEmu command. OSC 777's `notify` takes a title, then a body that
 * runs to the end. A notification with nothing to say posts nothing.
 */
export function collect(t) {
  let replies = '', bells = 0, notifications = [];
  t.onData(data => replies += Buffer.from(data, 'utf8').toString('latin1'));
  t.onBinary(data => replies += data);
  t.onBell(() => bells++);
  t.parser.registerOscHandler(9, text => {
    if (text && !/^\d+(;|$)/.test(text)) notifications.push(['', text]);
    return true;
  });
  t.parser.registerOscHandler(777, payload => {
    const [, title, body = ''] = /^notify;([^;]*)(?:;(.*))?$/s.exec(payload) ?? [];
    if (title || body) notifications.push([title, body]);
    return true;
  });
  return () => {
    const taken = { replies, ...(bells && { bells }), ...(notifications.length && { notifications }) };
    replies = '';
    bells = 0;
    notifications = [];
    return taken;
  };
}

// Record which registered handlers run. Each observer runs first and declines, so the real handler still runs.
function instrument(t) {
  const identities = new Set();
  const parser = t._core._inputHandler._parser;
  const reach = identity => { identities.add(identity); return false; };
  for (const [code, handler] of Object.entries(parser._executeHandlers)) {
    parser._executeHandlers[code] = () => { reach(`execute ${code}`); return handler(); };
  }
  for (const [kind, handlers] of [['esc', parser._escHandlers], ['csi', parser._csiHandlers]]) {
    for (const [key, list] of Object.entries(handlers)) {
      const identity = `${kind} ${parser.identToString(Number(key))}`;
      list.push(() => reach(identity));
    }
  }
  for (const id of Object.keys(parser._oscParser._handlers)) t.parser.registerOscHandler(Number(id), () => reach(`osc ${id}`));
  t.parser.registerDcsHandler({ intermediates: '$', final: 'q' }, () => reach('dcs $q'));
  return identities;
}

function color(mode, value, kind) {
  if (mode === 0) return undefined;
  if (mode === 0x3000000) return `${kind}=#${value.toString(16).padStart(6, '0')}`;
  return `${kind}=${value}`;
}

// The reference's cell flags. A cell's extended attributes hold its underline style, underline color
// and link, and are only its own while it has the extended flag.
const UNDERLINE = 0x10000000, HAS_EXTENDED = 0x10000000, COLOR_MODE = 0x3000000, COLOR = 0xffffff;

// Without extended attributes, a cell's style depends only on its two attribute words, so each pair is
// described once.
const styles = new Map();

function style(cell, links) {
  if (cell.bg & HAS_EXTENDED) return describe(cell, links);
  let byBackground = styles.get(cell.fg);
  if (!byBackground) styles.set(cell.fg, byBackground = new Map());
  let described = byBackground.get(cell.bg);
  if (described === undefined) byBackground.set(cell.bg, described = describe(cell, links));
  return described;
}

function describe(cell, links) {
  const parts = [color(cell.getFgColorMode(), cell.getFgColor(), 'fg'), color(cell.getBgColorMode(), cell.getBgColor(), 'bg')];
  if (cell.isBold()) parts.push('bold');
  if (cell.isDim()) parts.push('dim');
  if (cell.isItalic()) parts.push('italic');
  // The style getters report a link as a dashed underline, so read the underline the program chose.
  const extended = cell.bg & HAS_EXTENDED ? cell.extended : undefined;
  const underline = cell.fg & UNDERLINE ? (extended ? extended._ext >> 26 & 7 : 1) : 0;
  if (underline) {
    parts.push(underline > 1 ? `underline=${underline}` : 'underline');
    // Like the color getters, a palette color is only the low byte.
    const underlineColor = extended?.underlineColor ?? 0, mode = underlineColor & COLOR_MODE;
    parts.push(color(mode, underlineColor & (mode === COLOR_MODE ? COLOR : 0xff), 'underlineColor'));
  }
  if (cell.isBlink()) parts.push('blink');
  if (cell.isInverse()) parts.push('inverse');
  if (cell.isInvisible()) parts.push('invisible');
  if (cell.isStrikethrough()) parts.push('strikethrough');
  if (cell.isOverline()) parts.push('overline');
  if (extended?.urlId) parts.push(`link=${links.number(extended.urlId)}`);
  return parts.filter(Boolean).join(' ');
}

/** Numbers links in the order they first appear, with each one's target as `id;uri`. */
class Links {
  targets = [];
  #numbers = new Map();
  constructor(core) { this.core = core; }
  number(urlId) {
    if (!this.#numbers.has(urlId)) {
      const link = this.core._oscLinkService.getLinkData(urlId);
      this.targets.push(`${link?.id ?? ''};${link?.uri ?? ''}`);
      this.#numbers.set(urlId, this.targets.length);
    }
    return this.#numbers.get(urlId);
  }
}

function line(bufferLine, columns, scratch, links) {
  const cells = [];
  for (let column = 0; column < columns; column++) {
    const cell = bufferLine.getCell(column, scratch);
    cells.push([cell.getChars(), cell.getWidth(), style(cell, links)]);
  }
  const blank = ([text, width, style]) => text === '' && width === 1 && style === '';
  while (cells.length && blank(cells.at(-1))) cells.pop();
  const mark = marks.get(bufferLine._line);
  return { wrapped: bufferLine.isWrapped, ...(mark && { mark }), cells };
}

function screen(t, buffer, withHistory, links) {
  const scratch = buffer.getNullCell();
  const lines = (start, count) => Array.from({ length: count }, (_, row) => line(buffer.getLine(start + row), t.cols, scratch, links));
  return { ...(withHistory && { history: lines(0, buffer.baseY) }), visible: lines(buffer.baseY, t.rows) };
}

/** The canonical checkpoint, with what `collect` took since the last one. See state.mjs. */
export function state(t, name, scope, { replies = '', bells, notifications } = {}) {
  const core = t._core, modes = t.modes, dec = core.coreService.decPrivateModes;
  const buffer = t.buffer.active;
  const alternate = buffer.type === 'alternate';
  const full = scope !== 'visible';
  const links = new Links(core);
  const active = screen(t, buffer, full, links);
  const normal = alternate && full ? screen(t, t.buffer.normal, true, links) : undefined;
  return {
    name,
    size: [t.cols, t.rows],
    cursor: {
      row: buffer.cursorY, column: buffer.cursorX, visible: !core.coreService.isCursorHidden,
      shape: dec.cursorStyle ?? t.options.cursorStyle, blink: dec.cursorBlink ?? t.options.cursorBlink,
    },
    buffer: alternate ? 'alternate' : 'normal',
    modes: {
      applicationCursorKeys: modes.applicationCursorKeysMode, applicationKeypad: modes.applicationKeypadMode,
      bracketedPaste: modes.bracketedPasteMode, insert: modes.insertMode, origin: modes.originMode,
      wraparound: modes.wraparoundMode,
      cursorBlink: t.options.cursorBlink, sendFocus: modes.sendFocusMode, synchronizedOutput: modes.synchronizedOutputMode,
      mouseTracking: mouseTracking[modes.mouseTrackingMode], mouseEncoding: mouseEncoding[(core.coreMouseService ?? core.mouseStateService).activeEncoding],
    },
    title: core._inputHandler._windowTitle,
    replies,
    ...(bells && { bells }),
    ...(notifications && { notifications }),
    active,
    ...(normal && { normal }),
    ...(links.targets.length && { links: links.targets }),
    ...(running.get(t) && { commandRunning: true }),
  };
}
