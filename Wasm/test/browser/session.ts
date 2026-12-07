// Checks the package's TerminalSession in a page against its TerminalHost, which keeps a real bash, as a page and a
// server use them. A session whose socket drops resumes the same shell, with a spinner on the cursor while it waits,
// another page with the same ID takes the shell over, and a click in the page that lost it takes it back. Each session opens the path and query its page gives, as
// an app's own route. test/package.ts checks the rest of the host, and the protocol's state tests check every branch.

import type { Server, ServerWebSocket } from "bun";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Browser, Page } from "playwright-core";
import { TerminalHost, type TerminalHostOptions } from "../../out/package/core.js";
import type { TerminalSession, TerminalSessionStatus, TerminalView } from "../../src/index.ts";
import { Findings } from "./failures.ts";

declare global {
    interface Window {
        TerminalSession: typeof TerminalSession;
        session: TerminalSession;
        /** The view that shows the page's session. */
        view: TerminalView;
    }
}

type Data = { url: string; id: string; attachment?: ReturnType<TerminalHost["attach"]> };

/** Each shell's input and output so far, and whether it has ended, by ID. */
const shells = new Map<string, { input: string; output: string; ended: boolean }>();
/** The socket each shell's page opened last, by ID. */
const sockets = new Map<string, ServerWebSocket<Data>>();
/** What the host sends while the checks hold it, in order. */
let held: (() => void)[] | undefined;
/** The rows of history each ready says while the checks set it, in place of the host's. */
let history: number | undefined;
const home = mkdtempSync(join(tmpdir(), "thrush-session-"));

const options: TerminalHostOptions = {
    spawn(terminal) {
        const record = { input: "", output: "", ended: false };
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
            resize: (columns, rows) => pty.terminal!.resize(columns, rows),
            close: () => pty.terminal!.close(),
        };
    },
};
const host = new TerminalHost(options);

/**
 * Opens the protocol's socket for a session's request. Like an app's token, the query the page gave must reach the
 * server along with the session's own.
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
            if (typeof data === "string" && history !== undefined)
                data = data.replace(/"history":\d+/, `"history":${history}`);
            if (!held) return void ws.send(data);
            const copy = typeof data === "string" ? data : new Uint8Array(data);
            held.push(() => ws.send(copy));
        };
        ws.data.attachment = host.attach(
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
    await host.dispose();
    rmSync(home, { recursive: true, force: true });
}

/** Runs the checks in pages of `browser` that `server` serves, and returns those that failed. */
export async function checkSession(browser: Browser, server: URL): Promise<Findings> {
    const found = new Findings();
    const expect = (what: string, actual: unknown, expected: unknown) => found.expect(what, actual, expected);
    const id = `bash-${browser.browserType().name()}`;
    const shell = () => shells.get(id) ?? { input: "", output: "", ended: false };
    const until = async (what: string, condition: () => boolean) => {
        for (let wait = 0; !condition(); wait += 50) {
            if (wait > 10_000) throw new Error(`${what} didn't happen`);
            await Bun.sleep(50);
        }
    };
    const status = (tab: Page, status: TerminalSessionStatus) =>
        tab.waitForFunction((status) => window.session.status === status, status, { timeout: 10_000 });
    const tabs: Page[] = [];
    /** Opens a page with a session on the shell, and focuses its view. */
    const open = async () => {
        const tab = await browser.newPage();
        found.listen(tab);
        tabs.push(tab);
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalSession);
        await tab.evaluate((id) => {
            window.session = new window.TerminalSession({ url: "/terminal?token=checks", id });
            const element = document.getElementById("first")!;
            window.view = new window.TerminalView({ element, session: window.session, blinksCursor: false });
        }, id);
        await tab.click("#first");
        return tab;
    };
    /**
     * Drops the page's socket and holds what the host sends to the next, so the page waits under its spinner. Returns
     * the spinner's label and whether it's the font's size, centered on the cursor's cell, then lets the host go.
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

        // The socket drops, and the session resumes the same shell, where typing reaches it. A spinner covers the
        // cursor while it waits, and goes once it connects.
        expect("the spinner while a dropped session resumes", await reconnect(first), ["Reconnecting", true]);
        await status(first, "connected");
        await first.waitForSelector("svg[role=status]", { state: "detached", timeout: 10_000 });
        await sum(first, 6, 8);
        expect("the shell a dropped session resumes", shell() === started, true);

        // A server that keeps 5 rows of history says so as the session resumes, and the session keeps as many.
        history = 5;
        await reconnect(first);
        await status(first, "connected");
        history = undefined;
        await first.keyboard.type("seq 1001 1200");
        await first.keyboard.press("Enter");
        await first.waitForFunction(() => window.view.text(Infinity).split("\n").includes("1200"), null, {
            timeout: 10_000,
        });
        const lines = await first.evaluate(() => window.view.text(Infinity).split("\n"));
        expect("the oldest of 200 lines a session keeps with 5 rows of history", lines.includes("1001"), false);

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

        // An app that keeps only the view closes its session through it, after disposing it too.
        await first.evaluate(() => {
            window.view.dispose();
            window.view.session?.close();
        });
        await until("The shell ending", () => shell().ended);
    } catch (error) {
        found.stop(error);
    } finally {
        for (const tab of tabs) await tab.close();
    }
    return found.finish();
}
