// Checks the package's TerminalClient in a page, against its TerminalServer, which keeps a real bash, as a page and a
// server use them, and with an app's own PTY. Each client of the server opens the path and query its page gives, as an
// app's own route. test/package.ts checks the rest of the server, and the protocol's state tests check every branch.

import type { Server, ServerWebSocket } from "bun";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Browser, Page } from "playwright-core";
import { TerminalServer, type TerminalServerOptions } from "../../out/package/core.js";
import type { PTY, TerminalClientStatus } from "../../src/index.ts";
import { Findings } from "./failures.ts";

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
export const checkClient = (browser: Browser, server: URL): Promise<Findings> =>
    Findings.of(async (found) => {
        await keepsAShell(found, browser, server);
        await runsPrograms(found, await found.open(browser, server));
    });

/** A page's client on a shell the server keeps, which has 10 seconds to do what the checks wait for. */
class Tab {
    constructor(
        readonly page: Page,
        readonly id: string,
    ) {
        page.setDefaultTimeout(10_000);
    }

    /** Shows the client in #first, and focuses its view. */
    async show() {
        await this.page.evaluate((id) => {
            window.show({
                name: "main",
                element: document.getElementById("first")!,
                url: "/terminal?token=checks",
                id,
            });
        }, this.id);
        await this.page.click("#first");
        return this;
    }

    /** Waits until the client has `status`. */
    status = (status: TerminalClientStatus) =>
        this.page.waitForFunction((status) => window.views.main!.view.client.status === status, status);

    /** Waits until the app has heard `count` things. */
    told = (count: number) => this.page.waitForFunction((count) => window.views.main!.told.length >= count, count);

    /** Waits until the app hears the shell set `title`. */
    titled = (title: string) =>
        this.page.waitForFunction(
            (title) => window.views.main!.told.some(([what, said]) => what === "title" && said === title),
            title,
        );

    /** Types a line into the shell, and Return. */
    async enter(line: string) {
        await this.page.keyboard.type(line);
        await this.page.keyboard.press("Enter");
    }

    /** Has the shell print a sum, and waits for its answer. */
    async sum(a: number, b: number) {
        await this.enter(`echo $((${a}*${b}))`);
        await until(`The shell answering ${a}*${b}`, () => shells.get(this.id)!.output.includes(`\r\n${a * b}\r\n`));
    }

    /** Where the cursor's cell is, its size and the font's. */
    cell = () =>
        this.page.$eval("#first textarea", (textarea) => {
            // The textarea sits on the cell but is a pixel wide, so a digit in its font gives the cell's width.
            const { font, fontSize } = getComputedStyle(textarea);
            const context = document.createElement("canvas").getContext("2d")!;
            context.font = font;
            const { x, y, height } = textarea.getBoundingClientRect();
            return { x, y, width: context.measureText("0").width, height, fontSize: parseFloat(fontSize) };
        });
}

/** Waits up to 10 seconds for something the server sees. */
async function until(what: string, condition: () => boolean) {
    for (let wait = 0; !condition(); wait += 50) {
        if (wait > 10_000) throw new Error(`${what} didn't happen`);
        await Bun.sleep(50);
    }
}

/**
 * A client whose socket drops resumes the same shell, with a spinner on the cursor while it waits, and keeps as many
 * rows of history as the server says. Another page with the same ID takes the shell over, and a click in the page that
 * lost it takes it back. A program's copy reaches the clipboard.
 */
async function keepsAShell(found: Findings, browser: Browser, server: URL) {
    const id = `bash-${browser.browserType().name()}`;
    const open = async () => new Tab(await found.open(browser, server), id).show();
    const first = await open();
    await first.status("connected");
    const shell = shells.get(id)!;
    await first.sum(6, 7);

    // A newer server may send a control this page doesn't know, which it passes over.
    sockets.get(id)!.send(JSON.stringify({ type: "program", name: "bash" }));
    await first.sum(5, 7);

    // The shell marks a command that prints a line and ends with 3, then starts another that runs on.
    await first.enter(String.raw`printf '\e]133;A\a\n\e]133;C\aone\n\e]133;D;3\a\e]133;A\a\n\e]133;C\a'`);
    await first.told(3);

    // The socket drops, and the client resumes the same shell, where typing reaches it. A spinner covers the cursor
    // while it waits, and goes once it connects. The server says it keeps 5 rows of history, and the client keeps as
    // many.
    found.expect("the spinner while a dropped client resumes", await reconnect(first), ["Reconnecting", true]);
    await first.status("connected");
    await first.page.waitForSelector("svg[role=status]", { state: "detached" });
    await first.sum(6, 8);
    found.expect("the shell a dropped client resumes", shells.get(id) === shell, true);
    // The replay restores both commands, which the client reads as a live one does.
    const [ended, running] = await first.page.evaluate(() => window.views.main!.view.client.commands(2));
    found.expect(
        "the commands a resumed client reads",
        [ended?.output, ended?.status, ended?.isRunning, running?.status ?? "none", running?.isRunning],
        ["one", 3, false, "none", true],
    );
    // The replay restores both commands' marks, which start and end neither again, and the running one ends live, heard
    // before the title the same output sets.
    await first.enter(String.raw`printf '\e]133;D\a\e]2;next\a'`);
    await first.told(5);
    found.expect("the commands a resumed client hears", await first.page.evaluate(() => window.views.main!.told), [
        ["command"],
        ["ended", 3],
        ["command"],
        ["ended", "none"],
        ["title", "next"],
    ]);

    // Once the numbers end, the view scrolls through the 5 rows of history the client keeps above the screen.
    await first.enter(String.raw`seq 1001 1200; printf '\e]2;counted\a'`);
    await first.titled("counted");
    const history = await first.page.$eval("#first textarea", async (textarea) => {
        await window.settle();
        const scroller = document.querySelector("#first > div > div")!;
        return Math.round(scroller.scrollTop / textarea.getBoundingClientRect().height);
    });
    found.expect("the rows of history a client keeps with 5", history, 5);

    // A second page with the same ID takes the shell over, and a click in the first takes it back.
    const second = await open();
    await second.status("connected");
    await first.status("disconnected");
    await second.sum(6, 9);
    await first.page.click("#first");
    await first.status("connected");
    await second.status("disconnected");
    await first.sum(7, 7);
    found.expect("the shell after a takeover and back", shells.get(id) === shell, true);

    // A program's copy reaches the clipboard, at once where the browser lets it and otherwise with the next key, so a
    // ⌘V pastes it back. This Chromium refuses the page the clipboard, so there the ⌘V writes it first.
    await first.enter(String.raw`printf '\e]52;c;%s\a\e]2;copied\a' "$(printf yanked | base64)"`);
    await first.titled("copied");
    const typed = shell.input.length;
    await first.page.keyboard.press("Meta+V");
    await until("The shell taking the program's copy, pasted", () => shell.input.slice(typed) === "yanked");
    await first.page.keyboard.press("Control+U");

    // A click on the line typed at a prompt that marks its end walks the shell's cursor to the character under it.
    await first.enter(String.raw`PS1='$ \[\e]133;B\a\e]2;typing\a\]'`);
    await first.titled("typing");
    await first.page.evaluate(() => window.settle());
    const prompt = await first.cell();
    await first.page.keyboard.type("echo abcdef");
    // The cursor waits after the f, 11 cells past the prompt, once the shell echoes the line.
    await first.page.waitForFunction(
        ({ x, width }) => document.querySelector("#first textarea")!.getBoundingClientRect().x > x + 10.5 * width,
        prompt,
    );
    const { x, y, width, height } = await first.cell();
    await first.page.mouse.click(x - 4.5 * width, y + height / 2);
    await first.enter("X");
    await until("The shell printing the line a click moved its cursor in", () =>
        shell.output.includes("\r\naXbcdef\r\n"),
    );

    // An app's text waits while no view shows the client, and once a new one does, reaches the shell as typed, though
    // the program turned bracketed paste on. The prompt stops setting a title, so the app hears the program's.
    await first.enter(String.raw`PS1='$ '; printf '\e[?2004h\e]2;pasting\a'`);
    await first.titled("pasting");
    const before = shell.input.length;
    await first.page.evaluate(() => {
        const shown = window.views.main!;
        const { client } = shown.view;
        shown.view.dispose();
        client.send("echo $((8*8))\r");
        Object.assign(shown, { view: new window.TerminalView({ element: shown.element, client }) });
    });
    await until("The shell running the app's text", () => shell.output.includes("\r\n64\r\n"));
    found.expect("the app's text the shell hears", shell.input.slice(before), "echo $((8*8))\r");

    // An app that keeps only the view closes its client through it, after disposing it too.
    await first.page.evaluate(() => window.views.main!.close());
    await until("The shell ending", () => shell.ended);
}

/**
 * Drops the page's socket and holds what the server sends to the next, so the page waits under its spinner, and the
 * ready it holds says the server keeps 5 rows of history. Returns the spinner's label and whether it's the font's size,
 * centered on the cursor's cell, then lets the server go.
 */
async function reconnect(tab: Tab) {
    const dropped = sockets.get(tab.id)!;
    held = [];
    try {
        dropped.terminate();
        await until("A new socket", () => sockets.get(tab.id) !== dropped);
        const spinner = await tab.page.waitForSelector("svg[role=status]");
        // The spinner turns about its center, so its box finds the center and its style its side.
        const [box, cell] = [(await spinner.boundingBox())!, await tab.cell()];
        const sides = await spinner.evaluate((spinner) => {
            const { width, height } = getComputedStyle(spinner);
            return [parseFloat(width), parseFloat(height)];
        });
        const [x, y] = [box.x + box.width / 2 - cell.x, box.y + box.height / 2 - cell.y];
        return [
            await spinner.getAttribute("aria-label"),
            sides.every((side) => side === cell.fontSize) &&
                Math.abs(x - cell.width / 2) < 0.5 &&
                Math.abs(y - cell.height / 2) < 0.5,
        ];
    } finally {
        held?.forEach((send) => send());
        held = undefined;
    }
}

/** A client of an app's own PTY opens it, hears its program, asks it for grids, types its command and closes it. */
async function runsPrograms(found: Findings, page: Page) {
    // An app hears each write once the task ends, as a native app does. So the write's reply goes first, and a bell
    // that writes again is heard after the rest of the write that rang. A callback that throws reports its error, and
    // the app still hears the rest. What a program writes before its PTY opens, such as a shell's first prompt, is heard
    // once it opens, with the reply on the grid it opened at.
    found.expect(
        "a program's first output, and writing from a callback",
        await page.evaluate(async () => {
            const heard: string[] = [];
            const report = (event: ErrorEvent) => {
                heard.push(`threw ${(event.error as Error).message}`);
                event.preventDefault();
            };
            addEventListener("error", report);
            const shown = window.show({
                pty: async (program) => {
                    program.write(new TextEncoder().encode("\x07\x1b]9;First\x07\x1b[999;999H\x1b[6n"));
                    await new Promise((done) => setTimeout(done, 50));
                    heard.push("opened");
                    return { write: (bytes) => heard.push(new TextDecoder().decode(bytes)) };
                },
                onBell: () => {
                    heard.push("bell");
                    shown.write("\x1b]9;Second\x07plain");
                    throw new Error("from the bell");
                },
                onNotification: ({ body }) => heard.push(body),
            });
            await window.until(() => heard.length >= 6);
            removeEventListener("error", report);
            shown.close();
            const grid = `\x1b[${shown.program!.rows};${shown.program!.columns}R`;
            return heard.map((said) => (said === grid ? "its grid" : said));
        }),
        ["opened", "its grid", "bell", "threw from the bell", "First", "Second"],
    );
    // A program that comes back with a screen, as a restored shell does, reports the grid it had before the output it
    // printed there, so its repaint of a command's output lands where it meant, and then the grid it takes. The client asks the PTY for a grid
    // at once, and for the newest once the program has drawn for it.
    found.expect(
        "a restored program's grid, then asking for the newest once it draws",
        await page.evaluate(async () => {
            const shown = window.show({
                style: { height: "120px" },
                pty: (program) => {
                    const { columns, rows } = program;
                    program.resize(12, 6);
                    const output = "KEEP\r\nabcdefghijklm\r\x1b[A\x1b[2KREPAINT";
                    program.write(new TextEncoder().encode(`\x1b]133;A\x07$ \r\n\x1b]133;C\x07${output}`));
                    program.resize(columns, rows);
                },
            });
            const { element, view, fits } = shown;
            await window.until(() => view.client.status === "connected");
            const text = view.client.commands(1)[0]?.output;
            fits.splice(0);
            /** Widens the element, and returns how many grids the client has asked for. */
            const widen = async (width: string) => {
                element.style.width = width;
                await window.settle();
                return fits.length;
            };
            const counts = [await widen("360px")];
            await widen("480px");
            shown.program!.resize(...fits[0]!);
            shown.write(" ");
            await window.until(() => fits.length > 1, 1000);
            counts.push(fits.length);
            const { columns, rows } = shown.program!;
            shown.close();
            return [text, counts, [fits[0]![0] < fits[1]![0], [columns, rows].join() === fits[0]!.join()]];
        }),
        ["KEEP\nREPAINT\nm", [1, 2], [true, true]],
    );
    // A program that exits closes the client, which needn't close its PTY back. The shell waited at its next prompt,
    // which a closed client no longer says it does. Its screen read a line for each row, without the first prompt,
    // which fitting the view's short grid pushed into history.
    found.expect(
        "a program that exits",
        await page.evaluate(async () => {
            const statuses: string[] = [];
            const shown = window.show({
                pty: (program) => {
                    const output = "\x1b]133;A\x07$ \r\n\x1b]133;C\x07bye\r\n\x1b]133;D;0\x07\x1b]133;A\x07$ ";
                    program.write(new TextEncoder().encode(output));
                },
                onStatus: (status) => statuses.push(status),
            });
            await window.until(() => shown.view.client.isAtPrompt, 1000);
            const waited = shown.view.client.isAtPrompt;
            const screen = shown.view.client.screenText();
            shown.program!.close();
            await window.until(() => shown.view.client.status === "closed");
            const text = shown.view.client.commands(1)[0]?.output;
            shown.close();
            return [statuses, text, shown.told, [waited, shown.view.client.isAtPrompt], screen];
        }),
        [["connected", "closed"], "bye", [["command"], ["ended", 0]], [true, false], "bye\n$\n"],
    );
    // A PTY whose close fails, at once or in a promise it returns, tells the page, since the program ends anyway.
    found.expect(
        "a PTY whose close fails",
        await page.evaluate(async () => {
            const heard: string[] = [];
            const report = (event: ErrorEvent) => {
                heard.push((event.error as Error).message);
                event.preventDefault();
            };
            addEventListener("error", report);
            const fails = [
                () => {
                    throw new Error("threw");
                },
                () => Promise.reject(new Error("rejected")),
            ];
            for (const close of fails) {
                const shown = window.show({ pty: () => ({ close }) });
                await window.until(() => shown.view.client.status === "connected");
                shown.close();
            }
            await new Promise((done) => setTimeout(done, 10));
            removeEventListener("error", report);
            return heard;
        }),
        ["threw", "rejected"],
    );
    // A client's command goes at its shell's first prompt, with Return and before a key typed while it waited, as the
    // line editor turns on bracketed paste or draws a marked prompt, and after 2 s at a shell that shows neither. A PTY
    // that opens late, at the view's first size, takes it once, with the key after it.
    found.expect(
        "a client's command at a marked prompt, with bracketed paste, at neither, and in a late PTY",
        await page.evaluate(() => {
            const run = async (prompt: string, late = false) => {
                let open = () => {};
                const opened = new Promise<Partial<PTY>>((done) => (open = () => done({})));
                const shown = window.show({
                    command: "cat",
                    style: { height: "0px" },
                    pty: late ? () => opened : undefined,
                });
                const { element, view, sent } = shown;
                if (late) await new Promise((done) => setTimeout(done, 100));
                const sizeless = shown.program === undefined;
                element.style.height = "64px";
                await window.until(() => shown.program !== undefined && (late || view.client.status === "connected"));
                view.sendKey({ key: "x" });
                shown.write(prompt);
                open();
                const start = performance.now();
                await window.until(() => sent.join("").includes("x"));
                const waited = performance.now() - start > 1000;
                shown.close();
                return [sent.join(""), waited, sizeless];
            };
            return Promise.all([run("\x1b]133;A\x07$ "), run("\x1b[?2004h$ "), run("$ "), run("\x1b[?2004h$ ", true)]);
        }),
        [
            ["cat\rx", false, true],
            ["cat\rx", false, true],
            ["cat\rx", true, true],
            ["cat\rx", false, true],
        ],
    );
}
