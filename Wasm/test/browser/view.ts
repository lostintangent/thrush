// Checks the package's TerminalView in a page as an app uses it. The view fits its element, sends the program what a
// person types, pastes and focuses, follows the theme, keeps focus as it moves to another element, and starts over
// when it's reset. The bytes each check expects come from the xterm and kitty keyboard protocols.

import type { Browser } from "playwright-core";
import type { TerminalView } from "../../src/web.ts";

declare global {
    interface Window {
        TerminalView: typeof TerminalView;
        /** The views the checks made, with the input each sent and the grids it fit, by name. */
        views: Record<string, { view: TerminalView; sent: string[]; fits: [number, number][] }>;
    }
}

/** Asks for the grid's size, as the cursor's position once it's moved as far as it goes. */
const size = "\x1b[999;999H\x1b[6n\x1b[H";

/** Runs the checks in a page of `browser` that `server` serves, and returns those that failed. */
export async function checkView(browser: Browser, server: URL): Promise<string[]> {
    const tab = await browser.newPage({ deviceScaleFactor: 2, colorScheme: "light" });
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
            const data = new DataTransfer();
            data.setData("text/plain", text);
            // Firefox drops the data a page gives a paste it makes, so the event carries it as its own.
            const event = new ClipboardEvent("paste", { bubbles: true, cancelable: true });
            Object.defineProperty(event, "clipboardData", { value: data });
            document.activeElement!.dispatchEvent(event);
        }, text);
    const theme = (background?: string) =>
        tab.evaluate((background) => {
            const colors = { foreground: "white", cursor: "white", cursorInk: "black" };
            const theme = { ...colors, ansi: Array(16).fill("gray"), selection: "blue", selectionInk: "white" };
            window.views.main!.view.theme = background ? { ...theme, background } : undefined;
        }, background);

    try {
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalView);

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
        const [reset, fresh] = [await tab.locator("#second").screenshot(), await tab.locator("#fresh").screenshot()];
        expect("a reset view's picture is a new view's", reset.equals(fresh), true);

        await tab.evaluate(() => window.views.fresh!.view.dispose());
        const disposed = await tab.evaluate(() => {
            try {
                window.views.fresh!.view.write(new Uint8Array(1));
            } catch (error) {
                return [document.getElementById("fresh")!.childElementCount, String(error)];
            }
        });
        expect("a disposed view", disposed, [0, "Error: This terminal view was disposed."]);
    } catch (error) {
        failures.push(String(error));
    } finally {
        await tab.close();
    }
    return failures;
}
