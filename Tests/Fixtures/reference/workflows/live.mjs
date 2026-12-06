// Observe the bytes delivered to the native view with the independent reference emulator.
import assert from 'node:assert/strict';
import { Pool, pack } from '../conformance/state.mjs';
import { state } from '../conformance/xterm.mjs';

export function logicalLines(terminal, viewportOnly = false) {
    const buf = terminal.buffer.active;
    const result = [];
    for (let row = viewportOnly ? buf.baseY : 0; row < buf.length;) {
        const first = row;
        let text = '';
        // The reference line store is circular. The last physical row has no continuation.
        while (row + 1 < buf.length && buf.getLine(row + 1).isWrapped) {
            text += buf.getLine(row++).translateToString(false, 0, terminal.cols);
        }
        const last = buf.getLine(row);
        text += last.translateToString(true, 0, terminal.cols);
        result.push({ first, last: row++, text });
    }
    return result;
}

export function referenceDocument(terminal, fixture, event) {
    // The event carries no replies, as in a recording.
    const { replies: _, ...expected } = state(terminal, event.name, undefined, '');
    const cells = new Pool(), lines = new Pool();
    const entry = { name: event.name, offsetMicroseconds: 0, checkpoint: pack(expected, { cells, lines }),
        lifecycle: event.lifecycle };
    const copy = event.copy && wrappedCopy(terminal, event.copy.text);
    return { version: 1, name: fixture.name, columns: terminal.cols, rows: terminal.rows,
        cells: cells.values, lines: lines.values, events: [{ ...entry, copy }] };
}

/** The range a copy of this soft-wrapped text selects, from its first row's start to its last character. */
export function wrappedCopy(terminal, text) {
    const match = logicalLines(terminal).find(line => line.text === text);
    assert(match && match.first < match.last, 'The grid must soft-wrap the selected compiler path');
    const end = terminal.buffer.active.getLine(match.last);
    let column = terminal.cols;
    while (column > 0 && end.getCell(column - 1).getChars() === '') column--;
    return { start: { row: match.first, column: 0 }, end: { row: match.last, column }, text };
}

/** The cells of each row that holds the songbird prompt, as Codex draws it in its composer. */
export function promptRows(terminal) {
    const buffer = terminal.buffer.active;
    return Array.from({ length: buffer.length }, (_, row) => buffer.getLine(row))
        .filter(line => line.translateToString(true).includes('Name 12 songbirds'))
        .map(line => Array.from({ length: terminal.cols }, (_, column) => line.getCell(column)));
}
