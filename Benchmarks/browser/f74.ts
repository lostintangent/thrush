// f74 experiment: times Thrush's frames in Chromium with each copy mode beside xterm, with the renderer's own segments.
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { loadavg } from "node:os";
import { chromium } from "playwright-core";

const args = process.argv.slice(2);
const rounds = Number(args[0] ?? 3);
const modes = (args[1] ?? "main,direct,skip,over,band").split(",");
const workloads = (args[2] ?? "shell,vim,codex").split(",");
const pack = process.env.PKG ?? "/tmp/demo-f74-exp/pkg";
const keys = 60, chunk = 16_384, rate = 8_000_000, outputBytes = 4 << 20;
const size = { width: 1720, height: 1080 };
const here = import.meta.dir, root = join(here, "../..");
const generated = join(root, ".build/browser-benchmark/workloads");
execFileSync("python3", [join(root, "Benchmarks/comparison/workloads.py"), generated], { stdio: "ignore" });
const built = await Bun.build({ entrypoints: ["thrush", "xterm"].map((t) => join(here, `${t}.ts`)), external: ["thrush", "@xterm/*"], target: "browser", minify: true });
if (!built.success) throw new AggregateError(built.logs);
const scripts = Object.fromEntries(await Promise.all(built.outputs.map(async (o) => [o.path.replace(/^\.\//, ""), await o.text()])));
const imports = { thrush: "/package/index.js", "@xterm/xterm": "/xterm/xterm/lib/xterm.mjs", "@xterm/addon-webgl": "/xterm/addon-webgl/lib/addon-webgl.mjs", "@xterm/addon-unicode11": "/xterm/addon-unicode11/lib/addon-unicode11.mjs" };
const page = (terminal: string) => `<!doctype html><html><head><meta charset="utf-8" /><script type="importmap">${JSON.stringify({ imports })}</script>${terminal === "xterm" ? '<link rel="stylesheet" href="/xterm/xterm/css/xterm.css" />' : ""}<style>body { margin: 0; } #terminal { width: 1700px; height: 1040px; }</style><script type="module" src="/${terminal}.js"></script></head><body><div id="terminal"></div></body></html>`;
const repeated = async (name: string) => { const bytes = await Bun.file(join(generated, `${name}.bin`)).bytes(); const copies = Math.ceil(outputBytes / bytes.length), out = new Uint8Array(copies * bytes.length); for (let c = 0; c < copies; c++) out.set(bytes, c * bytes.length); return out; };
const streams = Object.fromEntries(await Promise.all(workloads.map(async (n) => [n, await repeated(n)])));
const headers = (type: string) => ({ "Content-Type": type, "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp" });
const file = (path: string) => { const f = Bun.file(path); return f.size ? new Response(f, { headers: headers(f.type) }) : new Response(null, { status: 404 }); };
const screen = (await Bun.file(join(generated, "shell.bin")).bytes()).subarray(0, 65_536);
const server = Bun.serve({ port: 0, development: false, routes: {
    ...Object.fromEntries(["thrush", "xterm"].flatMap((t) => [[`/${t}`, new Response(page(t), { headers: headers("text/html") })], [`/${t}.js`, new Response(scripts[`${t}.js`], { headers: headers("text/javascript") })]])),
    "/package/*": (r) => file(join(pack, new URL(r.url).pathname.slice("/package/".length))),
    "/xterm/*": (r) => file(join(here, "node_modules/@xterm", new URL(r.url).pathname.slice("/xterm/".length))),
    "/workloads/screen": new Response(screen, { headers: headers("application/octet-stream") }),
    "/workloads/:name": (r) => new Response(streams[r.params.name], { headers: headers("application/octet-stream") }),
} });
const load0 = loadavg()[0];
const browser = await chromium.launch({ args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist", "--force-device-scale-factor=2", `--window-size=${size.width},${size.height}`] });
const runs = [...modes, "xterm"];
type Sample = { typing: number[]; latency: number[]; paced: Record<string, number[]>; seg: Record<string, number[][]>; after: Record<string, number[]> };
const samples: Record<string, Sample[]> = Object.fromEntries(runs.map((r) => [r, []]));
for (let round = 0; round < rounds; round++) {
    const order = runs.map((_, i) => runs[(i + round) % runs.length]!);
    for (const run of order) {
        const terminal = run === "xterm" ? "xterm" : "thrush";
        const context = await browser.newContext({ colorScheme: "dark", viewport: null });
        if (terminal === "thrush") await context.addInitScript((mode) => { (globalThis as any).f74 = { mode, times: [], after: [] }; }, run);
        const tab = await context.newPage();
        let failed: Error | undefined;
        tab.on("pageerror", (e) => (failed ??= e));
        await tab.goto(new URL(`/${terminal}`, server.url).href);
        await tab.evaluate(async () => { while (!window.benchmark) await new Promise((r) => setTimeout(r, 1)); return window.benchmark.first; });
        const mark = () => tab.evaluate(() => { const f = (globalThis as any).f74; return f ? [f.times.length, f.after.length] : [0, 0]; });
        const take = (from: number[]) => tab.evaluate((from) => { const f = (globalThis as any).f74; return f ? [f.times.slice(from[0]), f.after.slice(from[1])] : [[], []]; }, from);
        const sample: Sample = { typing: [], latency: [], paced: {}, seg: {}, after: {} };
        let m = await mark();
        await tab.evaluate(() => window.benchmark.startTyping());
        for (let k = 0; k < keys; k++) { await tab.keyboard.press(String.fromCharCode(97 + (k % 26))); await Bun.sleep(40 + Math.random() * 40); }
        await Bun.sleep(100);
        const typed = await tab.evaluate(() => window.benchmark.typed());
        if (typed.length !== keys) throw new Error(`${run} showed ${typed.length} keys`);
        sample.typing = typed.map((k) => k.drawing); sample.latency = typed.map((k) => k.latency);
        let [segs, after] = await take(m); sample.seg.typing = segs; sample.after.typing = after;
        for (const w of workloads) {
            m = await mark();
            const out = await tab.evaluate(([w, chunk, rate]) => window.benchmark.output(w, chunk, rate), [w, chunk, rate] as const);
            sample.paced[w] = out.drawings;
            [segs, after] = await take(m); sample.seg[w] = segs; sample.after[w] = after;
            await tab.evaluate(([w, chunk]) => window.benchmark.output(w, chunk, 0), [w, chunk] as const);
        }
        if (failed) throw new Error(`${run}: ${failed.message}`);
        samples[run]!.push(sample);
        await context.close();
    }
    console.error(`round ${round + 1} of ${rounds}`);
}
await browser.close(); server.stop();
const q = (v: number[], s = 0.5) => { const a = v.toSorted((x, y) => x - y); if (!a.length) return NaN; const at = (a.length - 1) * s, b = Math.floor(at); return a[b]! + (a[Math.min(b + 1, a.length - 1)]! - a[b]!) * (at - b); };
const f = (x: number) => x.toFixed(3).padStart(8);
console.log(`load ${load0.toFixed(1)} -> ${loadavg()[0].toFixed(1)}`);
console.log("run".padEnd(8) + ["typing", "typ95", ...workloads.flatMap((w) => [w, w + "95"])].map((h) => h.padStart(8)).join(""));
for (const run of runs) {
    const s = samples[run]!;
    const cols = [q(s.flatMap((x) => x.typing)), q(s.flatMap((x) => x.typing), 0.95), ...workloads.flatMap((w) => [q(s.flatMap((x) => x.paced[w]!)), q(s.flatMap((x) => x.paced[w]!), 0.95)])];
    console.log(run.padEnd(8) + cols.map(f).join(""));
}
console.log("segments, medians in ms: frame(wasm) upload draw copy after | copied px rows");
for (const run of modes) {
    for (const phase of ["typing", ...workloads]) {
        const segs = samples[run]!.flatMap((x) => x.seg[phase]!), after = samples[run]!.flatMap((x) => x.after[phase]!);
        console.log(`${run.padEnd(8)}${phase.padEnd(8)}` + [0, 1, 2, 3].map((i) => f(q(segs.map((s) => s[i]!)))).join("") + f(q(after)) + " |" + f(q(segs.map((s) => s[4]!))) + f(q(segs.map((s) => s[5]!))) + `  n=${segs.length}`);
    }
}
await Bun.write("/tmp/demo-f74-exp/result.json", JSON.stringify(samples));
