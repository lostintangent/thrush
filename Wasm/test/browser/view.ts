// Checks the package's TerminalView in a page as an app uses it, along the paths a person takes, showing a client whose
// PTY the checks open. The page serves a strict Content Security Policy, so every check runs under it. The core's tests
// prove what the terminal answers, such as each key's encoding under a program's modes. The bytes each check expects
// come from the xterm protocol.

import type { Browser, Page } from "playwright-core";
import { Findings } from "./failures.ts";

declare global {
    interface Window {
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

/** The program's answer to `size` at a grid. */
const answer = ([columns, rows]: readonly number[]) => `\x1b[${rows};${columns}R`;

/** Lines numbered `from` through `to`, without a newline after the last. */
const lines = (from: number, to: number) =>
    Array.from({ length: to - from + 1 }, (_, index) => `line ${from + index}`).join("\r\n");

/** The main view, in a page's #first, as the person at it and the program in its client use it. */
class Main {
    constructor(readonly page: Page) {}

    /** Writes the program's output, and waits for the view to draw it. */
    async write(text: string) {
        await this.page.evaluate((text) => (window.views.main!.write(text), window.settle()), text);
    }

    /** The input the view sent since the last time this asked. */
    sent = () => this.page.evaluate(() => window.views.main!.sent.splice(0).join(""));

    /** What the app heard since the last time this asked. */
    told = () => this.page.evaluate(() => window.views.main!.told.splice(0));

    /** The text selected in the view. */
    selection = () => this.page.evaluate(() => window.views.main!.view.selection);

    /** What clicks on links opened since the last time this asked. */
    opened = () => this.page.evaluate(() => window.opens.splice(0));

    /** The next grid the view fits, after any it fit before. */
    async fit() {
        await this.page.waitForFunction(() => window.views.main!.fits.length > 0);
        return this.page.evaluate(() => window.views.main!.fits.splice(0).at(-1)!);
    }

    /** Types `text` once the view has drawn, and returns what it sent and whether it asked to draw. */
    async typeWatching(text: string) {
        await this.page.evaluate(async () => {
            await window.settle();
            window.drew = false;
        });
        await this.page.keyboard.type(text);
        return [await this.sent(), await this.page.evaluate(() => window.drew)] as const;
    }

    /**
     * Whether the view's scroller reaches the latest, once any scroll there ends. Safari rounds the scroller's end up
     * to a CSS pixel and its offset down, so the latest can be a pixel short of the end.
     */
    atLatest = () =>
        this.page.evaluate(async () => {
            const scroller = document.querySelector("#first > div > div")!;
            const end = () => scroller.scrollHeight - scroller.clientHeight;
            const there = () => end() > 0 && end() - scroller.scrollTop <= 1;
            await window.until(there, 2000);
            return there();
        });

    /** Where the view's textarea sits, on the cursor's cell, in the page's CSS pixels. */
    cursor = () =>
        this.page.evaluate(() => {
            const { left, top, height } = document.querySelector("#first textarea")!.getBoundingClientRect();
            return { left, top, height };
        });

    /** Records each click on a link, and keeps the browser from opening it. */
    async watchLinks() {
        await this.page.evaluate(() => {
            window.opens = [];
            for (const type of ["click", "auxclick"]) {
                document.addEventListener(type, (event) => {
                    if (!(event.target instanceof HTMLAnchorElement)) return;
                    window.opens.push(event.defaultPrevented ? "" : event.target.href);
                    event.preventDefault();
                });
            }
        });
    }
}

/** Runs the checks in pages of `browser` that `server` serves, and returns those that failed. */
export const checkView = (browser: Browser, server: URL): Promise<Findings> =>
    Findings.of(async (found) => {
        const page = await found.open(browser, server, { deviceScaleFactor: 2, colorScheme: "light" });
        // A view asks for each frame it draws, so the checks see when typing would draw.
        await page.evaluate(() => {
            const request = window.requestAnimationFrame;
            window.requestAnimationFrame = (callback) => ((window.drew = true), request(callback));
        });
        const main = new Main(page);
        const grid = await fits(found, main);
        await types(found, main);
        await tells(found, main);
        await reads(found, main, grid);
        await hides(found, main, grid);
        await closes(found, main);
        await inks(found, page);
        await showsThrough(found, page);

        const touch = await found.open(browser, server, {
            deviceScaleFactor: 2,
            hasTouch: true,
            viewport: { width: 640, height: 420 },
        });
        await touches(found, new Main(touch));
    });

/**
 * The view fits its grid inside a flex container's padding from its first layout, where the program opens, keeps its
 * grid until the program reports the new one, and fits again as the element grows. Returns the grid it ends with.
 */
async function fits(found: Findings, main: Main): Promise<[number, number]> {
    const { page } = main;
    const corner = await page.evaluate(async () => {
        const element = document.getElementById("first")!;
        Object.assign(element.style, { display: "flex", padding: "8px 12px 10px 8px" });
        const onLink = (url: string, event: MouseEvent) =>
            window.opens.push(`${event.metaKey ? "⌘" : "middle"} ${url}`);
        const { fits } = window.show({ name: "main", element, onLink });
        await window.until(() => fits.length > 0);
        await window.settle();
        const [box, cell] = [element, element.querySelector("textarea")!].map((of) => of.getBoundingClientRect());
        return [cell!.left - box!.left, cell!.top - box!.top, fits.length].map(Math.round);
    });
    found.expect("the grid's corner in a padded flex container, and the grids the view fits", corner, [8, 8, 1]);
    const first = await main.fit();
    await main.write(size);
    found.expect("the grid the program opens at", await main.sent(), answer(first));
    // The element's padding lies outside its size, so this doubles the grid's room.
    await page.evaluate(() => {
        Object.assign(document.getElementById("first")!.style, { width: "1280px", height: "800px" });
    });
    const doubled = await main.fit();
    const extra = first.map((count, index) => doubled[index]! - count * 2);
    found.expect(
        `the grid in twice the room of ${first.join(" × ")}, which is ${doubled.join(" × ")}, has twice the cells`,
        extra.every((extra) => extra <= 1 && extra >= 0),
        true,
    );
    // The terminal keeps its grid until the program reports the new one, for output it wrote before it took it.
    await main.write(size);
    found.expect("the grid before the program takes the one the view fits", await main.sent(), answer(first));
    const reported = await page.evaluate((grid) => {
        const program = window.views.main!.program!;
        program.resize(...grid);
        return [program.columns, program.rows];
    }, doubled);
    found.expect("the grid the program reports, as its terminal has it", reported, doubled);
    await main.write(size);
    found.expect("the grid the program reports", await main.sent(), answer(doubled));
    return doubled;
}

/** The view sends what a person types, presses, pastes and composes in the view they clicked. */
async function types(found: Findings, main: Main) {
    const { page } = main;
    await page.click("#first");
    await page.keyboard.type("ls -a");
    await page.keyboard.insertText("é🐦");
    found.expect("typing", await main.sent(), "ls -aé🐦");
    // The echo draws in the next frame, so typing at the latest draws nothing before it.
    found.expect("typing at the latest", await main.typeWatching("x"), ["x", false]);
    for (const [key, bytes] of [
        ["Enter", "\r"],
        ["Backspace", "\x7f"],
        ["ArrowUp", "\x1b[A"],
        ["Meta+ArrowLeft", "\x01"],
        ["Meta+ArrowRight", "\x05"],
        ["Control+c", "\x03"],
    ] as const) {
        await page.keyboard.press(key);
        found.expect(`pressing ${key}`, await main.sent(), bytes);
    }
    // A full-screen program hears ⇧⌘→ as Shift-End, which selects to the line's end.
    await main.write("\x1b[?1049h");
    await page.keyboard.press("Meta+Shift+ArrowRight");
    found.expect("pressing Meta+Shift+ArrowRight in a full-screen program", await main.sent(), "\x1b[1;2F");
    await main.write("\x1b[?1049l");
    // A key the page takes for itself before the view hears it stays out of the program.
    await page.evaluate(() =>
        window.addEventListener("keydown", (event) => event.preventDefault(), { capture: true, once: true }),
    );
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Enter");
    found.expect("a key the page took", await main.sent(), "\r");
    await page.evaluate(() => {
        const clipboardData = new DataTransfer();
        clipboardData.setData("text/plain", "one\ntwo");
        document.activeElement!.dispatchEvent(
            new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData }),
        );
    });
    found.expect("pasting", await main.sent(), "one\rtwo");
    // A composition shows at the cursor as it's composed, and goes to the program once it's done.
    await page.evaluate(() => {
        const textarea = document.querySelector("#first textarea") as HTMLTextAreaElement;
        textarea.dispatchEvent(new CompositionEvent("compositionstart"));
        textarea.value = "にほん";
        textarea.dispatchEvent(new InputEvent("input", { data: "にほん", isComposing: true }));
        textarea.value = "日本";
        textarea.dispatchEvent(new CompositionEvent("compositionend", { data: "日本" }));
    });
    found.expect("composing", await main.sent(), "日本");
}

/** The app hears what the program's output changes, in order. */
async function tells(found: Findings, main: Main) {
    // Each write tells what it changed, as fish and cargo set them.
    for (const output of [
        "\x1b]0;~/a b\x07\x1b]7;file://mac/tmp/a%20b\x07\x1b]9;4;1;",
        "40\x07\x1b]0;~/a b\x07",
        "\x1b]9;4;2\x07",
        "\x1b]0;\x07\x1b]9;4;0\x07",
    ])
        await main.write(output);
    found.expect("the title, working directory and progress", await main.told(), [
        ["title", "~/a b"],
        ["directory", "file://mac/tmp/a%20b"],
        ["progress", { state: "normal", percent: 40 }],
        ["progress", { state: "error", percent: 40 }],
        ["title", ""],
        ["progress", "none"],
    ]);
    // The app hears a write's bell once however often it rang, and each notification in order.
    await main.write("\x07build\x07\x1b]9;Tests passed\x07\x1b]777;notify;Codex;Done; 3 files changed\x1b\\");
    await main.write("quiet output\r\n");
    found.expect("bells and notifications", await main.told(), [
        ["bell"],
        ["notification", "", "Tests passed"],
        ["notification", "Codex", "Done; 3 files changed"],
    ]);
}

/**
 * A drag selects and ⌘C copies, the app reads the selection, ⌘-click and a middle click hand a link to the app, a
 * program shapes the pointer, a wheel scrolls history until typing returns to the latest, and the app finds text in
 * history.
 */
async function reads(found: Findings, main: Main, [, rows]: [number, number]) {
    const { page } = main;
    // A screen with a word and a link over two screens of history, once the program clears the screen and its history,
    // as `clear` does.
    await main.write("\x1b[H\x1b[2J\x1b[3J");
    await main.write(
        `${lines(1, rows * 2)}\x1b[H\x1b[2Khello world\r\n\x1b[2Ksee https://example.com/a here\r\n\x1b[2K`,
    );
    const { left, top: third, height } = await main.cursor();
    await main.write("\x1b[1;11H");
    const { left: eleventh } = await main.cursor();
    await main.write("\x1b[3;1H");
    /** The point `row` and `column` of cells from the top-left of the grid, in the page's CSS pixels. */
    const at = (row: number, column: number) =>
        [left + ((eleventh - left) / 10) * column, third + (row - 2) * height] as const;
    /** How many rows the main view sits above the latest. */
    const above = () =>
        page.evaluate((height) => {
            const scroller = document.querySelector("#first > div > div")!;
            return Math.round((scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop) / height);
        }, height);

    // A drag selects a word, and ⌘C copies it.
    await page.evaluate(() => {
        window.copied = "";
        document.addEventListener("copy", (event) => (window.copied = event.clipboardData!.getData("text/plain")));
    });
    await page.mouse.move(...at(0.5, 0.2));
    await page.mouse.down();
    await page.mouse.move(...at(0.5, 4.8), { steps: 4 });
    await page.mouse.up();
    await page.keyboard.press("Meta+c");
    found.expect("dragging across a word, then ⌘C", await page.evaluate(() => window.copied), "hello");
    found.expect("the selection the app reads", await main.selection(), "hello");
    // The copy's glow draws until it has played, and then typing draws again to let go of the selection.
    /** Waits up to two seconds for 100 ms in which the view draws nothing, and returns whether they came. */
    const rests = () =>
        page.evaluate(async () => {
            for (let waits = 0; waits < 20; waits++) {
                window.drew = false;
                await new Promise((done) => setTimeout(done, 100));
                if (!window.drew) return true;
            }
            return false;
        });
    await rests();
    found.expect("typing after a selection", await main.typeWatching("x"), ["x", true]);

    // A drag held above the rows, in the page's top edge, scrolls history a row at a time without the program,
    // selecting the lines that scroll in. It stops when the button comes up, and so do its frames.
    await page.mouse.move(...at(0.5, 4.8));
    await page.mouse.down();
    await page.mouse.move(at(0.5, 4.8)[0], 1, { steps: 2 });
    for (let waits = 0; (await above()) < 3 && waits < 500; waits++) await Bun.sleep(10);
    await page.mouse.up();
    const rested = await rests();
    found.expect(
        "holding a drag above the rows",
        [/\n.*\nhello?$/.test(await main.selection()), rested, (await above()) >= 3, await main.sent()],
        [true, true, true, ""],
    );
    found.expect(
        "typing after the held drag",
        [...(await main.typeWatching("x")), await main.atLatest()],
        ["x", true, true],
    );

    // ⌘-click and a middle click hand the link under the pointer to the app in the browser's place, with how each was
    // clicked, and the program hears nothing of them.
    await main.watchLinks();
    await page.mouse.move(...at(1.5, 10.5));
    await page.keyboard.down("Meta");
    await page.mouse.click(...at(1.5, 10.5));
    await page.keyboard.up("Meta");
    await page.mouse.click(...at(1.5, 10.5), { button: "middle" });
    found.expect(
        "⌘-clicking and middle-clicking a link",
        [await main.opened(), await main.sent()],
        [["⌘ https://example.com/a", "", "middle https://example.com/a", ""], ""],
    );

    // A program shapes the pointer at rest, a link under ⌘ still shows the hand, and a shape the browser can't draw or
    // an empty one shows the I-beam.
    const pointer = async (output: string) => {
        await main.write(output);
        return page.evaluate(() => document.querySelector<HTMLElement>("#first > div")!.style.cursor);
    };
    const shapes = [await pointer("\x1b]22;ew-resize\x07")];
    await page.keyboard.down("Meta");
    shapes.push(await pointer(""));
    await page.keyboard.up("Meta");
    for (const output of ["", "\x1b]22;sideways\x07", "\x1b]22;ew-resize\x07", "\x1b]22;\x07"]) {
        shapes.push(await pointer(output));
    }
    found.expect("a program's pointer shapes", shapes, [
        "ew-resize",
        "pointer",
        "ew-resize",
        "text",
        "ew-resize",
        "text",
    ]);

    // A wheel scrolls history without the program, and typing returns to the latest.
    const ended = page.evaluate(
        () =>
            new Promise((done) =>
                document.querySelector("#first > div > div")!.addEventListener("scrollend", done, { once: true }),
            ),
    );
    await page.mouse.wheel(0, -200);
    await ended;
    await page.evaluate(() => window.settle());
    found.expect("a wheel on the screen", [await main.sent(), (await above()) > 0], ["", true]);
    found.expect(
        "typing after the wheel",
        [...(await main.typeWatching("x")), await main.atLatest()],
        ["x", true, true],
    );
    // Typing in the frame a scroll moved the view returns to the latest too, before the page reports the scroll.
    await page.evaluate(() => {
        document.querySelector("#first > div > div")!.scrollTop = 0;
        window.views.main!.view.sendKey({ key: "x" });
    });
    found.expect(
        "typing in the frame a scroll moved the view",
        [await main.sent(), await main.atLatest()],
        ["x", true],
    );

    // The app finds text in history, without matching case. The view goes to the newest match and tells the app the
    // count and the current match's number, and ending find selects the current match.
    await page.evaluate(() => (window.views.main!.view.findNext("LINE 2"), window.settle()));
    // History keeps the first screen of lines, and the screen keeps the second past its first three rows.
    const kept = [...lines(1, rows).split("\r\n"), ...lines(rows + 4, rows * 2).split("\r\n")];
    const twos = kept.filter((line) => line.startsWith("line 2")).length;
    found.expect("finding in history", [await main.told(), (await above()) > 0], [[["matches", twos, 1]], true]);
    await page.evaluate(() => (window.views.main!.view.endFind(), window.settle()));
    found.expect("ending find", [await main.told(), await main.selection()], [[["matches", 0, 0]], "line 2"]);
    await page.keyboard.type("x");
    found.expect("typing after find", [await main.sent(), await main.atLatest()], ["x", true]);
}

/**
 * A hidden view gives up its frame and what it draws with, and takes output without drawing it. It comes back where it
 * was in history, and it draws that output in the frame it shows again, before the browser paints. A view far from the
 * screen hides too.
 */
async function hides(found: Findings, { page }: Main, [columns, rows]: [number, number]) {
    // A screen of spaces in reverse video stands out from the view's background.
    const hiding = await page.evaluate(async (screen) => {
        const element = document.getElementById("first")!;
        const before = element.querySelector("canvas");
        element.style.display = "none";
        await window.settle();
        const draw = WebGL2RenderingContext.prototype.drawArraysInstanced;
        let draws = 0;
        WebGL2RenderingContext.prototype.drawArraysInstanced = function (...args) {
            draws++;
            draw.apply(this, args);
        };
        window.views.main!.write(`\x1b[H\x1b[7m${" ".repeat(screen)}\x1b[m`);
        await window.settle();
        const hidden = [before!.width === 0, draws];
        const contrast = await new Promise<number>((done) => {
            element.style.display = "";
            // Observers hear of a resize in the order they were made, so this one hears after the view's.
            const observer = new ResizeObserver(() => {
                observer.disconnect();
                const canvas = element.querySelector("canvas")!;
                const probe = document.createElement("canvas").getContext("2d", { willReadFrequently: true })!;
                probe.fillStyle = getComputedStyle(element.firstElementChild!).backgroundColor;
                probe.fillRect(0, 0, 1, 2);
                probe.drawImage(canvas, canvas.width / 2, canvas.height / 2, 1, 1, 0, 1, 1, 1);
                const [r, g, b, , ...middle] = probe.getImageData(0, 0, 1, 2).data;
                done(Math.abs(middle[0]! - r!) + Math.abs(middle[1]! - g!) + Math.abs(middle[2]! - b!));
            });
            observer.observe(element);
        });
        WebGL2RenderingContext.prototype.drawArraysInstanced = draw;
        return [...hidden, contrast > 200];
    }, columns * rows);
    found.expect("hiding a view, writing to it, then showing it", hiding, [true, 0, true]);
    // Hiding stops find's pop and a copy's glow, so neither plays out late once the view shows again.
    const replays = await page.evaluate(async () => {
        const element = document.getElementById("first")!;
        const { view } = window.views.main!;
        view.findNext("line");
        view.endFind();
        const copy = { bubbles: true, cancelable: true, clipboardData: new DataTransfer() };
        element.querySelector("textarea")!.dispatchEvent(new ClipboardEvent("copy", copy));
        await window.settle();
        element.style.display = "none";
        await window.settle();
        element.style.display = "";
        await window.settle();
        await window.settle();
        window.drew = false;
        await new Promise((done) => setTimeout(done, 100));
        return window.drew;
    });
    found.expect("showing a view that hid while its pop and glow played", replays, false);
    // A view hides too as it goes far from the screen, though a frame is due and its program writes on, and it shows as
    // the page finds it near again.
    const far = await page.evaluate(async () => {
        const element = document.getElementById("first")!;
        /** Waits until the page finds the view `near` the screen or far from it, after the view hears. */
        const until = (near: boolean) =>
            new Promise((done) => {
                const observer = new IntersectionObserver(
                    (entries) => entries.at(-1)!.isIntersecting === near && (observer.disconnect(), done(near)),
                    { scrollMargin: "100%" },
                );
                observer.observe(element);
            });
        const draw = WebGL2RenderingContext.prototype.drawArraysInstanced;
        let draws = 0;
        WebGL2RenderingContext.prototype.drawArraysInstanced = function (...args) {
            draws++;
            draw.apply(this, args);
        };
        let writing = true;
        const write = () => writing && (window.views.main!.write("x"), requestAnimationFrame(write));
        write();
        await window.settle();
        element.style.transform = "translateY(100000px)";
        await until(false);
        draws = 0;
        await window.settle();
        WebGL2RenderingContext.prototype.drawArraysInstanced = draw;
        const hidden = [draws, element.querySelector("canvas")!.width];
        writing = false;
        element.style.transform = "";
        await until(true);
        await window.settle();
        return [...hidden, element.querySelector("canvas")!.width > 0];
    });
    found.expect("a view far from the screen while its program writes, then near it again", far, [0, 0, true]);
}

/**
 * A view is gone once the app disposes it, while its client reads on, and a new view shows the client's screen as it
 * is, at the latest with nothing selected, though the last view's find had selected a match, and a click beside the
 * command the program ran meanwhile selects its output. Closing the client closes its PTY.
 */
async function closes(found: Findings, main: Main) {
    const disposed = await main.page.evaluate(() => {
        const { view } = window.views.main!;
        view.dispose();
        try {
            return view.selection;
        } catch (error) {
            return [document.getElementById("first")!.childElementCount, String(error)];
        }
    });
    found.expect("a disposed view", disposed, [0, "Error: This terminal view was disposed."]);
    // With no view, the program clears the screen and runs a command there.
    await main.write(
        "\x1b[2J\x1b[H\x1b]133;A\x07$ echo read on\r\n\x1b]133;C\x07read on\r\n\x1b]133;D;0\x07\x1b]133;A\x07$ ",
    );
    await main.told();
    const again = await main.page.evaluate(async () => {
        const { client } = window.views.main!.view;
        const view = new window.TerminalView({ element: document.getElementById("first")!, client });
        window.views.main = { ...window.views.main!, view };
        await window.settle();
        return [client.status, view.selection];
    });
    const latest = await main.atLatest();
    // A click beside the command, two rows above the cursor, selects the output the new view shows.
    const [{ top, height }, view] = [await main.cursor(), (await main.page.locator("#first").boundingBox())!];
    await main.page.locator("#first").click({ position: { x: 5, y: top - view.y - height * 1.5 } });
    const output = await main.selection();
    await main.page.evaluate(() => {
        const { view } = window.views.main!;
        view.dispose();
        view.client.close();
    });
    found.expect(
        "a new view of the client, then closing it",
        [again, latest, output, await main.told()],
        [["connected", ""], true, "read on", [["closed"]]],
    );
}

/**
 * Text carries the ink of the page's own text in the view's font and colors, within 1% in both themes, in regular,
 * bold and an ANSI color. The ink is how far each pixel goes from the background to the text's color, summed.
 */
async function inks(found: Findings, page: Page) {
    const text = ["The quick brown fox jumps over the lazy dog 0123456789", "~/src main $ git log -3 | cat -A"];
    for (const scheme of ["dark", "light"] as const) {
        for (const style of ["regular", "bold", "red"] as const) {
            const colors = await page.evaluate(
                async ([scheme, style, text]) => {
                    const theme = window.TerminalTheme[scheme];
                    const { background } = theme;
                    const [color, pen] = {
                        regular: [theme.foreground, ""] as const,
                        bold: [theme.foreground, "\x1b[1m"] as const,
                        red: [theme.ansi[1]!, "\x1b[31m"] as const,
                    }[style];
                    const box = { width: "480px", height: "64px", boxSizing: "border-box", background };
                    const { view } = window.show({
                        name: "ink",
                        style: box,
                        theme,
                        pty: (program) =>
                            program.write(new TextEncoder().encode(`\x1b[?25l${pen}${text.join("\r\n")}`)),
                    });
                    const own = document.body.appendChild(document.createElement("pre"));
                    own.textContent = text.join("\n");
                    const weight = style === "bold" ? "bold " : "";
                    const font = `${weight}${view.fontSize}px ${view.fontFamily}`;
                    Object.assign(own.style, { ...box, margin: "0", padding: "10px 12px", font, color });
                    await window.until(() => view.client.status === "connected");
                    await window.settle();
                    return [color, background];
                },
                [scheme, style, text] as const,
            );
            /** The ink of what the page shows in `region`. */
            const ink = async (region: string) => {
                const png = (await page.locator(region).screenshot()).toString("base64");
                return page.evaluate(
                    async ([png, ...colors]) => {
                        const { data } = await window.pixels(png!);
                        const [to, from] = colors.map((color) =>
                            [1, 3, 5].map((at) => parseInt(color.slice(at, at + 2), 16)),
                        );
                        let ink = 0;
                        for (let at = 0; at < data.length; at += 4) {
                            for (let channel = 0; channel < 3; channel++) {
                                const reach = to![channel]! - from![channel]!;
                                ink += Math.min(1, Math.max(0, (data[at + channel]! - from![channel]!) / reach)) / 3;
                            }
                        }
                        return ink;
                    },
                    [png, ...colors],
                );
            };
            const change = ((await ink("#ink")) / (await ink("pre")) - 1) * 100;
            found.expect(
                `the ink of ${style} text in the ${scheme} theme, against the page's own`,
                Math.abs(change) < 1 ? "within 1%" : `${change.toFixed(1)}%`,
                "within 1%",
            );
            await page.evaluate(() => {
                window.views.ink!.close();
                document.querySelector("pre")!.remove();
            });
        }
    }
}

/**
 * Below 1, a theme's background opacity leaves the canvas clear but for the grid's cells, which stay opaque, and the
 * element draws the background at that opacity. Over the theme's background, the page shows what the opaque theme does,
 * within a level. A background the program sets draws opaque, and so does any while the system asks for reduced
 * transparency or more contrast.
 */
async function showsThrough(found: Findings, page: Page) {
    // The checks set both as a person would in the system's settings, so a machine with either on passes too. Chromium
    // emulates both, and WebKit, which doesn't read reduced transparency, emulates contrast.
    const chromium = page.context().browser()!.browserType().name() === "chromium";
    const media = chromium ? await page.context().newCDPSession(page) : undefined;
    const set = async (opaque: boolean) => {
        const contrast = opaque ? "more" : "no-preference";
        if (!media) return page.emulateMedia({ contrast });
        await media.send("Emulation.setEmulatedMedia", {
            features: [
                { name: "prefers-color-scheme", value: "light" },
                { name: "prefers-contrast", value: contrast },
                { name: "prefers-reduced-transparency", value: opaque ? "reduce" : "no-preference" },
            ],
        });
    };
    /** The background an element shows behind its canvas. */
    const background = (id: string) =>
        page.evaluate(async (id) => {
            await window.settle();
            return getComputedStyle(document.getElementById(id)!.firstElementChild!).backgroundColor;
        }, id);
    /** The translucent view's first alpha and its highest. */
    const alphas = () =>
        page.evaluate(async () => {
            await window.settle();
            const canvas = document.querySelector<HTMLCanvasElement>("#glass canvas")!;
            const probe = new OffscreenCanvas(canvas.width, canvas.height).getContext("2d")!;
            probe.drawImage(canvas, 0, 0);
            const { data } = probe.getImageData(0, 0, canvas.width, canvas.height);
            return [data[3], Math.max(...data.filter((_, at) => at % 4 === 3))];
        });
    await set(false);
    await page.evaluate(async () => {
        const theme = window.TerminalTheme.dark;
        for (const [name, backgroundOpacity] of [
            ["opaque", 1],
            ["glass", 0.7],
        ] as const) {
            const { view } = window.show({
                name,
                style: { background: theme.background },
                theme: { ...theme, backgroundOpacity },
                pty: (program) =>
                    program.write(new TextEncoder().encode("\x1b[?25lHi \x1b[41m x \x1b[m \x1b[1mB\x1b[m")),
            });
            await window.until(() => view.client.status === "connected");
        }
    });
    found.expect("a translucent background's canvas, cleared and with opaque cells", await alphas(), [0, 255]);
    const glass = await background("glass");
    found.expect(
        "a translucent background's element",
        /^rgba\(\d+, \d+, \d+, 0\.70?\d*\)$/.test(glass) ? "at 0.7" : glass,
        "at 0.7",
    );
    const shots = [await page.locator("#opaque").screenshot(), await page.locator("#glass").screenshot()];
    const differs = await page.evaluate(
        async (pngs) => {
            const [opaque, glass] = [(await window.pixels(pngs[0]!)).data, (await window.pixels(pngs[1]!)).data];
            if (opaque.length !== glass.length) return -1;
            return opaque.filter((value, at) => Math.abs(value - glass[at]!) > 1).length;
        },
        shots.map((png) => png.toString("base64")),
    );
    found.expect("a translucent background over the theme's, against the opaque theme", differs, 0);
    await set(true);
    found.expect(
        "a translucent background's element with the system's settings on",
        await background("glass"),
        await background("opaque"),
    );
    found.expect("a translucent background's canvas with the system's settings on", await alphas(), [255, 255]);
    await set(false);
    found.expect("a translucent background's canvas with the system's settings off again", await alphas(), [0, 255]);
    await page.evaluate(() => {
        window.views.glass!.write(`\x1b]11;${window.TerminalTheme.dark.background}\x07`);
    });
    found.expect("a translucent background the program sets", await alphas(), [255, 255]);
}

/**
 * On a touch screen, a tap focuses the view and floats the key row at the bottom of the page, with the grid above it, a
 * Ctrl chord comes from the row, a tap opens a link while a mouse there still acts as a mouse, and output that reaches
 * the bottom stays above the row as the keyboard rises and the browser pans the page.
 */
async function touches(found: Findings, main: Main) {
    const { page } = main;
    await page.evaluate(() => {
        const element = document.getElementById("first")!;
        window.show({ name: "main", element, pty: (program) => ({ resize: program.resize }) });
    });
    const grid = await main.fit();
    // With no keyboard rising, as here, the row shows a moment after focus.
    await page.touchscreen.tap(100, 100);
    const escape = page.getByRole("button", { name: "Esc" });
    await escape.waitFor();
    const raised = await main.fit();
    found.expect("the grid above the key row", [raised[0], raised[1] < grid[1]], [grid[0], true]);

    // The row's Control arms for the next key, which types a chord, and lets go once it's used.
    await page.getByRole("button", { name: "Control", exact: true }).tap();
    await page.keyboard.insertText("c");
    const armed = (await page.locator("[aria-pressed=true]").count()) > 0;
    found.expect("a Control chord from the key row", [await main.sent(), armed], ["\x03", false]);

    // A tap on a web link opens it, once, without the program, and leaves the view focused.
    const focused = () => page.evaluate(() => document.activeElement === document.querySelector("#first textarea"));
    /** The point `right` and `down` from the cursor's cell's left middle, in #first. */
    const fromCursor = async (right: number, down: number) => {
        const [{ left, top, height }, view] = [await main.cursor(), (await page.locator("#first").boundingBox())!];
        return { x: left - view.x + right, y: top - view.y + height * (0.5 + down) };
    };
    await main.watchLinks();
    await main.write("https://example.com/a\x1b[1;3H");
    const onLink = await fromCursor(2, 0);
    await page.locator("#first").tap({ position: onLink });
    found.expect(
        "tapping a link",
        [await main.sent(), await main.opened(), await focused()],
        ["", ["https://example.com/a"], true],
    );

    // No bar shows under a finger, so a tap beside a finished command only focuses, and selects nothing.
    await main.write("\r\n\x1b]133;A\x07$ echo one\r\n\x1b]133;C\x07one\r\n\x1b]133;D;0\x07\x1b]133;A\x07$ ");
    // The cursor waits at the next prompt, two rows below the finished command's.
    const beside = { x: 5, y: (await fromCursor(0, -2)).y };
    await page.locator("#first").tap({ position: beside });
    found.expect("tapping beside a finished command", [await main.selection(), await focused()], ["", true]);

    // A mouse on a touch screen is still a mouse, since each press goes by the device that made it. Its click beside
    // the command selects the output, links show nothing under it, and its plain click on a link opens nothing, while a
    // tap there opens it and marks links again.
    const linkRow = async () => {
        const view = (await page.locator("#first").boundingBox())!;
        await page.evaluate(() => window.settle());
        return page.screenshot({ clip: { x: view.x, y: view.y + onLink.y - 8, width: 160, height: 16 } });
    };
    const marked = await linkRow();
    await page.locator("#first").click({ position: beside });
    const selected = await main.selection();
    const unmarked = await linkRow();
    await page.locator("#first").click({ position: onLink });
    await page.locator("#first").tap({ position: onLink });
    found.expect(
        "a mouse and then a finger on a touch screen",
        [selected, unmarked.equals(marked), await main.opened()],
        ["one", false, ["", "https://example.com/a"]],
    );

    // As the keyboard rises, the grid fits above the row on it, and output and typing that reach the bottom row stay
    // above the row, also once the browser pans the page to keep the cursor in view. A visual viewport shorter than the
    // page stands in for the keyboard, and one moved down the page for the pan.
    const viewport = (change: "resize" | "scroll", property: "height" | "offsetTop", value: number) =>
        page.evaluate(
            ([change, property, value]) => {
                Object.defineProperty(visualViewport, property, { value });
                visualViewport!.dispatchEvent(new Event(change));
            },
            [change, property, value] as const,
        );
    /** Whether the grid's first row and the cursor's cell show between the top of what a person sees and the key row. */
    const shows = async () => {
        const [grid, seen] = await page.evaluate(async () => {
            await window.settle();
            return [document.querySelector("#first canvas")!.getBoundingClientRect().top, visualViewport!.offsetTop];
        });
        const [{ top, height }, row] = [await main.cursor(), (await escape.boundingBox())!];
        return [grid! >= seen!, top >= seen! && top + height <= row.y];
    };
    await viewport("resize", "height", 300);
    const risen = await main.fit();
    await main.write(`\r\n${lines(1, risen[1] * 2)}\r\n$ `);
    await page.keyboard.insertText("ls");
    const shown = [risen[1] < raised[1], await main.sent(), await shows()];
    await viewport("scroll", "offsetTop", 60);
    found.expect(
        "output reaching the bottom as the keyboard rises, then as the browser pans",
        [...shown, await shows()],
        [true, "ls", [true, true], [true, true]],
    );
}
