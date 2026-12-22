// Checks ThrushCore's replays. ConformanceRunner takes one after every write and resize of every case, and says
// where a ThrushCore terminal resumed from it first differs from the live one. This resumes the reference from
// each one too, since a replay is plain VT that any terminal reads alike: it has to show what the live terminal
// shows there, with history and the normal screen behind the alternate one. In the function cases, ConformanceRunner
// adds writes that bring out what a screen can't show, such as the margins, the tab stops and the saved cursor, and
// the reference has to show the same after each of those.
//
//   .build/release/ConformanceRunner replays | bun Tests/Fixtures/reference/conformance/replays.mjs
import { createInterface } from 'node:readline';
import { collect, create, perform, state } from './xterm.mjs';

// The reference draws a cell of these its own way, from the same text. ReferenceDefects.json says why.
const defects = new Set([
  'DECRST 7 · then a wide character dropped after a wide character at the edge',
  'DECRST 7 · then a wide character dropped on a wide right half',
  'print · emoji newer than Unicode 11',
  'stream 471',
]);

let replays = 0;
const failures = new Map(), unmatched = new Set(defects);
for await (const line of createInterface({ input: process.stdin })) {
  const { name, palette, unicode, step, writes, live, differences: thrush } = JSON.parse(line);
  const t = create(live[0].size, palette, unicode), sent = collect(t);
  const reference = [];
  for (const [index, write] of writes.entries()) {
    const error = perform(t, { write: Buffer.from(write, 'base64') });
    const each = state(t, live[index].name, index ? 'visible' : undefined, sent());
    // Turning focus reporting on reports focus, and the resumed reference isn't focused. A replay asks nothing else.
    if (!index && each.replies === (each.modes.sendFocus ? '\x1b[O' : '')) each.replies = '';
    reference.push(...(error ? [error] : []), ...differences(withoutReplayIDs(live[index]), withoutReplayIDs(each), live[index].name));
    if (reference.length) break;
  }
  t.dispose();
  replays++;
  if (thrush.length) fail(name, step, 'ThrushCore', thrush);
  if (reference.length && defects.has(name)) unmatched.delete(name);
  else if (reference.length) fail(name, step, 'the reference', reference);
}
for (const [name, message] of [...failures].sort(([a], [b]) => a.localeCompare(b))) console.error(`${name}, ${message}`);
for (const name of unmatched) console.error(`${name} resumes in the reference now, so take it off the list in replays.mjs`);
if (failures.size || unmatched.size || !replays) process.exit(1);
console.error(`${replays} replays resume in ThrushCore and the reference as the live terminal shows`);
// The reference's browser theme service keeps a handle open, so leave explicitly.
process.exit(0);

/** Keeps the first replay of a case that differs. */
function fail(name, step, resumed, differences) {
  if (!failures.has(name)) failures.set(name, `resumed in ${resumed} after step ${step}, differs:\n${differences.map(each => `  ${each}`).join('\n')}`);
}

/** Each place two checkpoints differ, with both values. */
function differences(live, resumed, path = 'screen') {
  if (Bun.deepEquals(live, resumed)) return [];
  if (typeof live !== 'object' || typeof resumed !== 'object') return [`${path}: live ${JSON.stringify(live)}, resumed ${JSON.stringify(resumed)}`];
  return Object.keys({ ...live, ...resumed }).flatMap(key => differences(live[key], resumed[key], `${path}.${key}`));
}

/** A replay names each link that has no id, so its pieces stay one link. */
function withoutReplayIDs({ links, ...checkpoint }) {
  return { ...checkpoint, links: links?.map(link => link.replace(/^thrush-replay-\d+;/, ';')) };
}
