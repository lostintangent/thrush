// Compares the browser view with the Mac view. Each browser draws every program capture at each checkpoint in
// both default themes, and every frame must differ from the Mac's on under 0.5% of its pixels, or on less than
// the allowance a difference outside Thrush gives it. The Mac's frames come from
// `THRUSH_BROWSER_REFERENCES=<directory> swift test --filter writesTheBrowserViewsReferences`, and the page draws
// with out/package/thrush.wasm and the Mac's font. Images of the frames that differ, or of every frame with --all, go to
// .build/browser/<browser>.
// Usage: bun test/browser/run.ts <Mac references> [--all] [chromium | webkit | firefox ...]

import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { type BrowserType, chromium, firefox, webkit } from "playwright-core";
import page from "./index.html";
import type { Frame } from "./page.ts";

const share = 0.005;
/** Frames that differ for a reason outside Thrush, and the share of their pixels that may differ instead. */
const allowances: Record<string, number> = {
    // Safari's monospaced system font falls back to a braille face whose dots sit 0.11 em left of the Mac's, in
    // a page's text as well as a canvas.
    "webkit conformance/programs/btop/151-dark": 0.01,
    "webkit conformance/programs/btop/151-light": 0.01,
};
const [references, ...options] = process.argv.slice(2);
if (!references) throw new Error("Usage: bun test/browser/run.ts <Mac references> [--all] [browser ...]");
const types: Record<string, BrowserType> = { chromium, webkit, firefox };
const names = options.filter((option) => option !== "--all");
const browsers = names.length ? names : Object.keys(types);

const root = new URL("../../../", import.meta.url).pathname;
const fixtures = join(root, "Tests/Fixtures/reference");
const captures = readdirSync(fixtures, { recursive: true, encoding: "utf8" })
    .filter((path) => path.endsWith(".capture.json"))
    .sort()
    .map((path) => ({
        path: path.slice(0, -".capture.json".length),
        ...JSON.parse(readFileSync(join(fixtures, path), "utf8")),
    }))
    .filter((capture) => capture.events);
let images = "";

const server = Bun.serve({
    port: 0,
    development: false,
    routes: {
        "/": page,
        "/thrush.wasm": new Response(Bun.file(new URL("../../out/package/thrush.wasm", import.meta.url))),
        "/captures": Response.json(captures),
        "/font.css": new Response(Bun.file(join(references, "font.css"))),
        "/fonts/*": (request) =>
            new Response(Bun.file(join("/System/Library/Fonts", new URL(request.url).pathname.slice(7)))),
        "/references/*": async (request) => {
            const name = decodeURIComponent(new URL(request.url).pathname.slice("/references/".length));
            return new Response(Bun.inflateSync(await Bun.file(join(references, `${name}.ppm.z`)).bytes()));
        },
        "/images/*": {
            PUT: async (request) => {
                const name = decodeURIComponent(new URL(request.url).pathname.slice("/images/".length));
                await Bun.write(join(images, name), await request.arrayBuffer());
                return new Response();
            },
        },
    },
});

let failed = false;
for (const name of browsers) {
    const type = types[name];
    if (!type) throw new Error(`No browser named ${name}`);
    images = join(root, ".build/browser", name);
    rmSync(images, { recursive: true, force: true });
    const browser = await type.launch(
        // Headless Chromium draws WebGL in software unless it's let onto the GPU. macOS 27 guards the folder
        // where Firefox lists its profiles once Firefox is installed, so this one gets a home of its own.
        name === "chromium"
            ? { args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist"] }
            : name === "firefox"
              ? { env: { CFFIXED_USER_HOME: mkdtempSync(join(tmpdir(), "thrush-firefox-")) } }
              : {},
    );
    const tab = await browser.newPage();
    tab.on("pageerror", (error) => console.error(`${name}: ${error.message}`));
    await tab.goto(server.url.href);
    const frames: Frame[] = await tab.evaluate(
        (share) => window.compare(share),
        options.includes("--all") ? -1 : share,
    );
    const version = browser.version();
    await browser.close();
    const worst = frames.reduce((worst, frame) =>
        frame.differing / frame.pixels > worst.differing / worst.pixels ? frame : worst,
    );
    const over = frames.filter(
        (frame) => frame.differing >= frame.pixels * (allowances[`${name} ${frame.name}`] ?? share),
    );
    console.log(
        `${name} ${version}: ${frames.length} frames, ${over.length} differ on more than they may, ` +
            `the most is ${((worst.differing / worst.pixels) * 100).toFixed(3)}% in ${worst.name}`,
    );
    for (const frame of over) console.log(`  ${frame.name}: ${((frame.differing / frame.pixels) * 100).toFixed(3)}%`);
    if (over.length) console.log(`  Images are in ${relative(process.cwd(), images)}`);
    failed ||= over.length > 0;
}
server.stop();
process.exit(failed ? 1 : 0);
