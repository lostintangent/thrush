// Feeds one comparison workload to the thrush package, ThrushCore built for WebAssembly, and reports pass
// times and the final replay's SHA-256, which wasm.py checks against native ThrushCore's.
// Usage: bun|node wasm.mjs PACKAGE MODE WORKLOAD COLUMNS ROWS CHUNK WARMUPS PASSES HISTORY
//        bun|node wasm.mjs PACKAGE startup
//
// MODE is `write`, which calls the package's Terminal.write as an app would, or `copy`, which only copies
// each chunk into the module's input buffer, so wasm.py can tell the boundary's cost from the core's.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const now = () => process.hrtime.bigint();
const runtime = typeof Bun === 'undefined' ? `node ${process.versions.node}` : `bun ${Bun.version}`;
const [directory, mode, workload, ...numbers] = process.argv.slice(2);

if (mode === 'startup') {
  // Everything before the first terminal: loading the package, then decoding, compiling and starting the module.
  const started = now();
  const { Terminal } = await import(pathToFileURL(join(directory, 'index.js')).href);
  const imported = now();
  new Terminal(80, 24).dispose();
  const ready = now();
  // The same steps by hand, in the same process, so the parts can be named. Compiling again may hit a cache.
  const { default: base64 } = await import(pathToFileURL(join(directory, 'module.js')).href);
  const a = now();
  const text = atob(base64);
  const bytes = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) bytes[index] = text.charCodeAt(index);
  const b = now();
  const module = new WebAssembly.Module(bytes);
  const c = now();
  let memory;
  const wasi = { random_get(pointer, length) { crypto.getRandomValues(new Uint8Array(memory.buffer, pointer, length)); return 0; } };
  const instance = new WebAssembly.Instance(module, { wasi_snapshot_preview1: wasi }).exports;
  memory = instance.memory;
  instance._initialize();
  const d = now();
  const ns = (from, to) => Number(to - from);
  process.stdout.write(JSON.stringify({
    runtime, importNanoseconds: ns(started, imported), firstTerminalNanoseconds: ns(imported, ready),
    totalNanoseconds: ns(started, ready),
    parts: { decodeNanoseconds: ns(a, b), compileNanoseconds: ns(b, c), instantiateNanoseconds: ns(c, d) },
    moduleBytes: bytes.length,
  }) + '\n');
  process.exit(0);
}

const [columns, rows, chunk, warmups, passes] = numbers.map(Number);
const bytes = new Uint8Array(readFileSync(workload));
const chunks = [];
for (let offset = 0; offset < bytes.length; offset += chunk) chunks.push(bytes.subarray(offset, offset + chunk));
const { Terminal } = await import(pathToFileURL(join(directory, 'index.js')).href);

let feed = (terminal) => {
  for (const part of chunks) terminal.write(part);
};
if (mode === 'copy') {
  // The package keeps its instance private, so start a second one from the same bytes and repeat
  // exactly what write does before it calls into the core.
  const { default: base64 } = await import(pathToFileURL(join(directory, 'module.js')).href);
  const text = atob(base64);
  const module = new Uint8Array(text.length);
  for (let index = 0; index < text.length; index++) module[index] = text.charCodeAt(index);
  let memory;
  const wasi = { random_get(pointer, length) { crypto.getRandomValues(new Uint8Array(memory.buffer, pointer, length)); return 0; } };
  const thrush = new WebAssembly.Instance(new WebAssembly.Module(module), { wasi_snapshot_preview1: wasi }).exports;
  memory = thrush.memory;
  thrush._initialize();
  let sink = 0;
  feed = () => {
    for (const part of chunks) {
      const input = thrush.thrush_input(part.length);
      new Uint8Array(thrush.memory.buffer, input, part.length).set(part);
      sink += input;
    }
  };
} else if (mode !== 'write') {
  throw new Error(`Unknown mode ${mode}`);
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
  const start = now();
  feed(terminal);
  results.push({ wall: Number(now() - start) });
}
const replay = terminal.replay();
process.stdout.write(JSON.stringify({
  passes: results, runtime,
  replay: { bytes: replay.length, sha256: createHash('sha256').update(replay).digest('hex') },
}) + '\n');
