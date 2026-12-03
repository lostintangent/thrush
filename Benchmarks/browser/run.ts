// Times Thrush's browser view beside xterm.js with its WebGL and Unicode 11 addons in Chromium and WebKit, which
// stands in for Safari. Each round opens each terminal in a fresh page at 200 × 60 and measures three things:
// - Its first frame: how long after the page starts to load the terminal shows a 64 KiB screen of a shell's output.
// - Typing: from each key's event to the end of the frame that shows its echo, which the page writes back at once.
// - Heavy output: each of the comparison's workloads, repeated whole to at least 4 MiB, arrives twice in messages of
//   16 KiB, or up to the end of a synchronized update open there, as a program writes one whole. Paced at 8 MB/s,
//   faster than a shell's output reaches a page, it measures how long each frame takes to draw, how far apart frames
//   are, and how long after the last message its frame ends. The paced run goes first, so the wide workload's frames
//   draw glyphs the terminal hasn't drawn before. Then all at once, it measures how long the terminal takes to show
//   it all.
// The terminals take turns going first. A run fails if a page throws or a key's echo doesn't show. Wasm/build.ts must
// have built Wasm/out/package. The report goes to .build/benchmarks/browser.json.
// Usage: bun Benchmarks/browser/run.ts [--rounds <count>] [--keys <count>] [chromium | webkit ...]

import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, writeFileSync } from "node:fs";
import { cpus, loadavg } from "node:os";
import { join } from "node:path";
import { parseArgs } from "node:util";
import { type BrowserType, chromium, webkit } from "playwright-core";
import type { FirstFrame, Keystroke, Output } from "./page.ts";

const { values, positionals } = parseArgs({
    args: process.argv.slice(2),
    options: { rounds: { type: "string", default: "5" }, keys: { type: "string", default: "60" } },
    allowPositionals: true,
});
const rounds = Number(values.rounds);
const keys = Number(values.keys);
const types: Record<string, BrowserType> = { chromium, webkit };
const browsers = positionals.length ? positionals : Object.keys(types);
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
    first: FirstFrame;
    keystrokes: Keystroke[];
    /** Each workload as fast as the page takes it, and at the paced rate. */
    bursts: Record<string, Output>;
    paced: Record<string, Output>;
}

const environment = () => ({ loadAverage: loadavg().map((load) => Number(load.toFixed(1))) });
const before = environment();
const results: Record<string, { version: string; scale: number; samples: Record<string, Sample[]> }> = {};
for (const name of browsers) {
    const type = types[name];
    if (!type) throw new Error(`No browser named ${name}`);
    // Headless Chromium draws WebGL in software unless it's let onto the GPU. It emulates a page's scale without the
    // device pixels a ResizeObserver reports, so it runs its window at 2× instead.
    const chrome = name === "chromium";
    const browser = await type.launch(
        chrome
            ? {
                  args: [
                      ...[
                          "--use-angle=metal",
                          "--enable-gpu",
                          "--ignore-gpu-blocklist",
                          "--force-device-scale-factor=2",
                      ],
                      `--window-size=${size.width},${size.height}`,
                  ],
              }
            : {},
    );
    const samples: Record<string, Sample[]> = { thrush: [], xterm: [] };
    let scale = 0;
    for (let round = 0; round < rounds; round++) {
        for (const terminal of round % 2 ? [...terminals].reverse() : terminals) {
            const context = await browser.newContext({
                colorScheme: "dark",
                ...(chrome ? { viewport: null } : { viewport: size, deviceScaleFactor: 2 }),
            });
            const tab = await context.newPage();
            let failed: Error | undefined;
            tab.on("pageerror", (error) => (failed ??= error));
            await tab.goto(new URL(`/${terminal}`, server.url).href);
            const first = await tab.evaluate(async () => {
                while (!window.benchmark) await new Promise((resolve) => setTimeout(resolve, 1));
                return window.benchmark.first;
            });
            scale = await tab.evaluate(() => devicePixelRatio);
            if (!(await tab.evaluate(() => crossOriginIsolated))) throw new Error(`${name} didn't isolate the page`);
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
            const bursts: Record<string, Output> = {},
                paced: Record<string, Output> = {};
            for (const workload of workloads) {
                const output = (rate: number) =>
                    tab.evaluate(([workload, chunk, rate]) => window.benchmark.output(workload, chunk, rate), [
                        workload,
                        chunk,
                        rate,
                    ] as const);
                paced[workload] = await output(rate);
                bursts[workload] = await output(0);
            }
            if (failed) throw new Error(`${name} failed in ${terminal}'s page: ${failed.message}`);
            samples[terminal]!.push({ first, keystrokes, bursts, paced });
            await context.close();
        }
        console.error(`${name}: round ${round + 1} of ${rounds}`);
    }
    results[name] = { version: browser.version(), scale, samples };
    await browser.close();
}
server.stop();

const median = (values: number[]) => quantile(values, 0.5);
function quantile(values: number[], share: number) {
    const sorted = values.toSorted((a, b) => a - b);
    if (!sorted.length) return Number.NaN;
    const at = (sorted.length - 1) * share,
        below = Math.floor(at);
    return sorted[below]! + (sorted[Math.min(below + 1, sorted.length - 1)]! - sorted[below]!) * (at - below);
}

const summary: Record<string, Record<string, unknown>> = {};
const lines: string[] = [];
const ms = (value: number) => value.toFixed(value < 10 ? 2 : 1);
for (const [name, { version, scale, samples }] of Object.entries(results)) {
    lines.push(`${name} ${version} at ${scale}×`, `  ${"".padEnd(40)}${"thrush".padStart(10)}${"xterm".padStart(10)}`);
    const row = (label: string, measure: (samples: Sample[]) => number) => {
        const [thrush, xterm] = terminals.map((terminal) => measure(samples[terminal]!));
        lines.push(`  ${label.padEnd(40)}${ms(thrush!).padStart(10)}${ms(xterm!).padStart(10)}`);
        return { thrush, xterm };
    };
    const browser: Record<string, unknown> = { version, scale };
    browser.firstFrame = {
        loaded: row("first frame: loaded", (samples) => median(samples.map((sample) => sample.first.loaded))),
        drawn: row("first frame: drawn", (samples) => median(samples.map((sample) => sample.first.drawn))),
        finished: row("first frame: GPU done", (samples) => median(samples.map((sample) => sample.first.finished))),
    };
    const keystrokes = (samples: Sample[]) => samples.flatMap((sample) => sample.keystrokes);
    browser.typing = {
        keystrokes: Object.fromEntries(terminals.map((terminal) => [terminal, keystrokes(samples[terminal]!).length])),
        latency: row("typing: key to frame, median", (samples) =>
            median(keystrokes(samples).map((key) => key.latency)),
        ),
        latency95: row("typing: key to frame, p95", (samples) =>
            quantile(
                keystrokes(samples).map((key) => key.latency),
                0.95,
            ),
        ),
        drawing: row("typing: frame draws in", (samples) => median(keystrokes(samples).map((key) => key.drawing))),
    };
    const quantiles = (label: string, values: (samples: Sample[]) => number[]) => ({
        median: row(`${label}, median`, (samples) => median(values(samples))),
        p95: row(`${label}, p95`, (samples) => quantile(values(samples), 0.95)),
    });
    browser.output = Object.fromEntries(
        workloads.map((workload) => {
            const bursts = (samples: Sample[]) => samples.map((sample) => sample.bursts[workload]!);
            const paced = (samples: Sample[]) => samples.map((sample) => sample.paced[workload]!);
            return [
                workload,
                {
                    burst: row(`${workload}: all at once, shown in`, (samples) =>
                        median(bursts(samples).map((output) => output.duration)),
                    ),
                    drawing: quantiles(`${workload}: paced, frame draws in`, (samples) =>
                        paced(samples).flatMap((output) => output.drawings),
                    ),
                    gap: quantiles(`${workload}: paced, frame gap`, (samples) =>
                        paced(samples).flatMap((output) => output.gaps),
                    ),
                    behind: row(`${workload}: paced, last shown after`, (samples) =>
                        median(paced(samples).map((output) => output.behind)),
                    ),
                },
            ];
        }),
    );
    summary[name] = browser;
}
console.log(lines.join("\n"));

const report = {
    schemaVersion: 1,
    recordedAt: new Date().toISOString(),
    commit: execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim(),
    machine: cpus()[0]?.model,
    environment: before,
    environmentAfter: environment(),
    method: {
        rounds,
        keys,
        messageBytes: chunk,
        rate,
        grid: "200 × 60",
        font: "Menlo 13",
        workloads: Object.fromEntries(workloads.map((name) => [name, streams[name]!.length])),
    },
    summary,
    results,
};
const output = join(root, ".build/benchmarks/browser.json");
mkdirSync(join(root, ".build/benchmarks"), { recursive: true });
writeFileSync(output, `${JSON.stringify(report, null, 2)}\n`);
console.log(`Report ${output}`);
