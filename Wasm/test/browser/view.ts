// Checks the package's TerminalView in a page as an app uses it. The view fits its element, sends the program what a
// person types, pastes and focuses, follows the theme, keeps focus as it moves to another element, and starts over
// when it's reset. Its history scrolls, and a reader keeps their place through output and a reset with a replay. A
// person selects with the mouse, unless the program takes it, copies and pastes with each platform's keys, and
// composes text at the cursor. The bytes each check expects come from the xterm and kitty keyboard protocols.

import type { Browser, Page } from "playwright-core";
import type { Terminal } from "../../src/core.ts";
import type { TerminalView } from "../../src/index.ts";

declare global {
    interface Window {
        Terminal: typeof Terminal;
        TerminalView: typeof TerminalView;
        /** A terminal that takes what the main view does, for its replay. */
        mirror: Terminal;
        /** The views the checks made, with the input each sent and the grids it fit, by name. */
        views: Record<string, { view: TerminalView; sent: string[]; fits: [number, number][] }>;
        /** The text the last copy put on the clipboard. */
        copied: string;
        /** What each menu's Copy would copy, or null where the view cancelled the menu. */
        menus: (string | null)[];
        /** How many times the page has drawn text on a canvas. */
        filled: number;
        /** Whether the view cancelled the last key. */
        cancelled: boolean;
    }
}

/** Asks for the grid's size, as the cursor's position once it's moved as far as it goes. */
const size = "\x1b[999;999H\x1b[6n\x1b[H";

/** Lines numbered `from` through `to`, without a newline after the last. */
const lines = (from: number, to: number) =>
    Array.from({ length: to - from + 1 }, (_, index) => `line ${from + index}`).join("\r\n");

/** Runs the checks in a page of `browser` that `server` serves, and returns those that failed. */
export async function checkView(browser: Browser, server: URL): Promise<string[]> {
    const tab = await browser.newPage({ deviceScaleFactor: 2, colorScheme: "light" });
    const load = async (tab: Page) => {
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalView);
    };
    const failures: string[] = [];
    const expect = (what: string, actual: unknown, expected: unknown) => {
        const [found, wanted] = [JSON.stringify(actual), JSON.stringify(expected)];
        if (found !== wanted) failures.push(`${what}: ${found}, not ${wanted}`);
    };
    const make = (name: string, element: string, fits: boolean) =>
        tab.evaluate(
            ([name, element, fits]) => {
                const decoder = new TextDecoder();
                const record = { sent: [] as string[], fits: [] as [number, number][] };
                const view = new window.TerminalView({
                    onInput: (bytes) => record.sent.push(decoder.decode(bytes)),
                    ...(fits ? { onFit: (columns: number, rows: number) => record.fits.push([columns, rows]) } : {}),
                    blinksCursor: false,
                });
                window.views[name] = { view, ...record };
                view.mount(document.getElementById(element)!);
            },
            [name, element, fits] as const,
        );
    const write = (text: string, name = "main") =>
        tab.evaluate(([name, text]) => window.views[name]!.view.write(new TextEncoder().encode(text)), [
            name,
            text,
        ] as const);
    /** The input a view sent since the last time this asked. */
    const sent = (name = "main") => tab.evaluate((name) => window.views[name]!.sent.splice(0).join(""), name);
    /** The next grid the main view fits, after any it fit before. */
    const fit = async () => {
        await tab.waitForFunction(() => window.views.main!.fits.length > 0);
        return tab.evaluate(() => window.views.main!.fits.splice(0).at(-1)!);
    };
    const resize = ([columns, rows]: [number, number]) =>
        tab.evaluate(([columns, rows]) => window.views.main!.view.resize(columns, rows), [columns, rows] as const);
    /** Waits for a change of the system's theme to arrive, and for the views to draw. */
    const settled = () =>
        tab.evaluate(() => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done))));
    const paste = (text: string) =>
        tab.evaluate((text) => {
            const clipboardData = new DataTransfer();
            clipboardData.setData("text/plain", text);
            document.activeElement!.dispatchEvent(
                new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData }),
            );
        }, text);
    /** Whether the main view, in #second, looks as the fresh one beside it does. */
    const looksFresh = async () =>
        (await tab.locator("#second").screenshot()).equals(await tab.locator("#fresh").screenshot());
    /** Scrolls the main view `top` CSS pixels into its history, or short of the latest when negative. */
    const scroll = (top: number) =>
        tab.evaluate(
            (top) =>
                new Promise((done) => {
                    const scroller = document.querySelector("#second > div > div")!;
                    const frames = () => requestAnimationFrame(() => requestAnimationFrame(done));
                    scroller.addEventListener("scrollend", frames, { once: true });
                    scroller.scrollTop = top < 0 ? scroller.scrollHeight - scroller.clientHeight + top : top;
                }),
            top,
        );
    /**
     * Whether the main view's scroller reaches the latest, once any scroll there ends. Safari rounds the scroller's
     * end up to a CSS pixel and its offset down, so the latest can be a pixel short of the end.
     */
    const atLatest = () =>
        tab
            .waitForFunction(
                () => {
                    const scroller = document.querySelector("#second > div > div")!;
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
    const theme = (background?: string) =>
        tab.evaluate((background) => {
            const colors = { foreground: "white", cursor: "white", cursorInk: "black" };
            const theme = { ...colors, ansi: Array(16).fill("gray"), selection: "blue", selectionInk: "white" };
            window.views.main!.view.theme = background ? { ...theme, background } : undefined;
        }, background);

    try {
        await load(tab);

        // The terminal keeps its grid until the app resizes it, where the program's output takes the new one.
        await make("main", "first", true);
        const first = await fit();
        await write(size);
        expect("the grid before the app resizes it", await sent(), "\x1b[24;80R");
        await resize(first);
        await write(size);
        expect("the grid the view fits", await sent(), `\x1b[${first[1]};${first[0]}R`);
        // The view pads the grid by 12 CSS pixels at each side and 10 above and below, so this doubles its room.
        await tab.evaluate(() => {
            Object.assign(document.getElementById("first")!.style, { width: "1256px", height: "780px" });
        });
        const doubled = await fit();
        const twice = first.map((count, index) => doubled[index]! - count * 2);
        expect(
            `the grid in twice the room of ${first.join(" × ")}, which is ${doubled.join(" × ")}, has twice the cells`,
            twice.every((extra) => extra <= 1 && extra >= 0),
            true,
        );
        await resize(doubled);

        await write("\x1b[?1004h");
        expect("asking for focus reports while the view has none", await sent(), "\x1b[O");
        await tab.click("#first");
        expect("focusing the view under mode 1004", await sent(), "\x1b[I");
        await tab.keyboard.type("ls -a");
        await tab.keyboard.insertText("é🐦");
        expect("typing", await sent(), "ls -aé🐦");
        const keys = [
            ["Enter", "\r"],
            ["Tab", "\t"],
            ["Shift+Tab", "\x1b[Z"],
            ["Backspace", "\x7f"],
            ["Escape", "\x1b"],
            ["ArrowUp", "\x1b[A"],
            ["Control+ArrowLeft", "\x1b[1;5D"],
            ["Home", "\x1b[H"],
            ["F5", "\x1b[15~"],
            ["Control+c", "\x03"],
        ];
        for (const [key, bytes] of keys) {
            await tab.keyboard.press(key!);
            expect(`pressing ${key}`, await sent(), bytes);
        }
        await write("\x1b[?1h");
        await tab.keyboard.press("ArrowUp");
        expect("pressing ArrowUp under application cursor keys", await sent(), "\x1bOA");
        await write("\x1b[?1l\x1b[>1u");
        for (const [key, bytes] of [
            ["Escape", "\x1b[27u"],
            ["Control+c", "\x1b[99;5u"],
            ["Shift+Enter", "\x1b[13;2u"],
        ]) {
            await tab.keyboard.press(key!);
            expect(`pressing ${key} under kitty's disambiguation`, await sent(), bytes);
        }
        await write("\x1b[<u");
        await paste("one\ntwo");
        expect("pasting", await sent(), "one\rtwo");
        await write("\x1b[?2004h");
        await paste("one\ntwo");
        expect("pasting under mode 2004", await sent(), "\x1b[200~one\rtwo\x1b[201~");
        await tab.click("#other");
        expect("focusing another element", await sent(), "\x1b[O");
        await tab.click("#first");
        expect("focusing the view again", await sent(), "\x1b[I");

        await write("\x1b[?2031h");
        await theme("#102030");
        expect("a dark theme under mode 2031", await sent(), "\x1b[?997;1n");
        await write("\x1b]11;?\x07");
        expect("the background a program asks for", await sent(), "\x1b]11;rgb:1010/2020/3030\x1b\\");
        await theme("rgb(250 250 250)");
        expect("a light theme", await sent(), "\x1b[?997;2n");
        await write("\x1b]11;?\x07");
        expect("the light background", await sent(), "\x1b]11;rgb:fafa/fafa/fafa\x1b\\");
        await theme();
        expect("the system's theme, which is light too", await sent(), "");
        await tab.emulateMedia({ colorScheme: "dark" });
        await settled();
        expect("the system turning dark", await sent(), "\x1b[?997;1n");
        await tab.emulateMedia({ colorScheme: "light" });
        await settled();
        expect("the system turning light", await sent(), "\x1b[?997;2n");
        const thrown = await tab.evaluate(() => {
            const { view } = window.views.main!;
            const colors = { foreground: "white", background: "nothing", cursor: "white", cursorInk: "black" };
            try {
                view.theme = { ...colors, ansi: Array(16).fill("gray"), selection: "blue", selectionInk: "white" };
            } catch (error) {
                return [String(error), view.theme ?? null];
            }
        });
        expect("a theme with a color that isn't CSS", thrown, ["TypeError: nothing isn't a CSS color.", null]);

        // A view that moves keeps its focus and its terminal, and fits its new element.
        await tab.evaluate(() => window.views.main!.view.mount(document.getElementById("second")!));
        await settled();
        const focused = await tab.evaluate(() => document.getElementById("second")!.contains(document.activeElement));
        expect("moving to another element", [await sent(), focused], ["", true]);
        await tab.keyboard.type("x");
        expect("typing after the move", await sent(), "x");
        const second = await fit();
        await resize(second);

        // A view without onFit resizes its terminal itself, and a reset view looks as a new one does.
        await write("\x1b[1mhello\r\n");
        await make("fresh", "fresh", false);
        await settled();
        await write(size, "fresh");
        expect("the grid a view fits itself", await sent("fresh"), `\x1b[${second[1]};${second[0]}R`);
        await tab.click("#other");
        expect("focusing another element before the reset", await sent(), "\x1b[O");
        await tab.evaluate(() => window.views.main!.view.reset());
        await write(`\x1b[6n${size}`);
        expect("the cursor and grid after the reset", await sent(), `\x1b[1;1R\x1b[${second[1]};${second[0]}R`);
        await tab.click("#second");
        await paste("one\ntwo");
        await tab.click("#other");
        expect("focusing and pasting after the reset clears their modes", await sent(), "one\rtwo");
        await settled();
        expect("a reset view's picture is a new view's", await looksFresh(), true);

        // History scrolls on the page's scroller, and a view away from the latest keeps the reader's place through
        // output and through a reset with its terminal's replay, as a client that attaches again draws it.
        const rows = second[1];
        await tab.evaluate(([columns, rows]) => {
            window.views.main!.view.reset();
            window.mirror = new window.Terminal(columns, rows);
        }, second);
        const both = (text: string) =>
            tab.evaluate((text) => {
                const bytes = new TextEncoder().encode(text);
                window.views.main!.view.write(bytes);
                window.mirror.write(bytes);
            }, text);
        await both(`\x1b[?25l${lines(1, rows * 3)}`);
        await write(`\x1b[?25l${lines(1, rows)}`, "fresh");
        expect("a view at the latest as its output fills history", await atLatest(), true);
        await scroll(0);
        expect("a view scrolled to the top of its history", await looksFresh(), true);
        await both(`\r\n${lines(rows * 3 + 1, rows * 4)}`);
        await settled();
        expect("a view away from the latest as output arrives", await looksFresh(), true);
        await tab.evaluate(() => {
            const { view } = window.views.main!;
            view.reset();
            view.write(window.mirror.replay());
        });
        await settled();
        expect("a view away from the latest as its terminal's replay redraws it", await looksFresh(), true);
        await tab.click("#second");
        await tab.keyboard.type("x");
        expect("typing in a view away from the latest", [await sent(), await atLatest()], ["x", true]);
        // A scroll that stops within half a row of the latest goes on to it, and the view follows output again.
        await scroll(-3);
        await both(`\r\n${lines(rows * 4 + 1, rows * 5)}`);
        expect("a view scrolled to just short of the latest as output arrives", await atLatest(), true);

        // A person selects with the mouse, a word or a line with more clicks, and copies with ⌘C or the menu.
        await tab.evaluate(() => window.views.main!.view.reset());
        await write(
            `${lines(1, rows * 2)}\x1b[H\x1b[2Khello world\r\n\x1b[2Ksee https://example.com/a here\r\n\x1b[2K`,
        );
        /** Where the main view's textarea sits, on the cursor's cell, in the page's CSS pixels. */
        const textarea = async () => {
            await settled();
            return tab.evaluate(() => {
                const { left, top } = document.querySelector("#second textarea")!.getBoundingClientRect();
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
                    const scroller = document.querySelector("#second > div > div")!;
                    return Math.round((scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop) / height);
                },
                (bottom - top) / 2,
            );
        /** What ⌘C copies. */
        const copied = async () => {
            await tab.evaluate(() => {
                window.copied = "";
                document.addEventListener(
                    "copy",
                    (event) => (window.copied = event.clipboardData!.getData("text/plain")),
                    { once: true },
                );
            });
            await tab.keyboard.press("Meta+c");
            return tab.evaluate(() => window.copied);
        };
        /** Whether the main view sent `step` one or more times, and nothing else, since `sent` last asked. */
        const steps = async (step: string) => {
            const text = await sent();
            return text.length > 0 && !text.replaceAll(step, "");
        };
        // The browser builds its menu from what's under the pointer once the menu's event is done.
        await tab.evaluate(() => {
            window.menus = [];
            document.addEventListener("contextmenu", (event) => {
                const textarea = document.querySelector("#second textarea") as HTMLTextAreaElement;
                const { value, selectionStart, selectionEnd } = textarea;
                const under = document.elementFromPoint(event.clientX, event.clientY) === textarea;
                window.menus.push(
                    event.defaultPrevented ? null : under ? value.slice(selectionStart, selectionEnd) : "",
                );
            });
        });
        await tab.mouse.move(...at(0.5, 0.2));
        await tab.mouse.down();
        await tab.mouse.move(...at(0.5, 4.8), { steps: 4 });
        await tab.mouse.up();
        expect("dragging across a word", await copied(), "hello");
        await tab.mouse.dblclick(...at(0.5, 8.5));
        expect("double-clicking a word", await copied(), "world");
        await tab.mouse.click(...at(0.5, 2.5), { clickCount: 3 });
        expect("triple-clicking a line", await copied(), "hello world");
        await tab.mouse.click(...at(1.5, 2.5), { button: "right" });
        expect("the menu's Copy", await tab.evaluate(() => window.menus.splice(0)), ["hello world"]);
        await tab.keyboard.type("x");
        expect("typing lets go of the selection", [await sent(), await copied()], ["x", ""]);

        // The link under the pointer engages while ⌘ is held, and the pointing hand shows it.
        const pointer = () => tab.evaluate(() => (document.querySelector("#second > div") as HTMLElement).style.cursor);
        await tab.mouse.move(...at(1.5, 10.5));
        await tab.keyboard.down("Meta");
        const engaged = await pointer();
        await tab.keyboard.up("Meta");
        expect("holding ⌘ over a link, then letting go", [engaged, await pointer()], ["pointer", "text"]);

        // Shift-Page Up and Shift-Page Down page through history, and a wheel scrolls it, without the program.
        await tab.keyboard.press("Shift+PageUp");
        await settled();
        const paged = await above();
        await tab.keyboard.press("Shift+PageDown");
        await settled();
        expect("paging up and down through history", [await sent(), paged, await above()], ["", rows - 1, 0]);
        const ended = tab.evaluate(
            () =>
                new Promise((done) =>
                    document.querySelector("#second > div > div")!.addEventListener("scrollend", done, { once: true }),
                ),
        );
        await tab.mouse.wheel(0, -200);
        await ended;
        expect("a wheel on the screen", [await sent(), (await above()) > 0], ["", true]);
        await tab.keyboard.type("x");
        expect("typing after the wheel", [await sent(), await atLatest()], ["x", true]);

        // A program that reports the mouse takes a press, the menu's and a wheel's, and a full-screen program takes
        // the wheel as arrow keys. The view takes the program's modes as it draws.
        await write("\x1b[?1000h\x1b[?1006h");
        await settled();
        await tab.mouse.click(...at(0.5, 2.5));
        await tab.mouse.click(...at(0.5, 2.5), { button: "right" });
        expect(
            "clicking and right-clicking under mode 1000",
            [await sent(), await tab.evaluate(() => window.menus.splice(0))],
            ["\x1b[<0;3;1M\x1b[<0;3;1m\x1b[<2;3;1M\x1b[<2;3;1m", [null]],
        );
        await tab.mouse.wheel(0, -100);
        await settled();
        expect("a wheel under mode 1000", [await steps("\x1b[<64;3;1M"), await above()], [true, 0]);
        // A scroll ends once the wheel rests a moment.
        await write("\x1b[?1000l\x1b[?1049h");
        await new Promise((done) => setTimeout(done, 200));
        await tab.mouse.wheel(0, -100);
        expect("a wheel on the alternate screen", await steps("\x1b[A"), true);
        await write("\x1b[?1049l\x1b[?1006l");

        // A composition shows at the cursor as it's composed, and goes to the program once it's done.
        const composed = await tab.evaluate(() => {
            const textarea = document.querySelector("#second textarea") as HTMLTextAreaElement;
            textarea.dispatchEvent(new CompositionEvent("compositionstart"));
            textarea.value = "にほん";
            textarea.dispatchEvent(new InputEvent("input", { data: "にほん", isComposing: true }));
            const shown = [textarea.style.opacity, textarea.getBoundingClientRect().left];
            textarea.value = "日本";
            textarea.dispatchEvent(new CompositionEvent("compositionend", { data: "日本" }));
            return [...shown, textarea.style.opacity];
        });
        expect("composing at the cursor", [...composed, await sent()], ["1", left, "0", "日本"]);

        await tab.evaluate(() => window.views.fresh!.view.dispose());
        const disposed = await tab.evaluate(() => {
            try {
                window.views.fresh!.view.write(new Uint8Array(1));
            } catch (error) {
                return [document.getElementById("fresh")!.childElementCount, String(error)];
            }
        });
        expect("a disposed view", disposed, [0, "Error: This terminal view was disposed."]);

        // Safari before 26.2 never says a scroll ended, so the view ends one once it rests.
        const resting = await browser.newPage({ deviceScaleFactor: 2 });
        await resting.addInitScript(() => delete (HTMLElement.prototype as { onscrollend?: unknown }).onscrollend);
        await load(resting);
        const follows = await resting.evaluate(
            async ([text, more]) => {
                const view = new window.TerminalView({ onInput() {} });
                view.mount(document.getElementById("first")!);
                const scroller = document.querySelector("#first > div > div")!;
                const drawn = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
                const rest = (top: number) => {
                    scroller.scrollTop = top;
                    return new Promise((done) => setTimeout(done, 500));
                };
                view.write(new TextEncoder().encode(text));
                await drawn();
                await rest(0);
                await rest(scroller.scrollHeight - scroller.clientHeight);
                view.write(new TextEncoder().encode(more));
                await drawn();
                return scroller.scrollHeight - scroller.clientHeight - scroller.scrollTop <= 1;
            },
            [lines(1, 100), `\r\n${lines(101, 110)}`] as const,
        );
        expect("a view scrolled back to the latest without scrollend as output arrives", follows, true);
        await resting.close();

        // Each glyph on a screen the view hasn't drawn draws once, even on the screen that fills the page partway
        // through and starts it over. Six screens of ideographs hold more glyphs than a page, and showing the first
        // again draws it again, since the page started over after it.
        const filling = await browser.newPage({ deviceScaleFactor: 2 });
        await filling.addInitScript(() => {
            const fillText = CanvasRenderingContext2D.prototype.fillText;
            window.filled = 0;
            CanvasRenderingContext2D.prototype.fillText = function (...text) {
                window.filled++;
                fillText.apply(this, text);
            };
        });
        await load(filling);
        const [glyphs, drawn] = await filling.evaluate(async () => {
            const drawn = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            let grid = [0, 0];
            const view = new window.TerminalView({
                onInput() {},
                onFit(columns, rows) {
                    grid = [columns, rows];
                    view.resize(columns, rows);
                },
            });
            view.mount(document.getElementById("first")!);
            await document.fonts.ready;
            await drawn();
            const [columns, rows] = grid as [number, number];
            const across = Math.floor(columns / 2);
            const screen = (index: number) => {
                let text = "\x1b[?25l\x1b[2J";
                for (let row = 0; row < rows; row++) {
                    const first = 0x4e00 + (index * rows + row) * across;
                    text += `\x1b[${row + 1}H${String.fromCodePoint(...Array.from({ length: across }, (_, at) => first + at))}`;
                }
                return new TextEncoder().encode(text);
            };
            const counts: number[] = [];
            for (const index of [0, 1, 2, 3, 4, 5, 0]) {
                window.filled = 0;
                view.write(screen(index));
                await drawn();
                counts.push(window.filled);
            }
            return [rows * across, counts] as const;
        });
        expect("drawing screens of new ideographs as the page fills", drawn, Array(drawn.length).fill(glyphs));
        await filling.close();

        // Off Apple, Control-Shift-C and Control-Insert copy and keep the selection, and Control-Shift-V and
        // Shift-Insert leave the paste to the browser. Chromium pastes on Shift-Insert even on a Mac, and the check sets
        // that paste aside. Control-C and Control-V go to the program, selection or not.
        const windows = await browser.newPage({ deviceScaleFactor: 2 });
        await windows.addInitScript(() =>
            Object.defineProperty(Navigator.prototype, "platform", { get: () => "Win32" }),
        );
        await load(windows);
        const corner = await windows.evaluate(async () => {
            const decoder = new TextDecoder();
            const sent: string[] = [];
            const view = new window.TerminalView({
                onInput: (bytes) => sent.push(decoder.decode(bytes)),
                blinksCursor: false,
            });
            window.views.main = { view, sent, fits: [] };
            view.mount(document.getElementById("first")!);
            view.write(new TextEncoder().encode("hello world\x1b[H\x1b[?2004h"));
            window.copied = "";
            document.addEventListener("copy", (event) => (window.copied = event.clipboardData!.getData("text/plain")));
            document.addEventListener("keydown", (event) => (window.cancelled = event.defaultPrevented));
            await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            const { left, top } = document.querySelector("#first textarea")!.getBoundingClientRect();
            return [left + 4, top + 4] as const;
        });
        /** What pressing `key` sends, besides the browser's own paste, and copies, and whether the view cancels it. */
        const press = async (key: string) => {
            await windows.keyboard.press(key);
            return windows.evaluate(() => {
                const sent = window.views.main!.sent.splice(0).join("");
                const pressed = [sent.replace("\x1b[200~hello world\x1b[201~", ""), window.copied, window.cancelled];
                window.copied = "";
                return pressed;
            });
        };
        await windows.mouse.click(...corner, { clickCount: 3 });
        const clipboard = [
            "Control+Shift+C",
            "Control+Insert",
            "Control+Shift+V",
            "Shift+Insert",
            "Control+c",
            "Control+v",
        ];
        const pressed = [];
        for (const key of clipboard) pressed.push(await press(key));
        expect("copying and pasting off Apple", pressed, [
            ["", "hello world", true],
            ["", "hello world", true],
            ["", "", false],
            ["", "", false],
            ["\x03", "", true],
            ["\x16", "", true],
        ]);
        await windows.close();

        if (browser.browserType().name() === "chromium") {
            // Chromium draws at 2× whatever scale a page emulates, and a view fits the grid it fits at 2×.
            const scaled = await browser.newPage({ deviceScaleFactor: 3 });
            await load(scaled);
            const fits = await scaled.evaluate(
                () =>
                    new Promise((done) => {
                        const view = new window.TerminalView({
                            onInput() {},
                            onFit: (columns, rows) => done([columns, rows]),
                        });
                        view.mount(document.getElementById("first")!);
                    }),
            );
            expect("the grid in a page whose scale isn't its device pixels'", fits, first);
            await scaled.close();
        }
    } catch (error) {
        failures.push(String(error));
    } finally {
        await tab.close();
    }
    return failures;
}
