// Compare xterm's independent server/client states across a serialized Vim attachment.
import assert from 'node:assert/strict';
import { state } from '../conformance/xterm.mjs';

const flags = ['isBold', 'isDim', 'isItalic', 'isUnderline', 'isBlink', 'isInverse', 'isInvisible', 'isStrikethrough', 'isOverline'];

/** The canonical checkpoint with both screens' history, and every mode, the margins and the pen it leaves out. */
function screen(t) {
  const core = t._core, pen = core._inputHandler._curAttrData;
  return { ...state(t, 'screen', undefined, ''), allModes: t.modes, margins: [core.buffer.scrollTop, core.buffer.scrollBottom],
    pen: [pen.getFgColorMode(), pen.getFgColor(), pen.getBgColorMode(), pen.getBgColor(), pen.getUnderlineStyle(),
      pen.getUnderlineColorMode(), pen.getUnderlineColor(), ...flags.map(flag => pen[flag]())] };
}

export function assertDefaultShellPrompt(t) {
  const prompt = 'thrush$ ';
  const { buffer, cursor, active } = state(t, 'prompt', 'visible', '');
  assert.equal(buffer, 'normal');
  assert.deepEqual(active.visible[cursor.row].cells, [...prompt].map(text => [text, 1, '']));
  assert.equal(cursor.column, prompt.length);
}

export function assertSameVimScreen(actual, expected) {
  assert.deepEqual(screen(actual), screen(expected));
}
