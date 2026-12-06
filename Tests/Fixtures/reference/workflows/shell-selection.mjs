// Resolve the copy gesture against the pinned browser's SelectionService.
// stdin contains the real PTY events through the return of the shell prompt.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { source, terminal, write } from '../reference.mjs';
import { wrappedCopy } from './live.mjs';

const { SelectionService } = await source('browser/services/SelectionService');
const recording = JSON.parse(readFileSync(0, 'utf8'));
const t = terminal(recording.columns, recording.rows);
const commands = new Map([
  ['Typed command','thrush$ ./builx'],
  ['Edited command','thrush$ ./buil'],
  ['Pasted build command','thrush$ ./build 126 130']
]);
for (const event of recording.events) {
  if (event.resize) t.resize(event.resize.columns, event.resize.rows);
  if (event.bytes) await write(t, Buffer.from(event.bytes, 'base64'));
  if (event.action?.kind === 'paste') {
    assert(t.modes.bracketedPasteMode,'Readline must enable bracketed paste before host input.');
    assert.deepEqual(Buffer.from(event.input,'base64'),Buffer.from('\x1b[200~d 126 130\x1b[201~'));
  }
  if (commands.has(event.name)) {
    const buffer = t.buffer.active;
    const line = buffer.getLine(buffer.baseY + buffer.cursorY);
    assert.equal(line.translateToString(false,0,buffer.cursorX),commands.get(event.name),event.name);
    commands.delete(event.name);
  }
}
assert.equal(commands.size,0,'Missing command-line editing checkpoint.');
const text = '0128  compile units/café/界/e\u0301/long-dependency/with/nested-source-folders/unit-0128.h';
const copy = wrappedCopy(t, text);
assert(copy.start.row >= t.buffer.active.baseY, 'The copied output must wrap within the visible viewport.');
const selected = Object.getOwnPropertyDescriptor(SelectionService.prototype, 'selectionText').get.call({
  _model:{finalSelectionStart:[0,copy.start.row], finalSelectionEnd:[copy.end.column,copy.end.row]},
  _bufferService:t._core._bufferService
});
assert.equal(selected, text, 'The browser must copy the complete path with its exact Unicode and no inserted newline.');
if (recording.events.at(-1).copy) assert.deepEqual(copy,recording.events.at(-1).copy);
console.log(JSON.stringify(copy));
t.dispose();
process.exit(0);
