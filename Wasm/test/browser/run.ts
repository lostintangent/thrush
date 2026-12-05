// Checks the browser view in Chromium and WebKit, which stands in for Safari. Each browser draws every program
// capture at each checkpoint in both default themes, and every frame must differ from the Mac view's on under 0.5% of
// its pixels. The Mac's frames come from `THRUSH_BROWSER_REFERENCES=<directory> swift test --filter
// writesTheBrowserViewsReferences`, and the page draws with out/package/thrush.wasm and the Mac's font. Then it
// draws a few captures with Menlo, the font apps bring most often, and the second browser's frames must differ from
// the first's on under 0.5% too. Last, view.ts checks the package's TerminalView as a page uses it, and session.ts its
// TerminalSession against a TerminalHost with a real shell. Images of the frames that differ, or of every frame with
// --all, go to .build/browser/<browser>.
// Usage: bun test/browser/run.ts <Mac references> [--all] [chromium | webkit ...]

import { readdirSync, readFileSync, rmSync } from "node:fs";
import { join, relative } from "node:path";
import { type BrowserType, chromium, webkit } from "playwright-core";
import page from "./index.html";
import type { Comparison, Frame } from "./page.ts";
import { checkSession, stopShells, upgrade, websocket } from "./session.ts";
import { checkView } from "./view.ts";

const share = 0.005;
const [references, ...options] = process.argv.slice(2);
if (!references) throw new Error("Usage: bun test/browser/run.ts <Mac references> [--all] [browser ...]");
const types: Record<string, BrowserType> = { chromium, webkit };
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
const menlo: Omit<Comparison, "against"> = {
    family: "Menlo",
    captures: ["conformance/programs/btop", "conformance/programs/claude", "conformance/programs/decorations"],
};
const build = join(root, ".build/browser");
/** Where the frames a browser or the Mac drew are kept, each as a compressed binary PPM. */
const drawings = (against: string) => (against === "mac" ? references : join(build, "menlo", against));
const named = (request: Request, prefix: string) =>
    decodeURIComponent(new URL(request.url).pathname.slice(prefix.length));
rmSync(join(build, "menlo"), { recursive: true, force: true });
let images = "";

const server = Bun.serve({
    port: 0,
    development: false,
    routes: {
        "/": page,
        "/captures": Response.json(captures),
        "/font.css": new Response(Bun.file(join(references, "font.css"))),
        "/fonts/*": (request) =>
            new Response(Bun.file(join("/System/Library/Fonts", new URL(request.url).pathname.slice(7)))),
        "/frames/*": {
            GET: async (request) => {
                const [against, ...name] = named(request, "/frames/").split("/");
                const file = Bun.file(join(drawings(against!), `${name.join("/")}.ppm.z`));
                return new Response(Bun.inflateSync(await file.bytes()));
            },
            PUT: async (request) => {
                const [against, ...name] = named(request, "/frames/").split("/");
                const file = join(drawings(against!), `${name.join("/")}.ppm.z`);
                await Bun.write(file, Bun.deflateSync(new Uint8Array(await request.arrayBuffer())));
                return new Response();
            },
        },
        // A strict policy, where only the page's own style and script carry its nonce, so every view and session
        // check runs under what a strict app allows. The hash lets the empty style WebKit's screenshots add to settle
        // animations.
        "/view": new Response(Bun.file(new URL("./view.html", import.meta.url)), {
            headers: {
                "Content-Security-Policy":
                    "default-src 'self'; script-src 'self' 'nonce-checks' 'report-sample' 'wasm-unsafe-eval'; " +
                    "style-src 'self' 'nonce-checks' 'sha256-YjaKGiklmzC6wjXA513HAMmzus8VE61XCOT+SmwNZWA=' 'report-sample'",
            },
        }),
        "/package/*": (request) =>
            new Response(Bun.file(new URL(`../../out/package/${named(request, "/package/")}`, import.meta.url))),
        "/images/*": {
            PUT: async (request) => {
                await Bun.write(join(images, named(request, "/images/")), await request.arrayBuffer());
                return new Response();
            },
        },
        "/terminal": upgrade,
    },
    websocket,
});

let failed = false;
const drawn: string[] = [];
for (const name of browsers) {
    const type = types[name];
    if (!type) throw new Error(`No browser named ${name}`);
    images = join(build, name);
    rmSync(images, { recursive: true, force: true });
    const browser = await type.launch(
        // Headless Chromium draws WebGL in software unless it's let onto the GPU. It emulates a page's scale without
        // the device pixels a ResizeObserver reports, so it runs at 2× instead.
        name === "chromium"
            ? { args: ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist", "--force-device-scale-factor=2"] }
            : {},
    );
    const tab = await browser.newPage();
    tab.on("pageerror", (error) => console.error(`${name}: ${error.message}`));
    tab.on("console", (message) => {
        if (message.type() === "warning") console.log(`${name}: ${message.text()}`);
    });
    await tab.goto(server.url.href);
    const compare = (comparison: Comparison): Promise<Frame[]> =>
        tab.evaluate(([share, comparison]) => window.compare(share, comparison), [
            options.includes("--all") ? -1 : share,
            comparison,
        ] as const);
    const version = `${name} ${browser.version()}`;
    report(version, "the Mac's", await compare({ against: ["mac"] }));
    const fonts = await compare({ ...menlo, against: drawn, keep: name });
    for (const against of drawn) {
        report(
            `${version} in Menlo`,
            `${against}'s`,
            fonts.filter((frame) => frame.against === against),
        );
    }
    drawn.push(name);
    const findings = [await checkView(browser, server.url), await checkSession(browser, server.url)];
    const failures = findings.flatMap((found) => found.failures);
    console.log(`${version}'s view and session: ${failures.length ? failures.length : "no"} checks failed`);
    for (const failure of failures) console.log(`  ${failure}`);
    // What the pages logged explains a failure the checks can't see, such as a GPU that lost a page's WebGL.
    const logged = new Set(findings.flatMap((found) => found.logged));
    if (failures.length && logged.size) console.log(`  The pages logged:\n    ${[...logged].join("\n    ")}`);
    failed ||= failures.length > 0;
    await browser.close();
}
await stopShells();
server.stop();
process.exit(failed ? 1 : 0);

/** Prints how many of a browser's frames differ from another's on more than they may, and fails if any do. */
function report(browser: string, other: string, frames: Frame[]) {
    const worst = frames.reduce((worst, frame) =>
        frame.differing / frame.pixels > worst.differing / worst.pixels ? frame : worst,
    );
    const over = frames.filter((frame) => frame.differing >= frame.pixels * share);
    console.log(
        `${browser}: ${frames.length} frames against ${other}, ${over.length} differ on more than they may, ` +
            `the most is ${((worst.differing / worst.pixels) * 100).toFixed(3)}% in ${worst.name}`,
    );
    for (const frame of over) console.log(`  ${frame.name}: ${((frame.differing / frame.pixels) * 100).toFixed(3)}%`);
    if (over.length) console.log(`  Images are in ${relative(process.cwd(), images)}`);
    failed ||= over.length > 0;
}
