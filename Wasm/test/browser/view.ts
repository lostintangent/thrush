// Checks the package's TerminalView in a page as an app uses it. The view fits its element, sends the program what a
// person types, pastes and focuses and the keys the app sends, follows the theme, keeps focus as it moves to another
// element, and starts over when it's reset. Its history scrolls on the page's scroller, and a reader keeps their
// place through output. A person selects with the mouse, unless the program takes it, copies and pastes with each
// platform's keys, and composes text at the cursor. Each check proves what the view itself does with the page's
// events. The core's tests prove what the terminal answers, such as each key's encoding under a program's modes. The
// bytes each check expects come from the xterm and kitty keyboard protocols.

import type { Browser, Page } from "playwright-core";
import type { TerminalTheme, TerminalView } from "../../src/index.ts";
import { Findings } from "./failures.ts";

declare global {
    interface Window {
        TerminalView: typeof TerminalView;
        TerminalTheme: typeof TerminalTheme;
        /** The views the checks made, with the input each sent and the grids it fit, by name. */
        views: Record<string, { view: TerminalView; sent: string[]; fits: [number, number][] }>;
        /** The text the last copy put on the clipboard. */
        copied: string;
        /** What each menu's Copy would copy, or null where the view cancelled the menu. */
        menus: (string | null)[];
        /** What each click on the page's link would open, or "" where the view cancelled it. */
        opens: string[];
        /** How many times the page has drawn text on a canvas. */
        filled: number;
        /** Whether the view cancelled the last key. */
        cancelled: boolean;
        /**
         * What lost the page's first WebGL context as it was made, or null when the browser had lost it, and when the
         * page heard it was lost.
         */
        lose: WEBGL_lose_context | null;
        contextLost: Promise<void>;
        /** The view the page made last. */
        last: TerminalView;
        /** What the page's Content Security Policy would have refused, by directive. */
        refused: string[];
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
    const make = (name: string, element: string, fits: boolean, autoFocus?: boolean) =>
        tab.evaluate(
            ([name, element, fits, autoFocus]) => {
                const decoder = new TextDecoder();
                const record = { sent: [] as string[], fits: [] as [number, number][] };
                const view = new window.TerminalView({
                    element: document.getElementById(element)!,
                    onInput: (bytes) => record.sent.push(decoder.decode(bytes)),
                    ...(fits ? { onFit: (columns: number, rows: number) => record.fits.push([columns, rows]) } : {}),
                    blinksCursor: false,
                    autoFocus,
                });
                window.views[name] = { view, ...record };
            },
            [name, element, fits, autoFocus] as const,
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
            const colors = { foreground: "white", cursor: "white", cursorForeground: "black" };
            const theme = { ...colors, ansi: Array(16).fill("gray"), selection: "blue", selectionForeground: "white" };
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
        await paste("one\ntwo");
        expect("pasting", await sent(), "one\rtwo");
        // Bracketed paste stays on until the reset below clears it.
        await write("\x1b[?2004h");
        await tab.click("#other");
        expect("focusing another element", await sent(), "\x1b[O");
        await tab.click("#first");
        expect("focusing the view again", await sent(), "\x1b[I");

        await write("\x1b[?2031h");
        await theme("#102030");
        expect("an app's dark theme under mode 2031", await sent(), "\x1b[?997;1n");
        // The view reads the theme's CSS color into the core's palette, channel by channel.
        await write("\x1b]11;?\x07");
        expect("the background a program asks for", await sent(), "\x1b]11;rgb:1010/2020/3030\x1b\\");
        await theme();
        expect("the system's theme again, which is light", await sent(), "\x1b[?997;2n");
        await tab.emulateMedia({ colorScheme: "dark" });
        await settled();
        expect("the system turning dark", await sent(), "\x1b[?997;1n");
        await tab.emulateMedia({ colorScheme: "light" });
        await settled();
        expect("the system turning light", await sent(), "\x1b[?997;2n");
        // A canvas can't resolve a var(), though it passes as CSS, so the view takes neither.
        const thrown = await tab.evaluate(() =>
            ["nothing", "var(--accent)"].map((cursor) => {
                const { view } = window.views.main!;
                try {
                    view.theme = { ...window.TerminalTheme.dark, cursor };
                } catch (error) {
                    return [String(error), view.theme ?? null];
                }
            }),
        );
        expect("themes with colors the view can't draw", thrown, [
            ["TypeError: nothing isn't a resolved CSS color.", null],
            ["TypeError: var(--accent) isn't a resolved CSS color.", null],
        ]);

        // A view that moves keeps its focus and its terminal, and fits its new element.
        await tab.evaluate(() => window.views.main!.view.mount(document.getElementById("second")!));
        await settled();
        const focused = await tab.evaluate(() => document.getElementById("second")!.contains(document.activeElement));
        expect("moving to another element", [await sent(), focused], ["", true]);
        await tab.keyboard.type("x");
        expect("typing after the move", await sent(), "x");
        const second = await fit();
        await resize(second);

        // A view without onFit resizes its terminal itself, and a reset view looks as a new one does. A view made with
        // autoFocus takes focus from the one that had it.
        await write("\x1b[1mhello\r\n");
        await make("fresh", "fresh", false, true);
        expect(
            "making a view with autoFocus",
            [
                await sent(),
                await tab.evaluate(() => document.getElementById("fresh")!.contains(document.activeElement)),
            ],
            ["\x1b[O", true],
        );
        await settled();
        await write(size, "fresh");
        expect("the grid a view fits itself", await sent("fresh"), `\x1b[${second[1]};${second[0]}R`);
        await tab.click("#other");
        await tab.evaluate(() => window.views.main!.view.reset());
        await write(`\x1b[6n${size}`);
        expect("the cursor and grid after the reset", await sent(), `\x1b[1;1R\x1b[${second[1]};${second[0]}R`);
        await tab.click("#second");
        await paste("one\ntwo");
        await tab.click("#other");
        expect("focusing and pasting after the reset clears their modes", await sent(), "one\rtwo");
        await settled();
        expect("a reset view's picture is a new view's", await looksFresh(), true);

        // Thrush's dark theme, given to a view, draws what the system's dark appearance does, in all 16 ANSI colors.
        const ansi = Array.from({ length: 16 }, (_, index) => `\x1b[38;5;${index}m██`).join("");
        await write(ansi);
        await write(ansi, "fresh");
        await tab.emulateMedia({ colorScheme: "dark" });
        await tab.evaluate(() => (window.views.main!.view.theme = window.TerminalTheme.dark));
        await settled();
        expect("a view with Thrush's dark theme", await looksFresh(), true);
        await tab.evaluate(() => {
            window.views.main!.view.theme = undefined;
            window.views.fresh!.view.reset();
        });
        await tab.emulateMedia({ colorScheme: "light" });

        // History scrolls on the page's scroller, and a view away from the latest keeps the reader's place through
        // output.
        const rows = second[1];
        await tab.evaluate(() => window.views.main!.view.reset());
        await write(`\x1b[?25l${lines(1, rows * 3)}`);
        await write(`\x1b[?25l${lines(1, rows)}`, "fresh");
        expect("a view at the latest as its output fills history", await atLatest(), true);
        await scroll(0);
        expect("a view scrolled to the top of its history", await looksFresh(), true);
        await write(`\r\n${lines(rows * 3 + 1, rows * 4)}`);
        await settled();
        expect("a view away from the latest as output arrives", await looksFresh(), true);
        await tab.click("#second");
        await tab.keyboard.type("x");
        expect("typing in a view away from the latest", [await sent(), await atLatest()], ["x", true]);
        // A scroll that stops within half a row of the latest goes on to it with the view's own scroll, and the view
        // follows output again.
        await scroll(-3);
        await write(`\r\n${lines(rows * 4 + 1, rows * 5)}`);
        expect("a view scrolled to just short of the latest as output arrives", await atLatest(), true);

        // An app's own keys reach the program as typed ones do, under the modes it set, which fixed bytes wouldn't
        // follow. They take the view to the latest and leave focus where it was.
        await tab.evaluate(() => document.getElementById("other")!.focus({ preventScroll: true }));
        await scroll(0);
        const sendKeys = (...events: Parameters<TerminalView["sendKey"]>[0][]) =>
            tab.evaluate((events) => {
                try {
                    for (const event of events) window.views.main!.view.sendKey(event);
                } catch (error) {
                    return String(error);
                }
                return document.activeElement!.id;
            }, events);
        await write("\x1b[?1h");
        const cursorKeys = [
            await sendKeys({ key: "ArrowUp" }, { key: "c", ctrlKey: true }, { key: "é" }),
            await sent(),
            await atLatest(),
        ];
        await write("\x1b[?1l\x1b[>1u");
        const kittyKeys = [await sendKeys({ key: "Escape" }, { key: "Esc" }), await sent()];
        await write("\x1b[<u");
        await tab.evaluate(() => window.views.main!.view.focus());
        expect("an app's keys under application cursor keys", cursorKeys, ["other", "\x1bOA\x03é", true]);
        expect("an app's keys under the kitty protocol", kittyKeys, [
            "TypeError: Esc isn't a key the view sends.",
            "\x1b[27u",
        ]);

        // A person selects with the mouse, a word with a double click, and copies with ⌘C or the menu.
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
        /** Whether the main view sent `step` one or more times, and nothing else, since `sent` last asked. */
        const steps = async (step: string) => {
            const text = await sent();
            return text.length > 0 && !text.replaceAll(step, "");
        };
        /**
         * Swipes a finger down the main view from the third cell, first along its row and then by 3.5 rows over 96 ms,
         * and touches there again once the view sends after the lift. Returns whether the view cancelled each touch
         * event, then what it sent during the swipe, after it and after the second touch.
         */
        const swipe = () =>
            tab.evaluate(
                async ([x, y, row]) => {
                    const canvas = document.querySelector("#second canvas")!;
                    const { sent } = window.views.main!;
                    // WebKit builds touches, and the lists a touch event takes, only with the document's older methods.
                    const older = document as Document & {
                        createTouch?: (...args: [Window, EventTarget, number, number, number, number, number]) => Touch;
                        createTouchList?: (...touches: Touch[]) => TouchList;
                    };
                    const list = (...touches: Touch[]) => (older.createTouchList?.(...touches) ?? touches) as Touch[];
                    const touch = (type: string, y: number, time: number, along = 0) => {
                        const point =
                            older.createTouch?.(window, canvas, 0, x + along, y, x + along, y) ??
                            new Touch({ identifier: 0, target: canvas, clientX: x + along, clientY: y });
                        const touches = type === "touchend" ? list() : list(point);
                        const init = { touches, changedTouches: list(point), cancelable: true, bubbles: true };
                        // The view takes a swipe's speed from its events' times. A made event's time is when it was
                        // made, so the check gives each the finger's time, and the speed doesn't depend on frames.
                        const event = Object.defineProperty(new TouchEvent(type, init), "timeStamp", { value: time });
                        return !canvas.dispatchEvent(event);
                    };
                    /**
                     * What the view sends next. A glide at the swipe's speed passes a row well within 100 ms, so this
                     * gives up at the first frame after that, however long frames take.
                     */
                    const sends = async () => {
                        const until = performance.now() + 100;
                        while (!sent.length && (await new Promise<number>(requestAnimationFrame)) < until);
                        return sent.splice(0).join("");
                    };
                    const lift = performance.now();
                    const cancelled = [touch("touchstart", y, lift - 96), touch("touchmove", y, lift - 96, 4)];
                    for (let step = 1; step <= 6; step++) {
                        cancelled.push(touch("touchmove", y + (row * 7 * step) / 12, lift - 96 + step * 16));
                    }
                    cancelled.push(touch("touchend", y + (row * 7) / 2, lift));
                    const swiped = sent.splice(0).join("");
                    const glided = await sends();
                    const time = performance.now();
                    cancelled.push(touch("touchstart", y, time), touch("touchend", y, time));
                    return [cancelled, swiped, glided, await sends()] as const;
                },
                [...at(0.5, 2.5), (bottom - top) / 2] as const,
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
        // The browser builds its menu from what's under the pointer once the menu's event is done. Over a link it's the
        // link's menu, whose Copy copies the link's address.
        await tab.evaluate(() => {
            window.menus = [];
            document.addEventListener("contextmenu", (event) => {
                const textarea = document.querySelector("#second textarea") as HTMLTextAreaElement;
                const { value, selectionStart, selectionEnd } = textarea;
                const under = document.elementFromPoint(event.clientX, event.clientY);
                window.menus.push(
                    event.defaultPrevented
                        ? null
                        : under === textarea
                          ? value.slice(selectionStart, selectionEnd)
                          : under instanceof HTMLAnchorElement
                            ? under.href
                            : "",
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
        await tab.mouse.click(...at(1.5, 2.5), { button: "right" });
        expect("the menu's Copy", await tab.evaluate(() => window.menus.splice(0)), ["world"]);
        // Once the browser has built the menu, the text leaves the textarea, so nothing sends it to the program.
        await settled();
        const kept = await tab.evaluate(
            () => (document.querySelector("#second textarea") as HTMLTextAreaElement).value,
        );
        expect("the textarea after the menu, and ⌘C", [kept, await copied()], ["", "world"]);
        await tab.keyboard.type("x");
        expect("typing lets go of the selection", [await sent(), await copied()], ["x", ""]);

        // The link under the pointer engages while ⌘ is held, and the pointing hand shows it. Output that moves the rows
        // under the resting pointer engages the link that's under it then.
        const pointer = () => tab.evaluate(() => (document.querySelector("#second > div") as HTMLElement).style.cursor);
        await tab.mouse.move(...at(1.5, 10.5));
        await tab.keyboard.down("Meta");
        const engaged = [await pointer()];
        for (const edit of ["\x1b[L", "\x1b[M"]) {
            await write(`\x1b7\x1b[H${edit}\x1b8`);
            await settled();
            engaged.push(await pointer());
        }
        await tab.keyboard.up("Meta");
        expect(
            "holding ⌘ over a link as output moves it away and back, then letting go",
            [...engaged, await pointer()],
            ["pointer", "text", "pointer", "text"],
        );

        // A web link under the mouse is a link of the page's over its cells, so the browser shows where it goes and
        // offers its menu, and it follows output under the pointer. A click opens it only with ⌘, once, on release
        // over it, and a middle click opens it too.
        const [link, changed] = ["https://example.com/a", "https://example.com/b"];
        /** The address of the page's link at each point, or "" where there's none. */
        const links = (...points: (readonly [number, number])[]) =>
            tab.evaluate(
                (points) =>
                    points.map(([x, y]) => {
                        const under = document.elementFromPoint(x, y);
                        return under instanceof HTMLAnchorElement ? under.href : "";
                    }),
                points,
            );
        const around = [at(1.25, 4.25), at(1.75, 24.75), at(1.5, 3.5), at(1.5, 25.5), at(0.75, 10.5), at(2.25, 10.5)];
        expect("a link under the mouse", await links(...around), [link, link, "", "", "", ""]);
        await tab.mouse.move(...at(0.5, 2.5));
        expect("the mouse off a link", await links(at(1.5, 10.5)), [""]);
        await tab.mouse.move(...at(1.5, 10.5));
        await write(`\x1b7\x1b[2;5H${changed}\x1b8`);
        await settled();
        expect("output changing the link under the mouse", await links(at(1.5, 10.5)), [changed]);
        await tab.evaluate(() => {
            window.opens = [];
            for (const type of ["click", "auxclick"] as const) {
                document.addEventListener(type, (event) => {
                    if (!(event.target instanceof HTMLAnchorElement) || event.button === 2) return;
                    window.opens.push(event.defaultPrevented ? "" : event.target.href);
                    event.preventDefault();
                });
            }
        });
        const opens = () => tab.evaluate(() => window.opens.splice(0));
        await tab.mouse.click(...at(1.5, 10.5));
        await tab.keyboard.down("Meta");
        await tab.mouse.click(...at(1.5, 10.5));
        await tab.mouse.dblclick(...at(1.5, 10.5));
        await tab.mouse.down();
        await tab.mouse.move(...at(0.5, 2.5), { steps: 4 });
        await tab.mouse.up();
        await tab.keyboard.up("Meta");
        await tab.mouse.click(...at(1.5, 10.5), { button: "middle" });
        expect(
            "clicking a link, then ⌘-clicking, double-clicking and dragging off it, then middle-clicking",
            await opens(),
            ["", changed, changed, "", changed],
        );
        await tab.mouse.click(...at(1.5, 10.5), { button: "right" });
        await tab.keyboard.type("x");
        expect(
            "the menu over a link, then typing",
            [await tab.evaluate(() => window.menus.splice(0)), await sent()],
            [[changed], "x"],
        );

        // A wheel scrolls history without the program, and lets go of the link it moves from under the pointer.
        const ended = tab.evaluate(
            () =>
                new Promise((done) =>
                    document.querySelector("#second > div > div")!.addEventListener("scrollend", done, { once: true }),
                ),
        );
        await tab.keyboard.down("Meta");
        const held = await pointer();
        await tab.mouse.wheel(0, -200);
        await ended;
        await settled();
        expect("a wheel on the screen", [await sent(), (await above()) > 0], ["", true]);
        expect("a wheel over a link while ⌘ is held", [held, await pointer()], ["pointer", "text"]);
        await tab.keyboard.up("Meta");
        await tab.keyboard.type("x");
        expect("typing after the wheel", [await sent(), await atLatest()], ["x", true]);

        // A composition goes to the latest as typing does, shows at the cursor as it's composed, and goes to the
        // program once it's done.
        await scroll(0);
        const composed = await tab.evaluate(() => {
            const textarea = document.querySelector("#second textarea") as HTMLTextAreaElement;
            textarea.dispatchEvent(new CompositionEvent("compositionstart"));
            textarea.value = "にほん";
            textarea.dispatchEvent(new InputEvent("input", { data: "にほん", isComposing: true }));
            const box = textarea.getBoundingClientRect();
            const shown = [textarea.style.opacity, box.left, box.top];
            textarea.value = "日本";
            textarea.dispatchEvent(new CompositionEvent("compositionend", { data: "日本" }));
            return [...shown, textarea.style.opacity];
        });
        expect(
            "composing while scrolled up",
            [...composed, await sent(), await atLatest()],
            ["1", left, bottom, "0", "日本", true],
        );
        // Without a program that takes scrolling, a swipe is the page's, so the view cancels none of its touches and
        // sends nothing.
        expect("swiping on the screen", await swipe(), [Array(11).fill(false), "", "", ""]);

        // A program that reports the mouse takes a press, the menu's and a wheel's, so the browser shows no menu and
        // the page's scroller stays put. The view takes the program's modes as it draws.
        await write("\x1b[?1000h\x1b[?1006h");
        await settled();
        await tab.mouse.click(...at(0.5, 2.5));
        await tab.mouse.click(...at(0.5, 2.5), { button: "right" });
        expect(
            "clicking and right-clicking under mode 1000",
            [await sent(), await tab.evaluate(() => window.menus.splice(0))],
            ["\x1b[<0;3;1M\x1b[<0;3;1m\x1b[<2;3;1M\x1b[<2;3;1m", [null]],
        );
        // A swipe goes there too once it moves across rows, and glides on once the finger lifts. A touch during the
        // glide stops it without clicking.
        const [cancelled, swiped, glided, after] = await swipe();
        expect(
            "swiping, then touching during the glide, under mode 1000",
            [cancelled, swiped, glided.length > 0 && !glided.replaceAll("\x1b[<64;3;1M", ""), after, await above()],
            [[false, false, ...Array(7).fill(true), false, true], "\x1b[<64;3;1M".repeat(3), true, "", 0],
        );
        await tab.mouse.wheel(0, -100);
        await settled();
        expect("a wheel under mode 1000", [await steps("\x1b[<64;3;1M"), await above()], [true, 0]);
        await tab.mouse.click(...at(1.5, 10.5), { button: "middle" });
        expect(
            "middle-clicking a link under mode 1000",
            [await sent(), await opens()],
            ["\x1b[<1;11;2M\x1b[<1;11;2m", [""]],
        );
        await write("\x1b[?1000l\x1b[?1006l");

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
                const view = new window.TerminalView({ element: document.getElementById("first")!, onInput() {} });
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
                element: document.getElementById("first")!,
                onInput() {},
                onFit(columns, rows) {
                    grid = [columns, rows];
                    view.resize(columns, rows);
                },
            });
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

        // The theme fills the room a classic scroll bar keeps beside the canvas, so the page never shows through.
        // Chromium keeps that room for a scroll bar the page styles, and WebKit on a Mac floats its own over the view.
        const classic = await browser.newPage({ deviceScaleFactor: 2 });
        await load(classic);
        await classic.evaluate(async () => {
            // The page's policy refuses a style element, as a strict app's would, so the page constructs its sheet.
            const sheet = new CSSStyleSheet();
            sheet.replaceSync("#first * { scrollbar-width: auto } #first ::-webkit-scrollbar { width: 15px }");
            document.adoptedStyleSheets.push(sheet);
            new window.TerminalView({ element: document.getElementById("first")!, onInput() {}, blinksCursor: false });
            await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
        });
        const onPage = async (background: string) => {
            await classic.evaluate((background) => (document.body.style.background = background), background);
            return classic.locator("#first").screenshot();
        };
        expect("a view on pages of two colors", (await onPage("red")).equals(await onPage("blue")), true);
        await classic.close();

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
                element: document.getElementById("first")!,
                onInput: (bytes) => sent.push(decoder.decode(bytes)),
                blinksCursor: false,
            });
            window.views.main = { view, sent, fits: [] };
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

        // On a touch screen, the key row floats at the bottom of the page while the view has focus, and the grid fits
        // above it. Its keys type into the view without taking focus, and its modifier arms for the next key, until
        // it's used or focus leaves. Where the row would leave the grid no line, it stays away. With no keyboard
        // rising, as here, the row shows a moment after focus. It puts nothing inline that a strict policy refuses.
        const touch = await browser.newPage({
            deviceScaleFactor: 2,
            hasTouch: true,
            viewport: { width: 640, height: 420 },
        });
        await load(touch);
        /** Makes the main view in #first, in place of any before it. */
        const touchView = (showsKeyRow?: boolean) =>
            touch.evaluate((showsKeyRow) => {
                window.views.main?.view.dispose();
                const decoder = new TextDecoder();
                const record = { sent: [] as string[], fits: [] as [number, number][] };
                const view = new window.TerminalView({
                    element: document.getElementById("first")!,
                    onInput: (bytes) => record.sent.push(decoder.decode(bytes)),
                    onFit: (columns, rows) => record.fits.push([columns, rows]),
                    showsKeyRow,
                });
                window.views.main = { view, ...record };
            }, showsKeyRow);
        await touchView();
        const touchFit = async () => {
            await touch.waitForFunction(() => window.views.main!.fits.length > 0);
            return touch.evaluate(() => window.views.main!.fits.splice(0).at(-1)!);
        };
        const touched = (name: string) => touch.getByRole("button", { name, exact: true }).tap();
        /** What the view sent since the last time this asked, and whether its modifier is armed. */
        const typed = async () => [
            await touch.evaluate(() => window.views.main!.sent.splice(0).join("")),
            (await touch.locator("[aria-pressed=true]").count()) > 0,
        ];
        const grid = await touchFit();
        await touch.touchscreen.tap(100, 100);
        await touch.getByRole("button", { name: "Esc" }).waitFor();
        const raised = await touchFit();
        expect("the grid above the key row", [raised[0], raised[1] < grid[1]], [grid[0], true]);
        await touched("Esc");
        await touched("Up arrow");
        await touched("Control");
        await touch.keyboard.insertText("c");
        const tapped = [await typed()];
        await touched("Control");
        await touched("Option");
        tapped.push(await typed());
        await touch.keyboard.insertText("f");
        tapped.push(await typed());
        expect("tapping the key row", tapped, [
            ["\x1b\x1b[A\x03", false],
            ["", true],
            ["\x1bf", false],
        ]);
        await touch.setViewportSize({ width: 640, height: 50 });
        const away = [await touchFit(), await touch.getByRole("button", { name: "Esc" }).isVisible()];
        expect("a key row with no room for the grid", away, [grid, false]);
        await touch.setViewportSize({ width: 640, height: 420 });
        await touch.getByRole("button", { name: "Esc" }).waitFor();
        await touchFit();
        await touched("Control");
        await touch.focus("#other");
        expect("the key row once focus leaves", [await typed(), await touchFit()], [["", false], grid]);
        expect("what a strict policy refuses", await touch.evaluate(() => window.refused), []);

        // A tap on a web link opens it, once, without the program, and leaves the keyboard as it was, unless the
        // program tracks taps.
        /** A point in the link's third cell, where the cursor is, from the view's corner. */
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
        const tapLink = async () => {
            await touch.locator("#first").tap({ position: onLink });
            return touch.evaluate(() => [
                window.views.main!.sent.splice(0).join(""),
                window.opens.splice(0),
                document.activeElement === document.querySelector("#first textarea"),
            ]);
        };
        const taps = [await tapLink()];
        await touch.locator("#first").tap({ position: { x: onLink.x, y: onLink.y + 40 } });
        await touch.getByRole("button", { name: "Esc" }).waitFor();
        taps.push(await tapLink(), await tapLink());
        await touch.evaluate(() => window.views.main!.view.write(new TextEncoder().encode("\x1b[?1000h\x1b[?1006h")));
        taps.push(await tapLink());
        expect("tapping a link, then twice with focus, then under mode 1000", taps, [
            ["", ["https://example.com/a"], false],
            ["", ["https://example.com/a"], true],
            ["", ["https://example.com/a"], true],
            ["\x1b[<0;3;1M\x1b[<0;3;1m", [], true],
        ]);

        // Without its key row, the view fits the grid above the keyboard itself. A visual viewport shorter than the
        // page stands in for a keyboard that rose.
        await touch.evaluate(() => {
            Object.defineProperty(visualViewport, "height", { value: 300 });
            visualViewport!.dispatchEvent(new Event("resize"));
        });
        const aboveRow = await touchFit();
        await touchView(false);
        const bare: unknown[] = [await touchFit()];
        await touch.locator("#first").tap({ position: { x: 100, y: 100 } });
        const aboveKeyboard = await touchFit();
        bare.push([aboveRow[1]! < aboveKeyboard[1]!, aboveKeyboard[1]! < grid[1]!]);
        bare.push(await touch.getByRole("button", { name: "Esc" }).count());
        expect("the grid above a keyboard without the key row", bare, [grid, [true, true], 0]);

        // A browser that pans the page to keep the cursor above a keyboard leaves the grid the rows a person sees,
        // from the visual viewport's top, with the cursor's textarea on its cell.
        const panned = await touch.evaluate(() => {
            const canvas = document.querySelector("#first canvas")!,
                textarea = document.querySelector("#first textarea")!,
                cursor = () => textarea.getBoundingClientRect().top - canvas.getBoundingClientRect().top,
                before = cursor();
            Object.defineProperty(visualViewport, "offsetTop", { value: 60 });
            visualViewport!.dispatchEvent(new Event("scroll"));
            return [window.views.main!.fits.splice(0), canvas.getBoundingClientRect().top, cursor() - before];
        });
        expect("the grid in a page the browser panned", panned, [[], 60, 0]);
        await touch.close();

        // A view sets up WebGL as it first draws, so one disposed before that makes no context. One whose context is
        // lost as it's made, as a busy GPU can leave it, waits for the browser to restore the context, then draws
        // what a view made with one draws.
        const lost = await browser.newPage({ deviceScaleFactor: 2 });
        await lost.addInitScript(() => {
            const getContext = HTMLCanvasElement.prototype.getContext;
            let heard: () => void;
            window.contextLost = new Promise((done) => (heard = done));
            HTMLCanvasElement.prototype.getContext = function (this: HTMLCanvasElement, id: string, options?: unknown) {
                const context = getContext.call(this, id, options);
                if (context instanceof WebGL2RenderingContext && window.lose === undefined) {
                    // A context the browser itself lost as it made it, as a busy GPU can, has no extension, and the
                    // browser restores it on its own.
                    window.lose = context.getExtension("WEBGL_lose_context");
                    // The browser takes the view's leave to restore it once the lost event's dispatch has finished.
                    this.addEventListener("webglcontextlost", () => setTimeout(heard));
                    window.lose?.loseContext();
                }
                return context;
            } as typeof getContext;
        });
        await load(lost);
        const madeNone = await lost.evaluate(() => {
            const view = new window.TerminalView({ element: document.getElementById("second")!, onInput() {} });
            view.write(new TextEncoder().encode("hello"));
            view.dispose();
            return window.lose !== undefined;
        });
        expect("whether a view disposed before it draws made a WebGL context", madeNone, false);
        const made = await lost.evaluate(async () => {
            const text = new TextEncoder().encode("\x1b[?25lhello");
            try {
                for (const id of ["second", "fresh"]) {
                    new window.TerminalView({ element: document.getElementById(id)!, onInput() {} }).write(text);
                }
            } catch (error) {
                return String(error);
            }
            /** Whether `event` happens within 5 seconds. */
            const within = (event: Promise<void>) =>
                Promise.race([event.then(() => true), new Promise<boolean>((done) => setTimeout(done, 5_000, false))]);
            if (!(await within(window.contextLost))) return "never lost";
            const canvas = document.querySelector("#second canvas")!;
            const restored = new Promise<void>((done) => canvas.addEventListener("webglcontextrestored", () => done()));
            window.lose?.restoreContext();
            if (!(await within(restored))) return "never restored";
            await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            return "made";
        });
        const looksMade = (await lost.locator("#second").screenshot()).equals(
            await lost.locator("#fresh").screenshot(),
        );
        expect("a view made while WebGL is lost, once it's restored", [made, looksMade], ["made", true]);
        await lost.close();

        // A disposed view shrinks its canvas to a pixel before it loses the context, since WebKit keeps a lost
        // context's drawing buffer until it collects the canvas. A view made after 20 others are disposed draws what
        // the first did.
        const many = await browser.newPage({ deviceScaleFactor: 2 });
        await load(many);
        const show = () =>
            many.evaluate(async () => {
                await document.fonts.ready;
                window.last = new window.TerminalView({ element: document.getElementById("second")!, onInput() {} });
                window.last.write(new TextEncoder().encode("\x1b[?25lhello"));
                await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
            });
        await show();
        const shown = await many.locator("#second").screenshot();
        const sizes = new Set<string>();
        for (let index = 0; index < 20; index++) {
            const size = await many.evaluate(() => {
                const canvas = document.querySelector<HTMLCanvasElement>("#second canvas")!;
                window.last.dispose();
                return `${canvas.width}×${canvas.height}`;
            });
            sizes.add(size);
            await show();
        }
        const drawsFirst = (await many.locator("#second").screenshot()).equals(shown);
        expect("disposed views' canvases, and a view made after them", [[...sizes], drawsFirst], [["1×1"], true]);
        await many.close();

        if (browser.browserType().name() === "chromium") {
            // Chromium draws at 2× whatever scale a page emulates, and a view fits the grid it fits at 2×.
            const scaled = await browser.newPage({ deviceScaleFactor: 3 });
            await load(scaled);
            const fits = await scaled.evaluate(
                () =>
                    new Promise((done) => {
                        new window.TerminalView({
                            element: document.getElementById("first")!,
                            onInput() {},
                            onFit: (columns, rows) => done([columns, rows]),
                        });
                    }),
            );
            expect("the grid in a page whose scale isn't its device pixels'", fits, first);
            await scaled.close();
        }
    } catch (error) {
        found.stop(error);
    } finally {
        await tab.close();
    }
    return found.finish();
}
