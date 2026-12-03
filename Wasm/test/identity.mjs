import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

// Checks that ThrushCore behaves and draws the same in WebAssembly as natively. NativeReplay links the
// module's exports and makes the same calls this check makes on out/package/thrush.wasm, through every program
// capture in the reference fixtures. After every step both must leave the same reply, replay, layout and
// drawing, byte for byte. Each capture's drawings end with a staged scroll up through its history, then
// back to the latest in the light theme, unfocused.
// Usage: bun test/identity.mjs <path to NativeReplay>

const fixtures = new URL("../../Tests/Fixtures/reference/", import.meta.url).pathname;
const captures = readdirSync(fixtures, { recursive: true })
    .filter((path) => path.endsWith(".capture.json"))
    .sort()
    .map((path) => ({ path, ...JSON.parse(readFileSync(join(fixtures, path), "utf8")) }))
    .filter((capture) => capture.events);
const native = spawnSync(
    process.argv[2],
    captures.map(({ path }) => join(fixtures, path)),
    { maxBuffer: 2 ** 31 },
);
if (native.status !== 0) throw new Error(`NativeReplay failed: ${native.error ?? native.stderr}`);

let thrush;
const wasi = {
    random_get(pointer, length) {
        crypto.getRandomValues(new Uint8Array(thrush.memory.buffer, pointer, length));
        return 0;
    },
};
const module = readFileSync(new URL("../out/package/thrush.wasm", import.meta.url));
thrush = (await WebAssembly.instantiate(module, { wasi_snapshot_preview1: wasi })).instance.exports;

let offset = 0;
let steps = 0;
let drawings = 0;
const mismatches = [];
let at = "";
/** Compares the first `count` bytes or words of the output buffer with NativeReplay's next record, and returns the words. */
const record = (count, words = false) => {
    const length = count * (words ? 4 : 1);
    // The first call that names the output buffer makes it, which can grow the memory and replace its buffer.
    const start = thrush.thrush_output();
    const bytes = new Uint8Array(thrush.memory.buffer, start, length).slice();
    const recorded = offset + 4 <= native.stdout.length ? native.stdout.readUInt32LE(offset) : 0;
    const expected = native.stdout.subarray(offset + 4, offset + 4 + recorded);
    offset += 4 + expected.length;
    steps += 1;
    if (!expected.equals(bytes) && mismatches.at(-1) !== at) mismatches.push(at);
    return new Uint32Array(bytes.buffer, 0, length >> 2);
};
// The font numbers of a browser's 13-point monospaced font at 2×, which can't measure the underline.
const font = [2, 13, 18 / 14, 12, 10, 7.8271484375, 12.3720703125, 6.8310546875, 9.4248046875, NaN, NaN, 1.0947265625];
const layout = (terminal, width, height) => record(thrush.thrush_layout(terminal, width, height, 0, ...font), true);
const setTheme = (terminal, dark) => {
    const count = thrush.thrush_default_theme(dark ? 1 : 0);
    const colors = new Uint8Array(thrush.memory.buffer, thrush.thrush_output(), count * 4).slice();
    // Making room can grow the memory, which replaces its buffer.
    const input = thrush.thrush_input(count * 4);
    new Uint8Array(thrush.memory.buffer, input, count * 4).set(colors);
    thrush.thrush_theme(terminal);
};
const draw = (terminal, focused = true) => {
    drawings += 1;
    return record(thrush.thrush_draw(terminal, focused ? 1 : 0), true);
};

for (const capture of captures) {
    at = `${capture.path} before its events`;
    const terminal = thrush.thrush_new(capture.columns, capture.rows);
    // A terminal has no view to draw until its first layout.
    record(thrush.thrush_draw(terminal, 1), true);
    let canvas = layout(terminal, 0, 0);
    canvas = layout(terminal, canvas[2], canvas[3]);
    setTheme(terminal, true);
    let drawing = draw(terminal);
    capture.events.forEach((event, index) => {
        at = `${capture.path} after event ${index}`;
        if (event.resize) {
            // The first layout finds the new grid's canvas, and the second lays the view out on it.
            thrush.thrush_resize(terminal, event.resize.columns, event.resize.rows);
            canvas = layout(terminal, canvas[2], canvas[3]);
            canvas = layout(terminal, canvas[2], canvas[3]);
        }
        if (event.bytes) {
            const bytes = Buffer.from(event.bytes, "base64");
            const input = thrush.thrush_input(bytes.length);
            new Uint8Array(thrush.memory.buffer, input, bytes.length).set(bytes);
            record(thrush.thrush_write(terminal, bytes.length));
        }
        record(thrush.thrush_replay(terminal));
        drawing = draw(terminal);
    });
    at = `${capture.path} scrolling its history`;
    const latest = drawing[9];
    const step = Math.floor(latest / 8) + 3;
    thrush.thrush_begin_scroll(terminal, -1);
    for (let target = latest; target > 0;) {
        target = Math.max(0, target - step);
        thrush.thrush_scroll_to(terminal, target);
        draw(terminal);
    }
    thrush.thrush_end_scroll(terminal);
    draw(terminal);
    thrush.thrush_scroll_to_latest(terminal);
    setTheme(terminal, false);
    draw(terminal, false);
    thrush.thrush_dispose(terminal);
}

if (offset !== native.stdout.length) mismatches.push("NativeReplay took more steps than the Wasm module");
console.log(`${steps} steps through ${captures.length} captures, ${drawings} of them drawings`);
for (const mismatch of mismatches.slice(0, 20)) console.log(`differs from native: ${mismatch}`);
process.exit(mismatches.length === 0 ? 0 : 1);
