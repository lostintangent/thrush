// Feeds one comparison workload to a JavaScript core under Node or Bun and reports pass times with what run.py checks:
// the pinned @xterm/headless's final screen, or the SHA-256 of the replay an unpacked thrush package's thrush/core writes.
// Usage: bun|node javascript.mjs xterm|PACKAGE WORKLOAD COLUMNS ROWS CHUNK WARMUPS PASSES HISTORY
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [core, workload, ...numbers] = process.argv.slice(2);
const [columns, rows, chunk, warmups, passes, history] = numbers.map(Number);
const bytes = new Uint8Array(readFileSync(workload));
const chunks = [];
for (let offset = 0; offset < bytes.length; offset += chunk) chunks.push(bytes.subarray(offset, offset + chunk));

let make, feed, result;
if (core === 'xterm') {
  const { headless } = await import('../../Tests/Fixtures/reference/headless.mjs');
  make = () => headless(columns, rows, { scrollback: history, logLevel: 'off' });
  // The public write queues data. The synchronous path times parsing, not the queue's timers.
  feed = terminal => {
    for (const part of chunks) terminal._core.writeSync(part);
  };
  result = terminal => {
    const buffer = terminal.buffer.active;
    return { state: {
      cursor: [buffer.cursorY, buffer.cursorX],
      history: buffer.baseY,
      alternate: buffer.type === 'alternate',
      rows: Array.from({ length: rows }, (_, row) => buffer.getLine(buffer.baseY + row).translateToString(true)),
    } };
  };
} else {
  if (history !== 1000) throw Error('ThrushCore keeps 1000 history rows');
  const { Terminal } = await import(pathToFileURL(join(core, 'core.js')).href);
  make = () => new Terminal(columns, rows);
  feed = terminal => {
    for (const part of chunks) terminal.write(part);
  };
  result = terminal => ({ replay: createHash('sha256').update(terminal.replay()).digest('hex') });
}

// Each pass feeds a fresh terminal, and the warmups' times are dropped.
let terminal;
const samples = [];
for (let pass = 0; pass < warmups + passes; pass++) {
  terminal?.dispose();
  terminal = make();
  const start = process.hrtime.bigint();
  feed(terminal);
  if (pass >= warmups) samples.push({ wall: Number(process.hrtime.bigint() - start) });
}
const runtime = typeof Bun === 'undefined' ? `node ${process.versions.node}` : `bun ${Bun.version}`;
process.stdout.write(JSON.stringify({ passes: samples, ...result(terminal), runtime }) + '\n');
