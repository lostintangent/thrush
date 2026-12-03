// Captures the s3 page in Chromium, WebKit and Firefox at 2×, beside the Metal renderer's drawing of the same
// screens, and times drawing in each. Run `bun run build` first, and WebFrame for the Metal drawings.
// Usage: bun capture.ts <WebFrame's output directory> <directory for the captures>

import { chromium, firefox, webkit, type BrowserType } from "playwright-core";
import { mkdirSync } from "node:fs";
import { join, resolve } from "node:path";

const [frames, out] = process.argv.slice(2).map((path) => resolve(path!));
if (!frames || !out) throw new Error("Usage: bun capture.ts <frames> <out>");
mkdirSync(out, { recursive: true });
const root = import.meta.dir,
    captures = join(root, "../../Tests/Fixtures/reference/conformance/programs");
const server = Bun.serve({
    port: 0,
    async fetch(request: Request) {
        const path = decodeURIComponent(new URL(request.url).pathname);
        const [, first = "", ...rest] = path.split("/");
        const file =
            first === "captures"
                ? join(captures, ...rest)
                : first === "frames"
                  ? join(frames, ...rest)
                  : first === "out"
                    ? join(out, ...rest)
                    : join(root, path === "/" ? "index.html" : path);
        const body = Bun.file(file);
        return (await body.exists()) ? new Response(body) : new Response("Not found", { status: 404 });
    },
});

const screens = [
    ["copilot", "Edit permission"],
    ["decorations", "Spelling in true color"],
] as const;
const browsers: [string, BrowserType][] = [
    ["chromium", chromium],
    ["webkit", webkit],
    ["firefox", firefox],
];
// Headless Chromium draws WebGL in software unless it's told to use the GPU through ANGLE's Metal backend.
const options: Record<string, object> = {
    chromium: {
        args: ["--use-angle=metal", "--ignore-gpu-blocklist", "--enable-gpu"],
    },
};
const report: Record<string, unknown> = {};
for (const [name, type] of browsers) {
    let browser;
    try {
        browser = await type.launch(options[name]);
    } catch (error) {
        report[name] = { launched: false, error: String(error).split("\n")[0] };
        continue;
    }
    const entry: Record<string, unknown> = {
        launched: true,
        version: browser.version(),
        screens: [],
    };
    report[name] = entry;
    const page = await browser.newPage({
        deviceScaleFactor: 2,
        viewport: { width: 1000, height: 700 },
    });
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    for (const [program, checkpoint] of screens) {
        for (const appearance of ["dark", "light"]) {
            const query = new URLSearchParams({ program, checkpoint, appearance });
            await page.goto(`${server.url}?${query}`);
            await page.waitForSelector("body[data-ready]", { timeout: 20_000 }).catch(() => {});
            const file = `${program}-${checkpoint.replaceAll(" ", "-")}-${appearance}`;
            await page
                .locator("#terminal")
                .screenshot({ path: join(out, `${file}.${name}.png`) })
                .catch((error) => errors.push(String(error)));
            (entry.screens as unknown[]).push(await page.evaluate("window.results").catch(() => undefined));
        }
    }
    await page.goto(`${server.url}?program=copilot&checkpoint=Edit%20permission&appearance=dark`);
    await page.waitForSelector("body[data-ready]", { timeout: 20_000 }).catch(() => {});
    entry.gpu = await page.evaluate(() => {
        const gl = document.createElement("canvas").getContext("webgl2");
        const info = gl?.getExtension("WEBGL_debug_renderer_info");
        return info ? gl!.getParameter(info.UNMASKED_RENDERER_WEBGL) : gl?.getParameter(gl.RENDERER);
    });
    entry.timings = await page.evaluate("measure().timings").catch((error) => String(error));
    entry.errors = errors;
    await browser.close();
}
await Bun.write(join(out, "report.json"), JSON.stringify(report, null, 2));
console.log(JSON.stringify(report, null, 2));
server.stop();
