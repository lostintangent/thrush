// Times Thrush's browser view beside xterm.js with its WebGL and Unicode 11 addons in Chromium and WebKit, which
// stands in for Safari. Each round opens each terminal in a fresh page at 200 × 60 and measures three things:
// - Its first frame: how long after the page starts to load it has drawn a 64 KiB screen of a shell's output.
// - Typing: from each key's event to the end of the frame that shows its echo, which the page writes back at once.
// - Heavy output: each of the comparison's workloads, repeated whole to at least 4 MiB, arrives twice in messages of
//   16 KiB, or up to the end of a synchronized update open there, as a program writes one whole. Paced at 8 MB/s,
//   faster than a shell's output reaches a page, it measures how long each frame takes to draw, how far apart frames
//   are, and how long after the last message its frame ends. The paced run goes first, so the wide workload's frames
//   draw glyphs the terminal hasn't drawn before. Then all at once, it measures how long the terminal takes to show
//   it all.
// The terminals take turns going first. A run fails if a page throws or a key's echo doesn't show. Wasm/build.ts must
// have built Wasm/out/package. It prints browser.md's table, and .build/benchmarks/browser.json keeps every sample.
// Usage: bun Benchmarks/browser/run.ts [--rounds <count>] [--keys <count>] [chromium | webkit ...]

import { execFileSync } from "node:child_process";
import { existsSync } from "node:fs";
import { cpus, loadavg } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { type Browser, inEachBrowser } from "../../Wasm/test/browser/browsers.ts";
import type { Keystroke, Output } from "./page.ts";

const { values, positionals } = parseArgs({
    args: process.argv.slice(2),
    options: { rounds: { type: "string", default: "5" }, keys: { type: "string", default: "60" } },
    allowPositionals: true,
});
const rounds = Number(values.rounds);
const keys = Number(values.keys);
const terminals = ["thrush", "xterm"] as const;
const workloads = ["shell", "vim", "codex", "sgr", "wide"];
const chunk = 16_384;
/** Each workload repeats whole to at least this many bytes, and arrives at once or at `rate` bytes a second. */
const outputBytes = 4 << 20;
const rate = 8_000_000;
const size = { width: 1720, height: 1080 };

const here = import.meta.dir;
const root = join(here, "../..");
const pack = join(root, "Wasm/out/package");
if (!existsSync(join(pack, "index.js"))) throw new Error("Build the package first with `bun Wasm/build.ts`.");
const generated = join(root, ".build/browser-benchmark/workloads");
execFileSync("python3", [join(root, "Benchmarks/comparison/workloads.py"), generated], { stdio: "ignore" });

const built = await Bun.build({
    entrypoints: terminals.map((terminal) => join(here, `${terminal}.ts`)),
    external: ["thrush", "@xterm/*"],
    target: "browser",
    minify: true,
});
if (!built.success) throw new AggregateError(built.logs, "The pages didn't build");
const scripts = Object.fromEntries(
    await Promise.all(built.outputs.map(async (output) => [output.path.replace(/^\.\//, ""), await output.text()])),
);
const imports = {
    thrush: "/package/index.js",
    "@xterm/xterm": "/xterm/xterm/lib/xterm.mjs",
    "@xterm/addon-webgl": "/xterm/addon-webgl/lib/addon-webgl.mjs",
    "@xterm/addon-unicode11": "/xterm/addon-unicode11/lib/addon-unicode11.mjs",
};
const page = (terminal: string) => `<!doctype html>
<html>
    <head>
        <meta charset="utf-8" />
        <script type="importmap">${JSON.stringify({ imports })}</script>
        ${terminal === "xterm" ? '<link rel="stylesheet" href="/xterm/xterm/css/xterm.css" />' : ""}
        <style>
            body { margin: 0; }
            #terminal { width: 1700px; height: 1040px; }
        </style>
        <script type="module" src="/${terminal}.js"></script>
    </head>
    <body>
        <div id="terminal"></div>
    </body>
</html>`;
const repeated = async (name: string) => {
    const bytes = await Bun.file(join(generated, `${name}.bin`)).bytes();
    const copies = Math.ceil(outputBytes / bytes.length),
        output = new Uint8Array(copies * bytes.length);
    for (let copy = 0; copy < copies; copy++) output.set(bytes, copy * bytes.length);
    return output;
};
const streams = Object.fromEntries(await Promise.all(workloads.map(async (name) => [name, await repeated(name)])));
// A page isolated from other origins gets a clock fine enough to time a frame: 5 µs in Chromium and 20 µs in WebKit,
// rather than 100 µs and 1 ms.
const headers = (type: string) => ({
    "Content-Type": type,
    "Cross-Origin-Opener-Policy": "same-origin",
    "Cross-Origin-Embedder-Policy": "require-corp",
});
const file = (path: string) => {
    const found = Bun.file(path);
    return found.size ? new Response(found, { headers: headers(found.type) }) : new Response(null, { status: 404 });
};
const screen = (await Bun.file(join(generated, "shell.bin")).bytes()).subarray(0, 65_536);

const server = Bun.serve({
    port: 0,
    development: false,
    routes: {
        ...Object.fromEntries(
            terminals.flatMap((terminal) => [
                [`/${terminal}`, new Response(page(terminal), { headers: headers("text/html") })],
                [`/${terminal}.js`, new Response(scripts[`${terminal}.js`], { headers: headers("text/javascript") })],
            ]),
        ),
        "/package/*": (request) => file(join(pack, new URL(request.url).pathname.slice("/package/".length))),
        "/xterm/*": (request) =>
            file(join(here, "node_modules/@xterm", new URL(request.url).pathname.slice("/xterm/".length))),
        "/workloads/screen": new Response(screen, { headers: headers("application/octet-stream") }),
        "/workloads/:name": (request) =>
            new Response(streams[request.params.name], { headers: headers("application/octet-stream") }),
    },
});

interface Sample {
    /** When the first frame finished drawing, since the page started to load. */
    first: number;
    keystrokes: Keystroke[];
    /** Each workload as fast as the page takes it, and at the paced rate. */
    bursts: Record<string, Output>;
    paced: Record<string, Output>;
}

/** Times `terminal` in a fresh page of `browser`. */
async function measure(browser: Browser, name: string, terminal: string): Promise<Sample> {
    // Chromium's window sets its size and scale, which its page can't without losing its device pixels.
    const context = await browser.newContext({
        colorScheme: "dark",
        ...(name === "chromium" ? { viewport: null } : { viewport: size, deviceScaleFactor: 2 }),
    });
    const tab = await context.newPage();
    let failed: Error | undefined;
    tab.on("pageerror", (error) => (failed ??= error));
    await tab.goto(new URL(`/${terminal}`, server.url).href);
    const first = await tab.evaluate(async () => {
        while (!window.benchmark) await new Promise((resolve) => setTimeout(resolve, 1));
        return window.benchmark.first;
    });
    if (!(await tab.evaluate(() => crossOriginIsolated && devicePixelRatio === 2))) {
        throw new Error(`${name} didn't isolate the page or draw it at 2×`);
    }
    await tab.evaluate(() => window.benchmark.startTyping());
    for (let key = 0; key < keys; key++) {
        await tab.keyboard.press(String.fromCharCode(97 + (key % 26)));
        // Keys land at every point in a frame.
        await Bun.sleep(40 + Math.random() * 40);
    }
    await Bun.sleep(100);
    const keystrokes = await tab.evaluate(() => window.benchmark.typed());
    if (keystrokes.length !== keys) {
        throw new Error(`${name} showed ${keystrokes.length} of the ${keys} keys typed into ${terminal}`);
    }
    const output = (workload: string, rate: number) =>
        tab.evaluate((args) => window.benchmark.output(...args), [workload, chunk, rate] as const);
    const bursts: Record<string, Output> = {},
        paced: Record<string, Output> = {};
    for (const workload of workloads) {
        paced[workload] = await output(workload, rate);
        bursts[workload] = await output(workload, 0);
    }
    if (failed) throw new Error(`${name} failed in ${terminal}'s page: ${failed.message}`);
    await context.close();
    return { first, keystrokes, bursts, paced };
}

const before = loadavg();
/** What browser.md calls each browser. */
const titles: Record<string, string> = { chromium: "Chrome", webkit: "WebKit" };
/** Each browser by its title and version, with each terminal's samples, one a round. */
const results: Record<string, Record<(typeof terminals)[number], Sample[]>> = {};
await inEachBrowser(
    positionals,
    async (browser, name) => {
        const samples: (typeof results)[string] = { thrush: [], xterm: [] };
        results[`${titles[name]} ${browser.version()}`] = samples;
        for (let round = 0; round < rounds; round++) {
            for (const terminal of round % 2 ? terminals.toReversed() : terminals) {
                samples[terminal].push(await measure(browser, name, terminal));
            }
            console.error(`${name}: round ${round + 1} of ${rounds}`);
        }
    },
    [`--window-size=${size.width},${size.height}`],
);
server.stop();

function quantile(values: number[], share: number) {
    const sorted = values.toSorted((a, b) => a - b),
        at = (sorted.length - 1) * share,
        below = Math.floor(at);
    return sorted[below]! + (sorted[Math.ceil(at)]! - sorted[below]!) * (at - below);
}

/** What browser.md's table has a row for, each a quantile of what every round measured. */
const rows: [string, (sample: Sample) => number | number[], number?][] = [
    ["First frame drawn", (sample) => sample.first],
    ["Typing, key to frame, median", (sample) => sample.keystrokes.map((key) => key.latency)],
    ["Typing, key to frame, p95", (sample) => sample.keystrokes.map((key) => key.latency), 0.95],
    ["Typing, frame draws in", (sample) => sample.keystrokes.map((key) => key.drawing)],
    ...workloads.flatMap((name): typeof rows => [
        [`${name}: all at once, shown in`, (sample) => sample.bursts[name]!.duration],
        [`${name}: paced, frame draws in, median`, (sample) => sample.paced[name]!.drawings],
        [`${name}: paced, frame draws in, p95`, (sample) => sample.paced[name]!.drawings, 0.95],
        [`${name}: paced, frame gap, median`, (sample) => sample.paced[name]!.gaps],
        [`${name}: paced, last shown after`, (sample) => sample.paced[name]!.behind],
    ]),
];
const milliseconds = (value: number) => {
    const digits = value < 10 ? 2 : value < 100 ? 1 : 0;
    return value.toLocaleString("en-US", { minimumFractionDigits: digits, maximumFractionDigits: digits });
};
const table = [
    ["Milliseconds", ...Object.keys(results).flatMap((browser) => [`${browser} Thrush`, "xterm"])],
    ["---", ...Object.keys(results).flatMap(() => ["---:", "---:"])],
    ...rows.map(([label, value, share = 0.5]) => [
        label,
        ...Object.values(results).flatMap((samples) =>
            terminals.map((terminal) => milliseconds(quantile(samples[terminal].flatMap(value), share))),
        ),
    ]),
];
console.log(table.map((row) => `| ${row.join(" | ")} |`).join("\n"));

const report = {
    recordedAt: new Date().toISOString(),
    commit: execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim(),
    machine: cpus()[0]?.model,
    load: { before, after: loadavg() },
    rounds,
    keys,
    results,
};
const path = join(root, ".build/benchmarks/browser.json");
await Bun.write(path, `${JSON.stringify(report, null, 2)}\n`);
console.log(`Report ${path}`);
