// Checks the package's TerminalClient in a page against its TerminalServer, which keeps a real bash, as a page and a
// server use them. A client whose socket drops resumes the same shell, with a spinner on the cursor while it waits, and
// keeps as many rows of history as the server says. Another page with the same ID takes the shell over, and a click in
// the page that lost it takes it back. A program's copy reaches the clipboard. Each client opens the path and query its page gives, as an app's own route.
// test/package.ts checks the rest of the server, and the protocol's state tests check every branch.

import type { Server, ServerWebSocket } from "bun";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Browser, Page } from "playwright-core";
import { TerminalServer, type TerminalServerOptions } from "../../out/package/core.js";
import type { TerminalClient, TerminalClientStatus, TerminalView } from "../../src/index.ts";
import { Findings } from "./failures.ts";

declare global {
    interface Window {
        TerminalClient: typeof TerminalClient;
        client: TerminalClient;
        /** The view that shows the page's client. */
        view: TerminalView;
        /** Each command the page's client heard start, and each status it heard one end with. */
        commands: (string | number)[];
    }
}

type Data = { url: string; id: string; attachment?: ReturnType<TerminalServer["attach"]> };

/** Each shell's input and output so far, its PTY's rows, and whether it has ended, by ID. */
const shells = new Map<string, { input: string; output: string; rows: number; ended: boolean }>();
/** The socket each shell's page opened last, by ID. */
const sockets = new Map<string, ServerWebSocket<Data>>();
/** What the server sends while the checks hold it, in order. */
let held: (() => void)[] | undefined;
const home = mkdtempSync(join(tmpdir(), "thrush-client-"));

const options: TerminalServerOptions = {
    pty(terminal) {
        const record = { input: "", output: "", rows: terminal.rows, ended: false };
        shells.set(terminal.id ?? "", record);
        const [output, input] = [new TextDecoder(), new TextDecoder()];
        const pty = Bun.spawn(["/bin/bash", "--noprofile", "--norc"], {
            cwd: home,
            env: { PATH: "/usr/bin:/bin", HOME: home, TERM: "xterm-256color", BASH_SILENCE_DEPRECATION_WARNING: "1" },
            terminal: {
                cols: terminal.columns,
                rows: terminal.rows,
                data(_, bytes) {
                    record.output += output.decode(bytes, { stream: true });
                    terminal.write(bytes);
                },
            },
        });
        pty.exited.then(() => {
            record.ended = true;
            terminal.close();
        });
        return {
            write(bytes) {
                record.input += input.decode(bytes, { stream: true });
                pty.terminal!.write(bytes);
            },
            resize(columns, rows) {
                record.rows = rows;
                pty.terminal!.resize(columns, rows);
            },
            close: () => pty.terminal!.close(),
        };
    },
};
const server = new TerminalServer(options);

/**
 * Opens the protocol's socket for a client's request. Like an app's token, the query the page gave must reach the
 * server along with the client's own.
 */
export function upgrade(request: Request, server: Server<Data>) {
    const url = new URL(request.url);
    if (url.searchParams.get("token") !== "checks") return new Response(null, { status: 403 });
    const id = url.searchParams.get("id") ?? "";
    const data = { url: request.url, id };
    return server.upgrade(request, { data }) ? undefined : new Response(null, { status: 400 });
}

export const websocket = {
    data: {} as Data,
    open(ws: ServerWebSocket<Data>) {
        sockets.set(ws.data.id, ws);
        const send = (data: string | Uint8Array) => {
            if (!held) return void ws.send(data);
            // A held ready says the server keeps 5 rows of history, in place of its own.
            const copy = typeof data === "string" ? data.replace(/"history":\d+/, `"history":5`) : new Uint8Array(data);
            held.push(() => ws.send(copy));
        };
        ws.data.attachment = server.attach(
            {
                send,
                close: (code, reason) => ws.close(code, reason),
                getBufferedAmount: () => ws.getBufferedAmount(),
            },
            ws.data.url,
        );
    },
    message(ws: ServerWebSocket<Data>, message: string | Uint8Array) {
        ws.data.attachment?.message(message);
    },
    close(ws: ServerWebSocket<Data>) {
        ws.data.attachment?.close();
    },
};

/** Ends every shell, once every browser's checks are done. */
export async function stopShells() {
    await server.dispose();
    rmSync(home, { recursive: true, force: true });
}

/** Runs the checks in pages of `browser` that `server` serves, and returns those that failed. */
export async function checkClient(browser: Browser, server: URL): Promise<Findings> {
    const found = new Findings();
    const expect = (what: string, actual: unknown, expected: unknown) => found.expect(what, actual, expected);
    const id = `bash-${browser.browserType().name()}`;
    const shell = () => shells.get(id) ?? { input: "", output: "", rows: 0, ended: false };
    const until = async (what: string, condition: () => boolean) => {
        for (let wait = 0; !condition(); wait += 50) {
            if (wait > 10_000) throw new Error(`${what} didn't happen`);
            await Bun.sleep(50);
        }
    };
    const status = (tab: Page, status: TerminalClientStatus) =>
        tab.waitForFunction((status) => window.client.status === status, status, { timeout: 10_000 });
    const tabs: Page[] = [];
    /** Opens a page with a client on the shell, and focuses its view. */
    const open = async () => {
        const tab = await browser.newPage();
        found.listen(tab);
        tabs.push(tab);
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalClient);
        await tab.evaluate((id) => {
            window.commands = [];
            window.client = new window.TerminalClient({
                url: "/terminal?token=checks",
                id,
                onCommandStart: () => window.commands.push("start"),
                onCommandEnd: (status) => window.commands.push(status ?? "none"),
                onTitle: (title) => window.commands.push(`title ${title}`),
            });
            const element = document.getElementById("first")!;
            window.view = new window.TerminalView({ element, client: window.client, cursorBlinks: false });
        }, id);
        await tab.click("#first");
        return tab;
    };
    /**
     * Drops the page's socket and holds what the server sends to the next, so the page waits under its spinner, and the
     * ready it holds says the server keeps 5 rows of history. Returns the spinner's label and whether it's the font's
     * size, centered on the cursor's cell, then lets the server go.
     */
    const reconnect = async (tab: Page) => {
        const dropped = sockets.get(id)!;
        held = [];
        try {
            dropped.terminate();
            await until("A new socket", () => sockets.get(id) !== dropped);
            const spinner = await tab.waitForSelector("svg[role=status]", { timeout: 10_000 });
            // The spinner turns about its center, so its box finds the center and its style its side.
            const [box, cell] = [(await spinner.boundingBox())!, (await tab.locator("#first textarea").boundingBox())!];
            const [x, y] = [box.x + box.width / 2 - cell.x, box.y + box.height / 2 - cell.y];
            const side = await spinner.evaluate((spinner) => {
                const { width, height } = getComputedStyle(spinner);
                return width === height ? parseFloat(width) : NaN;
            });
            // The textarea is a pixel wide, so a digit in its font gives the cell's width.
            const [size, width] = await tab.$eval("#first textarea", (textarea) => {
                const { font, fontSize } = getComputedStyle(textarea),
                    context = document.createElement("canvas").getContext("2d")!;
                context.font = font;
                return [parseFloat(fontSize), context.measureText("0").width];
            });
            return [
                await spinner.getAttribute("aria-label"),
                side === size && Math.abs(x - width! / 2) < 0.5 && Math.abs(y - cell.height / 2) < 0.5,
            ];
        } finally {
            held?.forEach((send) => send());
            held = undefined;
        }
    };
    /** Types a sum into the shell in a page, and waits for the shell to print its answer. */
    const sum = async (tab: Page, a: number, b: number) => {
        await tab.keyboard.type(`echo $((${a}*${b}))`);
        await tab.keyboard.press("Enter");
        await until(`The shell answering ${a}*${b}`, () => shell().output.includes(`\r\n${a * b}\r\n`));
    };

    try {
        const first = await open();
        await status(first, "connected");
        const started = shell();
        await sum(first, 6, 7);

        // A newer server may send a control this page doesn't know, which it passes over.
        sockets.get(id)!.send(JSON.stringify({ type: "program", name: "bash" }));
        await sum(first, 5, 7);

        // The shell marks a command that ends with 3, then starts another that runs on.
        await first.keyboard.type(String.raw`printf '\e]133;A\a\e]133;C\a\e]133;D;3\a\e]133;A\a\e]133;C\a'`);
        await first.keyboard.press("Enter");
        await first.waitForFunction(() => window.commands.length >= 3, null, { timeout: 10_000 });

        // The socket drops, and the client resumes the same shell, where typing reaches it. A spinner covers the
        // cursor while it waits, and goes once it connects. The server says it keeps 5 rows of history, and the client
        // keeps as many.
        expect("the spinner while a dropped client resumes", await reconnect(first), ["Reconnecting", true]);
        await status(first, "connected");
        await first.waitForSelector("svg[role=status]", { state: "detached", timeout: 10_000 });
        await sum(first, 6, 8);
        expect("the shell a dropped client resumes", shell() === started, true);
        // The replay restores both commands' marks, which start and end neither again, and the running one ends live,
        // heard before the title the same output sets.
        await first.keyboard.type(String.raw`printf '\e]133;D\a\e]2;next\a'`);
        await first.keyboard.press("Enter");
        await first.waitForFunction(() => window.commands.length >= 5, null, { timeout: 10_000 });
        expect("the commands a resumed client hears", await first.evaluate(() => window.commands), [
            "start",
            3,
            "start",
            "none",
            "title next",
        ]);

        // Once the numbers end, the prompt sits on the screen's last row, the rest of the screen holds the newest
        // numbers, and its 5 rows of history the 5 before them.
        await first.keyboard.type("seq 1001 1200");
        await first.keyboard.press("Enter");
        await first.waitForFunction(() => window.view.text(Infinity).split("\n").at(-2) === "1200", null, {
            timeout: 10_000,
        });
        const lines = await first.evaluate(() => window.view.text(Infinity).split("\n"));
        const oldest = 1201 - (shell().rows - 1 + 5);
        expect(
            "the oldest number a client keeps with 5 rows of history, and the one before it",
            [lines.includes(`${oldest}`), lines.includes(`${oldest - 1}`)],
            [true, false],
        );

        // A second page with the same ID takes the shell over, and a click in the first takes it back.
        const second = await open();
        await status(second, "connected");
        await status(first, "disconnected");
        await sum(second, 6, 9);
        await first.click("#first");
        await status(first, "connected");
        await status(second, "disconnected");
        await sum(first, 7, 7);
        expect("the shell after a takeover and back", shell() === started, true);

        // A program's copy reaches the clipboard, at once where the browser lets it and otherwise with the next key, so
        // a ⌘V pastes it back. This Chromium refuses the page the clipboard, so there the ⌘V writes it first.
        await first.keyboard.type(String.raw`printf '\e]52;c;%s\a' "$(printf yanked | base64)"; echo copied`);
        await first.keyboard.press("Enter");
        await first.waitForFunction(() => window.view.text(Infinity).split("\n").includes("copied"), null, {
            timeout: 10_000,
        });
        const typed = shell().input.length;
        await first.keyboard.press("Meta+V");
        await until("The shell taking the program's copy, pasted", () => shell().input.slice(typed) === "yanked");
        await first.keyboard.press("Control+U");

        // A click on the line typed at a prompt that marks its end walks the shell's cursor to the character under it.
        await first.keyboard.type(String.raw`PS1='$ \[\e]133;B\a\]'`);
        await first.keyboard.press("Enter");
        await first.keyboard.type("echo abcdef");
        await first.waitForFunction(() => window.view.text(Infinity).split("\n").includes("$ echo abcdef"), null, {
            timeout: 10_000,
        });
        await first.evaluate(() => new Promise(requestAnimationFrame));
        // The textarea sits on the cursor's cell, after the f, and a digit in its font gives the cell's width.
        const cursor = (await first.locator("#first textarea").boundingBox())!;
        const advance = await first.$eval("#first textarea", (textarea) => {
            const context = document.createElement("canvas").getContext("2d")!;
            context.font = getComputedStyle(textarea).font;
            return context.measureText("0").width;
        });
        await first.mouse.click(cursor.x - 4.5 * advance, cursor.y + cursor.height / 2);
        await first.keyboard.type("X");
        await first.keyboard.press("Enter");
        await until("The shell printing the line a click moved its cursor in", () =>
            shell().output.includes("\r\naXbcdef\r\n"),
        );

        // An app that keeps only the view closes its client through it, after disposing it too.
        await first.evaluate(() => {
            window.view.dispose();
            window.view.client.close();
        });
        await until("The shell ending", () => shell().ended);
    } catch (error) {
        found.stop(error);
    } finally {
        for (const tab of tabs) await tab.close();
    }
    return found.finish();
}
