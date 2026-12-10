import { spawnSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { core as base64 } from "../out/package/module.js";
import { compile, input, output, start, startView } from "../src/wasm.ts";

// Checks that ThrushCore behaves and draws the same in WebAssembly as natively. NativeReplay links both modules'
// exports and makes the same calls this check makes on thrush.wasm, the view's module, and on the module
// thrush/core carries in module.js, through every program capture in the reference fixtures. After every step
// they must leave the same reply, replay, layout and frame, byte for byte. A last capture writes numbers too large
// for WebAssembly's 32-bit Int into every control sequence and a command's exit status. Each module keeps its own
// terminal, and both take each write and resize. The core's terminal has no view or theme, as a server's doesn't,
// and replays. The view's draws, and its frames end with a staged scroll up through its history. Then the view takes
// keys, text and a paste, loses focus, draws in the light theme, regains focus and resets.
// Usage: bun test/identity.mjs <path to NativeReplay>

const fixtures = new URL("../../Tests/Fixtures/reference/", import.meta.url).pathname;
const captures = readdirSync(fixtures, { recursive: true })
    .filter((path) => path.endsWith(".capture.json"))
    .sort()
    .map((path) => ({ path, file: join(fixtures, path), ...JSON.parse(readFileSync(join(fixtures, path), "utf8")) }))
    .filter((capture) => capture.events);
// Each count, alone and twice, ends in every CSI final byte, plain and with each private marker and intermediate the
// core reads. Each follows a character for REP to repeat, in the middle of the screen. Then a command ends with it.
// REP fills any history, so this capture keeps a screen's worth rather than the usual 1,000 rows, and the replay after
// each of its thousands of steps stays small.
const counts = { path: "counts past 32 bits", columns: 80, rows: 24, history: 24, events: [] };
for (const count of ["2147483647", "2147483648", "3000000000"]) {
    for (const parameters of [count, `${count};${count}`]) {
        for (const prefix of ["", "?", ">", "<", "="]) {
            for (const intermediate of ["", " ", "!", "$"]) {
                for (let final = 0x40; final <= 0x7e; final += 1) {
                    const sequence = `\x1b[12;40Hx\x1b[${prefix}${parameters}${intermediate}${String.fromCharCode(final)}`;
                    counts.events.push({ bytes: Buffer.from(sequence).toString("base64") });
                }
            }
        }
    }
    const command = `\x1b]133;A\x07$ \x1b]133;C\x07\x1b]133;D;${count}\x07`;
    counts.events.push({ bytes: Buffer.from(command).toString("base64") });
}
const directory = mkdtempSync(join(tmpdir(), "thrush-identity-"));
counts.file = join(directory, "counts.capture.json");
writeFileSync(counts.file, JSON.stringify(counts));
captures.push(counts);
const native = spawnSync(
    process.argv[2],
    captures.map(({ file }) => file),
    { maxBuffer: 2 ** 31 },
);
rmSync(directory, { recursive: true });
if (native.status !== 0) throw new Error(`NativeReplay failed: ${native.error ?? native.stderr}`);

const thrush = startView(new WebAssembly.Module(readFileSync(new URL("../out/package/thrush.wasm", import.meta.url))));
const core = start(compile(base64));

let offset = 0;
let steps = 0;
let frames = 0;
const mismatches = [];
let at = "";
/** NativeReplay's next record. */
const next = () => {
    const recorded = offset + 4 <= native.stdout.length ? native.stdout.readUInt32LE(offset) : 0;
    const expected = native.stdout.subarray(offset + 4, offset + 4 + recorded);
    offset += 4 + expected.length;
    steps += 1;
    return expected;
};
/** Compares the first `count` bytes or words of `module`'s output buffer with `expected`, and returns the words. */
const check = (module, count, expected, words = false) => {
    const length = count * (words ? 4 : 1);
    const bytes = output(module, length);
    if (!expected.equals(bytes) && mismatches.at(-1) !== at) mismatches.push(at);
    return new Uint32Array(bytes.buffer, 0, length >> 2);
};
/** Compares the view module's output buffer with NativeReplay's next record. */
const record = (count, words = false) => check(thrush, count, next(), words);
// The view's layout at 2× with the Mac's padding and a browser's 13-point monospaced font, which can't measure the
// underline.
const padding = [10, 12, 10, 12];
const font = [13, 18 / 14, 7.8271484375, 12.3720703125, 6.8310546875, 9.4248046875, NaN, NaN, 1.0947265625];
const layout = (terminal, width, height) =>
    record(thrush.thrush_layout(terminal, width, height, 0, 2, ...padding, ...font), true);
const setTheme = (terminal, dark) => {
    const count = thrush.thrush_default_theme(dark ? 1 : 0);
    input(thrush, output(thrush, count * 4));
    record(thrush.thrush_theme(terminal) >> 1);
};
const encoder = new TextEncoder();
const store = (text) => {
    const bytes = encoder.encode(text);
    input(thrush, bytes);
    return bytes.length;
};
// The clock the view draws by advances a tenth of a second with each frame, so blinks and held synchronized
// output change between them.
let clock = 0;
const draw = (terminal, focused = true) => {
    frames += 1;
    clock += 0.1;
    return record(thrush.thrush_frame(terminal, 1, 1, focused ? 1 : 0, clock, 1, 0, 0, -1), true);
};
/**
 * Keys that type no character, as `thrush_key` counts them, and the characters of chords, each with its
 * modifiers, then text typed and pasted, under the modes each capture leaves.
 */
const keys = [
    [0, 0],
    [3, 1],
    [9, 0],
    [10, 0],
    [11, 4],
    [12, 1],
    [18, 0],
    [25, 6],
    [4, 2],
    [7, 0],
];
const characterKeys = [
    [0x63, 0x43, 4],
    [0x63, 0x43, 5],
    [0x32, 0x40, 5],
    [0x78, 0x58, 2],
    [0xe9, 0xc9, 2],
    [0x1f426, 0, 4],
    [0x61, 0x41, 0],
];
const texts = [
    ["hello", false],
    ["é🐦", false],
    ["one\ntwo\r\n", true],
];

for (const capture of captures) {
    at = `${capture.path} before its events`;
    const terminal = thrush.thrush_new(capture.columns, capture.rows, capture.history ?? 1000);
    const server = core.thrush_new(capture.columns, capture.rows, capture.history ?? 1000);
    // A terminal has no view to draw until its first layout.
    draw(terminal);
    let canvas = layout(terminal, 0, 0);
    canvas = layout(terminal, canvas[2], canvas[3]);
    setTheme(terminal, true);
    let frame = draw(terminal);
    capture.events.forEach((event, index) => {
        at = `${capture.path} after event ${index}`;
        if (event.resize) {
            // The first layout finds the new grid's canvas, and the second lays the view out on it.
            thrush.thrush_resize(terminal, event.resize.columns, event.resize.rows);
            core.thrush_resize(server, event.resize.columns, event.resize.rows);
            canvas = layout(terminal, canvas[2], canvas[3]);
            canvas = layout(terminal, canvas[2], canvas[3]);
        }
        if (event.bytes) {
            const bytes = Buffer.from(event.bytes, "base64");
            for (const [module, handle] of [
                [thrush, terminal],
                [core, server],
            ]) {
                input(module, bytes);
                check(module, module.thrush_write(handle, bytes.length), next());
            }
        }
        check(core, core.thrush_replay(server), next());
        frame = draw(terminal);
    });
    at = `${capture.path} scrolling its history`;
    const latest = frame[9];
    const step = Math.floor(latest / 8) + 3;
    for (let target = latest; target > 0;) {
        target = Math.max(0, target - step);
        thrush.thrush_scroll_to(terminal, target);
        draw(terminal);
    }
    thrush.thrush_end_scroll(terminal);
    draw(terminal);
    thrush.thrush_scroll_to_latest(terminal);
    at = `${capture.path} pointing`;
    // A double click and a drag select by word, or reach a program that tracks the pointer, then a wheel turns.
    for (const [event, x, y] of [
        [0, 100, 100],
        [1, 400, 300],
        [2, 400, 300],
    ]) {
        record(thrush.thrush_pointer(terminal, event, 0, 2, 0, x, y) >> 6);
    }
    record(thrush.thrush_selected_text(terminal));
    draw(terminal);
    record(Math.max(0, thrush.thrush_wheel(terminal, -200, 0, 100, 100)));
    thrush.thrush_end_scroll(terminal);
    at = `${capture.path} taking input`;
    for (const [number, modifiers] of keys) record(thrush.thrush_key(terminal, number, modifiers));
    for (const [scalar, shifted, modifiers] of characterKeys) {
        record(thrush.thrush_character_key(terminal, scalar, shifted, modifiers));
    }
    for (const [text, paste] of texts) record(thrush.thrush_text(terminal, store(text), paste ? 1 : 0));
    record(thrush.thrush_focus(terminal, 0));
    setTheme(terminal, false);
    draw(terminal, false);
    record(thrush.thrush_focus(terminal, 1));
    at = `${capture.path} after a reset`;
    thrush.thrush_reset(terminal, 0, 0, 0, -1);
    draw(terminal);
    thrush.thrush_dispose(terminal);
    core.thrush_dispose(server);
}

if (offset !== native.stdout.length) mismatches.push("NativeReplay took more steps than the Wasm modules");
console.log(`${steps} steps through ${captures.length} captures, ${frames} of them frames`);
for (const mismatch of mismatches.slice(0, 20)) console.log(`differs from native: ${mismatch}`);
process.exit(mismatches.length === 0 ? 0 : 1);
