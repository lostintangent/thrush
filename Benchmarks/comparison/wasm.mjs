// Feeds one comparison workload to the thrush package, ThrushCore built for WebAssembly, through thrush/core's
// Terminal.write, which runs the module a JavaScript server runs, and reports pass times and the final replay's
// SHA-256, which run.py checks against native ThrushCore's.
// Usage: bun|node wasm.mjs PACKAGE WORKLOAD COLUMNS ROWS CHUNK WARMUPS PASSES HISTORY
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [directory, workload, ...numbers] = process.argv.slice(2);
const [columns, rows, chunk, warmups, passes, history] = numbers.map(Number);
if (history !== 1000) throw new Error('ThrushCore keeps 1000 history rows');
const { Terminal } = await import(pathToFileURL(join(directory, 'core.js')).href);
const bytes = new Uint8Array(readFileSync(workload));
const chunks = [];
for (let offset = 0; offset < bytes.length; offset += chunk) chunks.push(bytes.subarray(offset, offset + chunk));

function feed(terminal) {
  for (const part of chunks) terminal.write(part);
}

for (let i = 0; i < warmups; i++) {
  const terminal = new Terminal(columns, rows);
  feed(terminal);
  terminal.dispose();
}
const results = [];
let terminal;
for (let i = 0; i < passes; i++) {
  terminal?.dispose();
  terminal = new Terminal(columns, rows);
  const start = process.hrtime.bigint();
  feed(terminal);
  results.push({ wall: Number(process.hrtime.bigint() - start) });
}
const replay = createHash('sha256').update(terminal.replay()).digest('hex');
const runtime = typeof Bun === 'undefined' ? `node ${process.versions.node}` : `bun ${Bun.version}`;
process.stdout.write(JSON.stringify({ passes: results, replay, runtime }) + '\n');
