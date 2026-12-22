import { spawnSync } from "node:child_process";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { core as base64 } from "../out/package/module.js";
import { compile, input, output, start, startView } from "../src/wasm.ts";

// Checks that ThrushCore behaves and draws the same in WebAssembly as natively. It calls thrush.wasm, the view's
// module, and the module thrush/core carries in module.js through every program capture in the reference fixtures.
// Then NativeReplay, which links both modules' exports, makes the same calls natively. Each must return the same, and
// leave the same reply, replay, layout and frame, byte for byte. A last capture writes numbers too large for
// WebAssembly's 32-bit Int into every control sequence and a command's exit status. Each module keeps its own
// terminal, and both take each write and resize. The core's terminal has no view or theme, as a server's doesn't,
// and replays. The view's draws, and its frames end with a staged scroll up through its history. Then the view takes
// keys, text and a paste, loses focus, draws in the light theme, regains focus and resets.
// Usage: bun test/identity.mjs <path to NativeReplay>

const fixtures = new URL("../../Tests/Fixtures/reference/", import.meta.url).pathname;
const captures = readdirSync(fixtures, { recursive: true })
    .filter((path) => path.endsWith(".capture.json"))
    .sort()
    .map((path) => ({ path, ...JSON.parse(readFileSync(join(fixtures, path), "utf8")) }))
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
captures.push(counts);

/** What the check is doing, which names a call that differs. */
let at = "";

/** One of the modules, with each call the check makes on it, for NativeReplay to make too. */
class Module {
    calls = [];
    #exports;
    #input;

    constructor(exports) {
        this.#exports = exports;
    }

    /** Copies `bytes` into the input buffer for the next call. */
    store(bytes) {
        input(this.#exports, bytes);
        this.#input = Buffer.from(bytes).toString("base64");
        return bytes.length;
    }

    /** Calls the export `thrush_<name>`. */
    call(name, ...values) {
        const result = this.#exports[`thrush_${name}`](...values);
        this.calls.push({ at, name, values: values.map(Number), input: this.#input, result });
        this.#input = undefined;
        return result;
    }

    /** The first `length` bytes the last call left in the output buffer. */
    output(length) {
        const bytes = output(this.#exports, length);
        this.calls.at(-1).output = Buffer.from(bytes).toString("base64");
        return bytes;
    }
}

const view = new Module(
    startView(new WebAssembly.Module(readFileSync(new URL("../out/package/thrush.wasm", import.meta.url)))),
);
const core = new Module(start(compile(base64)));

/** Makes a call on the view's module that returns how many bytes it left. */
const send = (name, ...values) => view.output(view.call(name, ...values));
/** Makes a call on the view's module that returns how many words it left, and returns those. */
const words = (name, ...values) => new Uint32Array(view.output(view.call(name, ...values) * 4).buffer);
// The view's layout at 2× with the Mac's padding and a browser's 13-point monospaced font, which can't measure the
// underline.
const padding = [10, 12, 10, 12];
const font = [13, 18 / 14, 7.8271484375, 12.3720703125, 6.8310546875, 9.4248046875, NaN, NaN, 1.0947265625];
const layout = (terminal, width, height) => words("layout", terminal, width, height, 0, 2, ...padding, ...font);
const setTheme = (terminal, dark) => {
    view.store(new Uint8Array(words("default_theme", dark).buffer));
    view.output(view.call("theme", terminal) >> 1);
};
// The clock the view draws by advances a tenth of a second with each frame, so blinks and held synchronized
// output change between them.
let clock = 0;
const draw = (terminal, focused = true) => {
    clock += 0.1;
    return words("frame", terminal, true, true, focused, clock, true, 0, false, -1);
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

for (const { path, columns, rows, history = 1000, events } of captures) {
    at = `${path} before its events`;
    const terminal = view.call("new", columns, rows, history);
    const server = core.call("new", columns, rows, history);
    // A terminal has no view to draw until its first layout.
    draw(terminal);
    let canvas = layout(terminal, 0, 0);
    canvas = layout(terminal, canvas[2], canvas[3]);
    setTheme(terminal, true);
    let frame = draw(terminal);
    for (const [index, event] of events.entries()) {
        at = `${path} after event ${index}`;
        if (event.resize) {
            // The first layout finds the new grid's canvas, and the second lays the view out on it.
            view.call("resize", terminal, event.resize.columns, event.resize.rows);
            core.call("resize", server, event.resize.columns, event.resize.rows);
            canvas = layout(terminal, canvas[2], canvas[3]);
            canvas = layout(terminal, canvas[2], canvas[3]);
        }
        if (event.bytes) {
            const bytes = Buffer.from(event.bytes, "base64");
            send("write", terminal, view.store(bytes));
            core.output(core.call("write", server, core.store(bytes)));
        }
        core.output(core.call("replay", server));
        frame = draw(terminal);
    }
    at = `${path} scrolling its history`;
    // Scrolls up through history to its top in steps that land between rows, then goes back to the latest.
    const latest = frame[7];
    const step = Math.floor(latest / 8) + 3;
    for (let target = latest; target > 0;) {
        target = Math.max(0, target - step);
        view.call("scroll_to", terminal, target);
        draw(terminal);
    }
    view.call("end_scroll", terminal);
    draw(terminal);
    view.call("scroll_to_latest", terminal);
    at = `${path} pointing`;
    // A double click and a drag select by word, or reach a program that tracks the pointer, then a wheel turns.
    for (const [event, x, y] of [
        [0, 100, 100],
        [1, 400, 300],
        [2, 400, 300],
    ]) {
        view.output(view.call("pointer", terminal, event, 0, 2, 0, x, y) >> 6);
    }
    send("selected_text", terminal);
    draw(terminal);
    view.output(Math.max(0, view.call("wheel", terminal, -200, 0, 100, 100)));
    view.call("end_scroll", terminal);
    at = `${path} taking input`;
    for (const [number, modifiers] of keys) send("key", terminal, number, modifiers);
    for (const [scalar, shifted, modifiers] of characterKeys) {
        send("character_key", terminal, scalar, shifted, modifiers);
    }
    for (const [text, paste] of texts) send("text", terminal, view.store(new TextEncoder().encode(text)), paste);
    send("focus", terminal, false);
    setTheme(terminal, false);
    draw(terminal, false);
    send("focus", terminal, true);
    at = `${path} after a reset`;
    view.call("reset", terminal, 0, 0, false, -1);
    draw(terminal);
    view.call("dispose", terminal);
    core.call("dispose", server);
}

const calls = view.calls.length + core.calls.length;
console.log(`${calls} calls through ${captures.length} captures, ${Math.round(clock * 10)} of them frames`);
for (const { calls } of [view, core]) {
    const native = spawnSync(process.argv[2], { input: JSON.stringify(calls), stdio: ["pipe", "inherit", "inherit"] });
    if (native.status !== 0) process.exitCode = 1;
}
