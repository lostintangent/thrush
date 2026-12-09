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

const context = await browser.newContext({ colorScheme: "dark", viewport: null });
await context.addInitScript(() => { (globalThis as any).f74 = { mode: "main", times: [], after: [] }; });
const tab = await context.newPage();
await tab.goto(new URL(`/thrush`, server.url).href);
await tab.evaluate(async () => { while (!window.benchmark) await new Promise((r) => setTimeout(r, 1)); return window.benchmark.first; });
const cdp = await context.newCDPSession(tab);
await cdp.send("Profiler.enable");
await cdp.send("Profiler.setSamplingInterval", { interval: 25 });
const phases = (process.env.PHASES ?? "typing,shell").split(",");
for (const phase of phases) {
    await cdp.send("Profiler.start");
    if (phase === "typing") {
        await tab.evaluate(() => window.benchmark.startTyping());
        for (let k = 0; k < 150; k++) { await tab.keyboard.press(String.fromCharCode(97 + (k % 26))); await Bun.sleep(30); }
        await Bun.sleep(100);
    } else {
        for (let r = 0; r < 3; r++) await tab.evaluate(([w, chunk, rate]) => window.benchmark.output(w, chunk, rate), [phase, chunk, rate] as const);
    }
    const { profile } = await cdp.send("Profiler.stop") as any;
    await Bun.write(`/tmp/demo-f74-exp/${phase}.cpuprofile`, JSON.stringify(profile));
    // total and self time per function, and time under each wasm export
    const nodes = new Map<number, any>(profile.nodes.map((n: any) => [n.id, n]));
    const parent = new Map<number, number>();
    for (const n of profile.nodes) for (const c of n.children ?? []) parent.set(c, n.id);
    const dt = profile.timeDeltas as number[];
    const self = new Map<string, number>(), total = new Map<string, number>(), underFrame = new Map<string, number>();
    let frameTotal = 0, rafTotal = 0;
    for (let i = 0; i < profile.samples.length; i++) {
        const t = (dt[i + 1] ?? 0) / 1000;
        let id: number | undefined = profile.samples[i];
        const n0 = nodes.get(id!);
        const name = (n: any) => `${n.callFrame.functionName || "(anon)"}${n.callFrame.url ? "" : ""}`;
        self.set(name(n0), (self.get(name(n0)) ?? 0) + t);
        const seen = new Set<string>();
        let inFrame = false, inRaf = false;
        const chain: string[] = [];
        while (id !== undefined) { const n = nodes.get(id); const nm = name(n); chain.push(nm); if (!seen.has(nm)) { seen.add(nm); total.set(nm, (total.get(nm) ?? 0) + t); } id = parent.get(id); }
        if (chain.some((c) => c.includes("thrush_frame"))) { frameTotal += t; underFrame.set(name(n0), (underFrame.get(name(n0)) ?? 0) + t); }
        if (chain.some((c) => c === "draw" || c.includes("#draw"))) rafTotal += t;
    }
    const top = (m: Map<string, number>, k = 25) => [...m].sort((a, b) => b[1] - a[1]).slice(0, k).map(([n, v]) => `${v.toFixed(2).padStart(8)}  ${n}`).join("\n");
    const frames = (globalThis as any).x;
    const segs = await tab.evaluate(() => { const f = (globalThis as any).f74; const t = f.times; f.times = []; return t.length; });
    console.log(`== ${phase}: ${segs} frames, thrush_frame ${frameTotal.toFixed(1)} ms, draw ${rafTotal.toFixed(1)} ms`);
    console.log("-- self time under thrush_frame\n" + top(underFrame, 30));
    console.log("-- total time\n" + top(total, 40));
}
await browser.close(); server.stop();
