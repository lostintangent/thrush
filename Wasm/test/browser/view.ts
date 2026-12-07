// Checks the package's TerminalView in a page as an app uses it, along the paths a person takes. On a desktop, the view
// fits its grid inside a flex container's padding from its first layout, keeps the grid the app resizes it to, and fits
// again as the element grows. It sends what a person types, presses, pastes and composes, and typing draws nothing
// before the program's echo unless it lets go of a selection or returns to the latest. A wheel scrolls its history
// until typing returns to the latest, a drag selects and ⌘C copies, the app reads the selection and the latest lines,
// ⌘-click and a middle click hand a link to the app, the app finds text in history, it's gone once the app disposes it,
// its text carries the page's own ink, and a translucent theme shows the page through its background. On a touch
// screen, a tap focuses it and raises the key row with the grid above it, a Ctrl chord comes from the row, a tap opens
// a link, and output that reaches the bottom stays above the row as the keyboard rises and the browser pans the page.
// The page serves a strict Content Security Policy, so every check runs under it. The core's tests prove what the
// terminal answers, such as each key's encoding under a program's modes. The bytes each check expects come from the
// xterm protocol.

import type { Browser, Page } from "playwright-core";
import type { TerminalTheme, TerminalView } from "../../src/index.ts";
import { Findings } from "./failures.ts";

declare global {
    interface Window {
        TerminalView: typeof TerminalView;
        TerminalTheme: typeof TerminalTheme;
        /**
         * The views the checks made, with the input each sent, the grids it fit and what it told the app of the
         * title, working directory, progress and find's matches, by name.
         */
        views: Record<string, { view: TerminalView; sent: string[]; fits: [number, number][]; told: unknown[][] }>;
        /** The text the last copy put on the clipboard. */
        copied: string;
        /** Whether the page asked for a frame since the checks last cleared it. */
        drew: boolean;
        /**
         * What each click on a link opens: how it was clicked and the link where the main view hands it to the app,
         * then the link the browser would open, or "" where the view cancelled it.
         */
        opens: string[];
    }
}

/** Asks for the grid's size, as the cursor's position once it's moved as far as it goes. */
const size = "\x1b[999;999H\x1b[6n\x1b[H";

/** Lines numbered `from` through `to`, without a newline after the last. */
const lines = (from: number, to: number) =>
    Array.from({ length: to - from + 1 }, (_, index) => `line ${from + index}`).join("\r\n");

/** Runs the checks in pages of `browser` that `server` serves, and returns those that failed. */
export async function checkView(browser: Browser, server: URL): Promise<Findings> {
    const found = new Findings();
    const tab = await browser.newPage({ deviceScaleFactor: 2, colorScheme: "light" });
    const load = async (tab: Page) => {
        found.listen(tab);
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalView);
    };
    const expect = (what: string, actual: unknown, expected: unknown) => found.expect(what, actual, expected);
    /** Makes the main view in #first, which tells the page each grid it fits and opens links itself. */
    const make = () =>
        tab.evaluate(() => {
            const decoder = new TextDecoder();
            const record = { sent: [] as string[], fits: [] as [number, number][], told: [] as unknown[][] };
            const view = new window.TerminalView({
                element: document.getElementById("first")!,
                onInput: (bytes) => record.sent.push(decoder.decode(bytes)),
                onFit: (columns, rows) => record.fits.push([columns, rows]),
                onLink: (url, event) => window.opens.push(`${event.metaKey ? "⌘" : "middle"} ${url}`),
                onTitle: (title) => record.told.push(["title", title]),
                onWorkingDirectory: (url) => record.told.push(["directory", url]),
                onProgress: (progress) => record.told.push(["progress", progress ?? "none"]),
                onBell: () => record.told.push(["bell"]),
                onNotification: ({ title, body }) => record.told.push(["notification", title, body]),
                onMatches: (count, current) => record.told.push(["matches", count, current]),
                blinksCursor: false,
            });
            window.views.main = { view, ...record };
        });
    const write = (text: string) =>
        tab.evaluate((text) => window.views.main!.view.write(new TextEncoder().encode(text)), text);
    /** The input the main view sent since the last time this asked. */
    const sent = () => tab.evaluate(() => window.views.main!.sent.splice(0).join(""));
    /** What the main view told the app since the last time this asked. */
    const told = () => tab.evaluate(() => window.views.main!.told.splice(0));
    /** The next grid the main view fits, after any it fit before. */
    const fit = async () => {
        await tab.waitForFunction(() => window.views.main!.fits.length > 0);
        return tab.evaluate(() => window.views.main!.fits.splice(0).at(-1)!);
    };
    const resize = ([columns, rows]: [number, number]) =>
        tab.evaluate(([columns, rows]) => window.views.main!.view.resize(columns, rows), [columns, rows] as const);
    /** Waits for the views to draw. */
    const settled = () =>
        tab.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
    /** Types `text` once the views have drawn, and returns what the main view sent and whether it asked to draw. */
    const typeWatching = async (text: string) => {
        await settled();
        await tab.evaluate(() => (window.drew = false));
        await tab.keyboard.type(text);
        return [await sent(), await tab.evaluate(() => window.drew)];
    };
    const paste = (text: string) =>
        tab.evaluate((text) => {
            const clipboardData = new DataTransfer();
            clipboardData.setData("text/plain", text);
            document.activeElement!.dispatchEvent(
                new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData }),
            );
        }, text);
    /**
     * Whether the main view's scroller reaches the latest, once any scroll there ends. Safari rounds the scroller's
     * end up to a CSS pixel and its offset down, so the latest can be a pixel short of the end.
     */
    const atLatest = () =>
        tab
            .waitForFunction(
                () => {
                    const scroller = document.querySelector("#first > div > div")!;
                    const end = scroller.scrollHeight - scroller.clientHeight;
                    return end > 0 && end - scroller.scrollTop <= 1;
                },
                undefined,
                { timeout: 2000 },
            )
            .then(
                () => true,
                () => false,
            );

    try {
        await load(tab);
        // The view asks for each frame it draws, so the checks see when typing would draw.
        await tab.evaluate(() => {
            const request = window.requestAnimationFrame;
            window.requestAnimationFrame = (callback) => ((window.drew = true), request(callback));
        });

        // The grid lies inside a flex container's padding from the view's first layout, so the view fits one grid.
        await tab.evaluate(() => {
            Object.assign(document.getElementById("first")!.style, { display: "flex", padding: "8px 12px 10px 8px" });
        });
        await make();
        await tab.waitForFunction(() => window.views.main!.fits.length > 0);
        await settled();
        const corner = await tab.evaluate(() => {
            const element = document.getElementById("first")!.getBoundingClientRect(),
                cell = document.querySelector("#first textarea")!.getBoundingClientRect();
            return [cell.left - element.left, cell.top - element.top, window.views.main!.fits.length].map(Math.round);
        });
        expect("the grid's corner in a padded flex container, and the grids the view fits", corner, [8, 8, 1]);
        // The terminal keeps its grid until the app resizes it, where the program's output takes the new one.
        const first = await fit();
        await write(size);
        expect("the grid before the app resizes it", await sent(), "\x1b[24;80R");
        await resize(first);
        await write(size);
        expect("the grid the view fits", await sent(), `\x1b[${first[1]};${first[0]}R`);
        // The element's padding lies outside its size, so this doubles the grid's room.
        await tab.evaluate(() => {
            Object.assign(document.getElementById("first")!.style, { width: "1280px", height: "800px" });
        });
        const doubled = await fit();
        const twice = first.map((count, index) => doubled[index]! - count * 2);
        expect(
            `the grid in twice the room of ${first.join(" × ")}, which is ${doubled.join(" × ")}, has twice the cells`,
            twice.every((extra) => extra <= 1 && extra >= 0),
            true,
        );
        await resize(doubled);

        // A person types, presses keys and pastes into the view they clicked.
        await tab.click("#first");
        await tab.keyboard.type("ls -a");
        await tab.keyboard.insertText("é🐦");
        expect("typing", await sent(), "ls -aé🐦");
        // The echo draws in the next frame, so typing at the latest draws nothing before it.
        expect("typing at the latest", await typeWatching("x"), ["x", false]);
        const keys = [
            ["Enter", "\r"],
            ["Backspace", "\x7f"],
            ["ArrowUp", "\x1b[A"],
            ["Control+c", "\x03"],
        ];
        for (const [key, bytes] of keys) {
            await tab.keyboard.press(key!);
            expect(`pressing ${key}`, await sent(), bytes);
        }
        await paste("one\ntwo");
        expect("pasting", await sent(), "one\rtwo");

        // The app hears the title, working directory and progress a program sets, once each write changes them, as
        // fish and cargo set them.
        for (const output of [
            "\x1b]0;~/a b\x07\x1b]7;file://mac/tmp/a%20b\x07\x1b]9;4;1;",
            "40\x07\x1b]0;~/a b\x07",
            "\x1b]9;4;2\x07",
            "\x1b]0;\x07\x1b]9;4;0\x07",
        ])
            await write(output);
        expect("the title, working directory and progress", await told(), [
            ["title", "~/a b"],
            ["directory", "file://mac/tmp/a%20b"],
            ["progress", { state: "normal", percent: 40 }],
            ["progress", { state: "error", percent: 40 }],
            ["title", ""],
            ["progress", "none"],
        ]);
        // The app hears a write's bell once however often it rang, and each notification in order.
        await write("\x07build\x07\x1b]9;Tests passed\x07\x1b]777;notify;Codex;Done; 3 files changed\x1b\\");
        await write("quiet output\r\n");
        expect("bells and notifications", await told(), [
            ["bell"],
            ["notification", "", "Tests passed"],
            ["notification", "Codex", "Done; 3 files changed"],
        ]);
        // An app hears each write once the task ends, as a session's app does. So the write's reply goes first, and
        // a bell that writes again is heard after the rest of the write that rang. A callback that throws reports its
        // error, and the app still hears the rest.
        expect(
            "writing from a callback",
            await tab.evaluate(async () => {
                const encoder = new TextEncoder(),
                    heard: string[] = [],
                    element = document.body.appendChild(document.createElement("div"));
                const report = (event: ErrorEvent) => {
                    heard.push(`threw ${(event.error as Error).message}`);
                    event.preventDefault();
                };
                addEventListener("error", report);
                const view = new window.TerminalView({
                    element,
                    onInput: (bytes) => heard.push(new TextDecoder().decode(bytes)),
                    onBell: () => {
                        heard.push("bell");
                        view.write(encoder.encode("\x1b]9;Second\x07plain"));
                        throw new Error("from the bell");
                    },
                    onNotification: ({ body }) => heard.push(body),
                });
                view.write(encoder.encode("\x07\x1b]9;First\x07\x1b[5n"));
                await new Promise((done) => setTimeout(done));
                removeEventListener("error", report);
                view.dispose();
                element.remove();
                return heard;
            }),
            ["\x1b[0n", "bell", "threw from the bell", "First", "Second"],
        );
        // A reset tells what it cleared once the task ends, so a replay in the same task tells only what changed.
        await tab.evaluate(() => {
            const { view } = window.views.main!;
            view.reset();
            view.write(new TextEncoder().encode("\x1b]7;file://mac/tmp/a%20b\x07"));
        });
        await tab.evaluate(() => window.views.main!.view.reset());
        expect("a replay and a reset", await told(), [["directory", ""]]);

        // A screen with a word and a link over two screens of history.
        await write(
            `${lines(1, doubled[1] * 2)}\x1b[H\x1b[2Khello world\r\n\x1b[2Ksee https://example.com/a here\r\n\x1b[2K`,
        );
        /** Where the main view's textarea sits, on the cursor's cell, in the page's CSS pixels. */
        const textarea = async () => {
            await settled();
            return tab.evaluate(() => {
                const { left, top } = document.querySelector("#first textarea")!.getBoundingClientRect();
                return [left, top] as const;
            });
        };
        const [left, bottom] = await textarea();
        await write("\x1b[1;11H");
        const [right, top] = await textarea();
        await write("\x1b[3;1H");
        /** The point `rows` and `columns` of cells from the top-left of the grid, in the page's CSS pixels. */
        const at = (rows: number, columns: number) =>
            [left + ((right - left) / 10) * columns, top + ((bottom - top) / 2) * rows] as const;
        /** How many rows the main view sits above the latest. */
        const above = () =>
            tab.evaluate(
                (height) => {
                    const scroller = document.querySelector("#first > div > div")!;
                    return Math.round((scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop) / height);
                },
                (bottom - top) / 2,
            );

        // A drag selects a word, and ⌘C copies it.
        await tab.evaluate(() => {
            window.copied = "";
            document.addEventListener("copy", (event) => (window.copied = event.clipboardData!.getData("text/plain")));
        });
        await tab.mouse.move(...at(0.5, 0.2));
        await tab.mouse.down();
        await tab.mouse.move(...at(0.5, 4.8), { steps: 4 });
        await tab.mouse.up();
        await tab.keyboard.press("Meta+c");
        expect("dragging across a word, then ⌘C", await tab.evaluate(() => window.copied), "hello");
        // The app reads the same selection, and the terminal's lines, without the view drawing them.
        const [selection, latest, every] = await tab.evaluate(() => {
            const { view } = window.views.main!;
            view.write(new TextEncoder().encode("\x1b[3;1Hnew\x1b[3;1H"));
            return [view.selection, view.text(2), view.text(Infinity)];
        });
        expect("the selection the app reads", selection, "hello");
        const rows = doubled[1];
        expect("the last two lines", latest, `line ${rows * 2 - 1}\nline ${rows * 2}`);
        const screen = ["hello world", "see https://example.com/a here", "new", lines(rows + 4, rows * 2)];
        expect("every line", every, [lines(1, rows), ...screen].join("\n").replaceAll("\r", ""));
        // The copy's glow draws until it has played, and then typing draws again to let go of the selection.
        await tab.evaluate(async () => {
            do {
                window.drew = false;
                await new Promise((done) => setTimeout(done, 100));
            } while (window.drew);
        });
        expect("typing after a selection", await typeWatching("x"), ["x", true]);

        // ⌘-click and a middle click hand the link under the pointer to the app in the browser's place, with how each
        // was clicked, and the program hears nothing of them.
        await tab.evaluate(() => {
            window.opens = [];
            for (const type of ["click", "auxclick"]) {
                document.addEventListener(type, (event) => {
                    if (!(event.target instanceof HTMLAnchorElement)) return;
                    window.opens.push(event.defaultPrevented ? "" : event.target.href);
                    event.preventDefault();
                });
            }
        });
        await tab.mouse.move(...at(1.5, 10.5));
        await tab.keyboard.down("Meta");
        await tab.mouse.click(...at(1.5, 10.5));
        await tab.keyboard.up("Meta");
        await tab.mouse.click(...at(1.5, 10.5), { button: "middle" });
        expect(
            "⌘-clicking and middle-clicking a link",
            [await tab.evaluate(() => window.opens.splice(0)), await sent()],
            [["⌘ https://example.com/a", "", "middle https://example.com/a", ""], ""],
        );

        // A wheel scrolls history without the program, and typing returns to the latest.
        const ended = tab.evaluate(
            () =>
                new Promise((done) =>
                    document.querySelector("#first > div > div")!.addEventListener("scrollend", done, { once: true }),
                ),
        );
        await tab.mouse.wheel(0, -200);
        await ended;
        await settled();
        expect("a wheel on the screen", [await sent(), (await above()) > 0], ["", true]);
        expect("typing after the wheel", [...(await typeWatching("x")), await atLatest()], ["x", true, true]);

        // The app finds text in history, without matching case. The view goes to the newest match and tells the app
        // the count and the current match's number, and ending find selects the current match.
        const twos = [lines(1, rows), ...screen].join("\n").split("line 2").length - 1;
        await tab.evaluate(() => window.views.main!.view.findNext("LINE 2"));
        await settled();
        expect("finding in history", [await told(), (await above()) > 0], [[["matches", twos, 1]], true]);
        await tab.evaluate(() => window.views.main!.view.endFind());
        await settled();
        expect(
            "ending find",
            [await told(), await tab.evaluate(() => window.views.main!.view.selection)],
            [[["matches", 0, 0]], "line 2"],
        );
        await tab.keyboard.type("x");
        expect("typing after find", [await sent(), await atLatest()], ["x", true]);

        // A composition shows at the cursor as it's composed, and goes to the program once it's done.
        await tab.evaluate(() => {
            const textarea = document.querySelector("#first textarea") as HTMLTextAreaElement;
            textarea.dispatchEvent(new CompositionEvent("compositionstart"));
            textarea.value = "にほん";
            textarea.dispatchEvent(new InputEvent("input", { data: "にほん", isComposing: true }));
            textarea.value = "日本";
            textarea.dispatchEvent(new CompositionEvent("compositionend", { data: "日本" }));
        });
        expect("composing", await sent(), "日本");

        // A hidden view gives up its frame and what it draws with, and takes output without drawing it. It comes back
        // where it was in history, and it draws that output in the frame it shows again, before the browser paints. A
        // screen of spaces in reverse video stands out from the view's background.
        const hiding = await tab.evaluate(async (screen) => {
            const element = document.getElementById("first")!;
            const frames = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            const before = element.querySelector("canvas");
            element.style.display = "none";
            await frames();
            const draw = WebGL2RenderingContext.prototype.drawArraysInstanced;
            let draws = 0;
            WebGL2RenderingContext.prototype.drawArraysInstanced = function (...args) {
                draws++;
                draw.apply(this, args);
            };
            window.views.main!.view.write(new TextEncoder().encode(`\x1b[H\x1b[7m${" ".repeat(screen)}\x1b[m`));
            await frames();
            const hidden = [before!.width === 0, draws];
            const contrast = await new Promise<number>((done) => {
                element.style.display = "";
                // Observers hear of a resize in the order they were made, so this one hears after the view's.
                const observer = new ResizeObserver(() => {
                    observer.disconnect();
                    const canvas = element.querySelector("canvas")!;
                    const probe = document.createElement("canvas").getContext("2d", { willReadFrequently: true })!;
                    probe.fillStyle = getComputedStyle(element.firstElementChild!).backgroundColor;
                    probe.fillRect(0, 0, 1, 1);
                    probe.drawImage(canvas, canvas.width / 2, canvas.height / 2, 1, 1, 0, 1, 1, 1);
                    const [r, g, b, , ...middle] = probe.getImageData(0, 0, 1, 2).data;
                    done(Math.abs(middle[0]! - r!) + Math.abs(middle[1]! - g!) + Math.abs(middle[2]! - b!));
                });
                observer.observe(element);
            });
            WebGL2RenderingContext.prototype.drawArraysInstanced = draw;
            return [...hidden, contrast > 200];
        }, doubled[0] * doubled[1]);
        expect("hiding a view, writing to it, then showing it", hiding, [true, 0, true]);
        // Hiding stops find's pop and a copy's glow, so neither plays out late once the view shows again.
        const replays = await tab.evaluate(async () => {
            const element = document.getElementById("first")!;
            const { view } = window.views.main!;
            const frames = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            view.findNext("line");
            view.endFind();
            element
                .querySelector("textarea")!
                .dispatchEvent(
                    new ClipboardEvent("copy", { bubbles: true, cancelable: true, clipboardData: new DataTransfer() }),
                );
            await frames();
            element.style.display = "none";
            await frames();
            element.style.display = "";
            await frames();
            await frames();
            window.drew = false;
            await new Promise((done) => setTimeout(done, 100));
            return window.drew;
        });
        expect("showing a view that hid while its pop and glow played", replays, false);

        await tab.evaluate(() => window.views.main!.view.dispose());
        const disposed = await tab.evaluate(() => {
            try {
                window.views.main!.view.write(new Uint8Array(1));
            } catch (error) {
                return [document.getElementById("first")!.childElementCount, String(error)];
            }
        });
        expect("a disposed view", disposed, [0, "Error: This terminal view was disposed."]);

        // Text carries the ink of the page's own text in the view's font and colors, within 1% in both themes, in
        // regular, bold and an ANSI color. The ink is how far each pixel goes from the background to the text's color,
        // summed.
        /** The ink of what the page shows in `region`, drawn in `colors`, the text's then the background. */
        const ink = async (region: string, colors: readonly [string, string]) => {
            const png = (await tab.locator(region).screenshot()).toString("base64");
            return tab.evaluate(
                async ([png, foreground, background]) => {
                    const bitmap = await createImageBitmap(
                        new Blob([Uint8Array.from(atob(png), (character) => character.charCodeAt(0))]),
                    );
                    const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext("2d")!;
                    context.drawImage(bitmap, 0, 0);
                    const { data } = context.getImageData(0, 0, bitmap.width, bitmap.height);
                    const [to, from] = [foreground, background].map((color) =>
                        [1, 3, 5].map((at) => parseInt(color.slice(at, at + 2), 16)),
                    );
                    let ink = 0;
                    for (let at = 0; at < data.length; at += 4) {
                        for (let channel = 0; channel < 3; channel++) {
                            const share = (data[at + channel]! - from![channel]!) / (to![channel]! - from![channel]!);
                            ink += Math.min(1, Math.max(0, share)) / 3;
                        }
                    }
                    return ink;
                },
                [png, ...colors] as const,
            );
        };
        for (const scheme of ["dark", "light"] as const) {
            for (const style of ["regular", "bold", "red"] as const) {
                const colors = await tab.evaluate(
                    async ([scheme, style]) => {
                        const theme = window.TerminalTheme[scheme];
                        const [color, pen] = (
                            {
                                regular: [theme.foreground, ""],
                                bold: [theme.foreground, "\x1b[1m"],
                                red: [theme.ansi[1]!, "\x1b[31m"],
                            } as const
                        )[style];
                        const text = [
                            "The quick brown fox jumps over the lazy dog 0123456789",
                            "~/src main $ git log -3 | cat -A",
                        ];
                        const [element, own] = [document.createElement("div"), document.createElement("pre")];
                        own.textContent = text.join("\n");
                        for (const [index, region] of [element, own].entries()) {
                            Object.assign(region.style, { width: "480px", height: "64px", boxSizing: "border-box" });
                            region.style.background = theme.background;
                            region.id = `ink${index}`;
                            document.body.append(region);
                        }
                        await new Promise<void>((done) => {
                            const view = new window.TerminalView({
                                element,
                                theme,
                                onInput: () => {},
                                onFit: (columns, rows) => {
                                    view.resize(columns, rows);
                                    view.write(new TextEncoder().encode(`\x1b[?25l${pen}${text.join("\r\n")}`));
                                    done();
                                },
                            });
                            Object.assign(own.style, {
                                margin: "0",
                                padding: "10px 12px",
                                font: `${style === "bold" ? "bold " : ""}${view.fontSize}px ${view.fontFamily}`,
                                color,
                            });
                            window.views.ink = { view, sent: [], fits: [], told: [] };
                        });
                        await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
                        return [color, theme.background] as const;
                    },
                    [scheme, style] as const,
                );
                const change = ((await ink("#ink0", colors)) / (await ink("#ink1", colors)) - 1) * 100;
                expect(
                    `the ink of ${style} text in the ${scheme} theme, against the page's own`,
                    Math.abs(change) < 1 ? "within 1%" : `${change.toFixed(1)}%`,
                    "within 1%",
                );
                await tab.evaluate(() => {
                    window.views.ink!.view.dispose();
                    for (const region of document.querySelectorAll("[id^=ink]")) region.remove();
                });
            }
        }

        // Below 1, a theme's background opacity leaves the canvas clear but for the grid's cells, which stay opaque,
        // and the element draws the background at that opacity. Over the theme's background, the page shows what the
        // opaque theme does, within a level. A background the program sets draws opaque, and so does any while the
        // system asks for reduced transparency or more contrast. The checks set both as a person would in the
        // system's settings, so a machine with either on passes too. Chromium emulates both, and WebKit, which
        // doesn't read reduced transparency, emulates contrast.
        const media = browser.browserType().name() === "chromium" ? await tab.context().newCDPSession(tab) : undefined;
        const settings = async (opaque: boolean) => {
            const contrast = opaque ? "more" : "no-preference";
            if (!media) return tab.emulateMedia({ contrast });
            await media.send("Emulation.setEmulatedMedia", {
                features: [
                    { name: "prefers-color-scheme", value: "light" },
                    { name: "prefers-contrast", value: contrast },
                    { name: "prefers-reduced-transparency", value: opaque ? "reduce" : "no-preference" },
                ],
            });
        };
        await settings(false);
        const glass = await tab.evaluate(async () => {
            const theme = window.TerminalTheme.dark;
            const frames = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            for (const [index, backgroundOpacity] of [1, 0.7].entries()) {
                const element = document.createElement("div");
                Object.assign(element.style, { width: "240px", height: "64px", background: theme.background });
                element.id = `glass${index}`;
                document.body.append(element);
                await new Promise<void>((done) => {
                    const view = new window.TerminalView({
                        element,
                        theme: { ...theme, backgroundOpacity },
                        onInput: () => {},
                        onFit: (columns, rows) => {
                            view.resize(columns, rows);
                            view.write(new TextEncoder().encode("\x1b[?25lHi \x1b[41m x \x1b[m \x1b[1mB\x1b[m"));
                            done();
                        },
                    });
                    window.views[`glass${index}`] = { view, sent: [], fits: [], told: [] };
                });
            }
            await frames();
            return getComputedStyle(document.getElementById("glass1")!.firstElementChild!).backgroundColor;
        });
        /** The translucent view's first alpha and its highest. */
        const alphas = () =>
            tab.evaluate(() => {
                const canvas = document.querySelector<HTMLCanvasElement>("#glass1 canvas")!;
                const probe = new OffscreenCanvas(canvas.width, canvas.height).getContext("2d")!;
                probe.drawImage(canvas, 0, 0);
                const { data } = probe.getImageData(0, 0, canvas.width, canvas.height);
                return [data[3], Math.max(...data.filter((_, at) => at % 4 === 3))];
            });
        expect("a translucent background's canvas, cleared and with opaque cells", await alphas(), [0, 255]);
        expect(
            "a translucent background's element",
            /^rgba\(\d+, \d+, \d+, 0\.70?\d*\)$/.test(glass) ? "at 0.7" : glass,
            "at 0.7",
        );
        const [opaqueShot, glassShot] = [
            await tab.locator("#glass0").screenshot(),
            await tab.locator("#glass1").screenshot(),
        ].map((png) => png.toString("base64"));
        const differs = await tab.evaluate(
            async (pngs) => {
                const pixels = await Promise.all(
                    pngs.map(async (png) => {
                        const bitmap = await createImageBitmap(
                            new Blob([Uint8Array.from(atob(png), (character) => character.charCodeAt(0))]),
                        );
                        const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext("2d")!;
                        context.drawImage(bitmap, 0, 0);
                        return context.getImageData(0, 0, bitmap.width, bitmap.height).data;
                    }),
                );
                return pixels[0]!.length !== pixels[1]!.length
                    ? -1
                    : pixels[0]!.filter((value, at) => Math.abs(value - pixels[1]![at]!) > 1).length;
            },
            [opaqueShot!, glassShot!],
        );
        expect("a translucent background over the theme's, against the opaque theme", differs, 0);
        /** The translucent view's background after the system's settings change, and the opaque theme's. */
        const backgrounds = async (opaque: boolean) => {
            await settings(opaque);
            return tab.evaluate(async () => {
                await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
                return ["glass1", "glass0"].map(
                    (name) => getComputedStyle(document.getElementById(name)!.firstElementChild!).backgroundColor,
                );
            });
        };
        const [opaqueGlass, opaqueTheme] = await backgrounds(true);
        expect("a translucent background's element with the system's settings on", opaqueGlass, opaqueTheme);
        expect("a translucent background's canvas with the system's settings on", await alphas(), [255, 255]);
        await backgrounds(false);
        expect("a translucent background's canvas with the system's settings off again", await alphas(), [0, 255]);
        await tab.evaluate(async () => {
            const background = window.TerminalTheme.dark.background;
            window.views.glass1!.view.write(new TextEncoder().encode(`\x1b]11;${background}\x07`));
            await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
        });
        expect("a translucent background the program sets", await alphas(), [255, 255]);
        await tab.evaluate(() => {
            for (const name of ["glass0", "glass1"]) window.views[name]!.view.dispose();
            for (const region of document.querySelectorAll("[id^=glass]")) region.remove();
        });

        // On a touch screen, a tap focuses the view and floats the key row at the bottom of the page, and the grid
        // fits above it. With no keyboard rising, as here, the row shows a moment after focus.
        const touch = await browser.newPage({
            deviceScaleFactor: 2,
            hasTouch: true,
            viewport: { width: 640, height: 420 },
        });
        await load(touch);
        await touch.evaluate(() => {
            const decoder = new TextDecoder();
            const record = { sent: [] as string[], fits: [] as [number, number][], told: [] };
            const view = new window.TerminalView({
                element: document.getElementById("first")!,
                onInput: (bytes) => record.sent.push(decoder.decode(bytes)),
                onFit: (columns, rows) => {
                    record.fits.push([columns, rows]);
                    view.resize(columns, rows);
                },
            });
            window.views.main = { view, ...record };
        });
        const touchFit = async () => {
            await touch.waitForFunction(() => window.views.main!.fits.length > 0);
            return touch.evaluate(() => window.views.main!.fits.splice(0).at(-1)!);
        };
        /** What the view sent since the last time this asked, and whether the row's modifier is armed. */
        const typed = async () => [
            await touch.evaluate(() => window.views.main!.sent.splice(0).join("")),
            (await touch.locator("[aria-pressed=true]").count()) > 0,
        ];
        const grid = await touchFit();
        await touch.touchscreen.tap(100, 100);
        await touch.getByRole("button", { name: "Esc" }).waitFor();
        const raised = await touchFit();
        expect("the grid above the key row", [raised[0], raised[1] < grid[1]], [grid[0], true]);

        // The row's Control arms for the next key, which types a chord, and lets go once it's used.
        await touch.getByRole("button", { name: "Control", exact: true }).tap();
        await touch.keyboard.insertText("c");
        expect("a Control chord from the key row", await typed(), ["\x03", false]);

        // A tap on a web link opens it, once, without the program, and leaves the view focused.
        const onLink = await touch.evaluate(async () => {
            window.opens = [];
            document.addEventListener("click", (event) => {
                if (!(event.target instanceof HTMLAnchorElement)) return;
                window.opens.push(event.defaultPrevented ? "" : event.target.href);
                event.preventDefault();
            });
            window.views.main!.view.write(new TextEncoder().encode("https://example.com/a\x1b[1;3H"));
            await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            const view = document.getElementById("first")!.getBoundingClientRect(),
                { left, top, height } = document.querySelector("#first textarea")!.getBoundingClientRect();
            return { x: left - view.left + 2, y: top - view.top + height / 2 };
        });
        await touch.locator("#first").tap({ position: onLink });
        expect(
            "tapping a link",
            await touch.evaluate(() => [
                window.views.main!.sent.splice(0).join(""),
                window.opens.splice(0),
                document.activeElement === document.querySelector("#first textarea"),
            ]),
            ["", ["https://example.com/a"], true],
        );

        // As the keyboard rises, the grid fits above the row on it, and output and typing that reach the bottom row
        // stay above the row, also once the browser pans the page to keep the cursor in view. A visual viewport
        // shorter than the page stands in for the keyboard, and one moved down the page for the pan.
        /**
         * Whether the grid's first row and the cursor's cell, where the view keeps its textarea, show between the top
         * of what a person sees and the key row.
         */
        const shows = async () => {
            const [grid, top, bottom, seen] = await touch.evaluate(async () => {
                await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
                const cell = document.querySelector("#first textarea")!.getBoundingClientRect();
                const grid = document.querySelector("#first canvas")!.getBoundingClientRect().top;
                return [grid, cell.top, cell.bottom, visualViewport!.offsetTop];
            });
            const row = (await touch.getByRole("button", { name: "Esc" }).boundingBox())!;
            return [grid >= seen, top >= seen && bottom <= row.y];
        };
        await touch.evaluate(() => {
            Object.defineProperty(visualViewport, "height", { value: 300 });
            visualViewport!.dispatchEvent(new Event("resize"));
        });
        const risen = await touchFit();
        await touch.evaluate(
            (text) => window.views.main!.view.write(new TextEncoder().encode(text)),
            `\r\n${lines(1, risen[1] * 2)}\r\n$ `,
        );
        await touch.keyboard.insertText("ls");
        const shown = [risen[1] < raised[1], (await typed())[0], await shows()];
        await touch.evaluate(() => {
            Object.defineProperty(visualViewport, "offsetTop", { value: 60 });
            visualViewport!.dispatchEvent(new Event("scroll"));
        });
        shown.push(await shows());
        expect("output reaching the bottom as the keyboard rises, then as the browser pans", shown, [
            true,
            "ls",
            [true, true],
            [true, true],
        ]);
        await touch.close();
    } catch (error) {
        found.stop(error);
    } finally {
        await tab.close();
    }
    return found.finish();
}
