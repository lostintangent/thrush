// Checks the package's TerminalSession in a page against its TerminalHost, which keeps a real bash, as a page and a
// server use them. A session's state exists as it's made, so the view's first fit opens its socket before the view sets
// up WebGL and first draws. A session whose socket drops resumes, and another page takes its shell over. In each, a key
// pressed before the replay arrives waits for it, so the modes the replay restores, here Vim's application cursor keys,
// decide its bytes, and a spinner covers the cursor while the session waits. Then a click in the page that lost the
// shell takes it back, though a double click there only selects a word. A host that keeps one shell turns away a second
// session, which reports that the server is full until the first closes. A session with no ID has no shell to end
// before it shows, so closing it opens nothing. Each session opens the path and query its page gives, as an app's own
// route. test/package.ts checks the rest of the host, and the protocol's state tests check every branch.

import type { Server, ServerWebSocket } from "bun";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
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
        /**
         * What the page did, "socket" as it made a WebSocket, "context" as a view asked for WebGL and "draw" as a view
         * cleared its canvas to draw.
         */
        order: string[];
    }
}

type Data = { url: string; id: string; host: TerminalHost; attachment?: ReturnType<TerminalHost["attach"]> };

/** Each shell's input and output so far, and whether it has ended, by ID. */
const shells = new Map<string, { input: string; output: string; ended: boolean }>();
/** The socket each shell's page opened last, by ID. */
const sockets = new Map<string, ServerWebSocket<Data>>();
/** What the host sends while the checks hold it, in order. */
let held: (() => void)[] | undefined;
const home = mkdtempSync(join(tmpdir(), "thrush-session-"));

const options: TerminalHostOptions = {
    spawn({ columns, rows }, shell) {
        const record = { input: "", output: "", ended: false };
        shells.set(shell.id ?? "", record);
        const [output, input] = [new TextDecoder(), new TextDecoder()];
        const child = Bun.spawn(["/bin/bash", "--noprofile", "--norc"], {
            cwd: home,
            env: { PATH: "/usr/bin:/bin", HOME: home, TERM: "xterm-256color", BASH_SILENCE_DEPRECATION_WARNING: "1" },
            terminal: {
                cols: columns,
                rows,
                data(_, bytes) {
                    record.output += output.decode(bytes, { stream: true });
                    shell.output(bytes);
                },
            },
        });
        child.exited.then(() => {
            record.ended = true;
            shell.exit();
        });
        return {
            write(bytes) {
                record.input += input.decode(bytes, { stream: true });
                child.terminal!.write(bytes);
            },
            resize: ({ columns, rows }) => child.terminal!.resize(columns, rows),
            kill: () => {
                // A hang-up, since an interactive Bash ignores the default SIGTERM. Bash passes it on to its jobs.
                child.kill("SIGHUP");
                return child.exited;
            },
        };
    },
};
const host = new TerminalHost(options);
/** A host that keeps one shell, which sessions reach at `/full`. */
const full = new TerminalHost({ ...options, limit: 1 });

/**
 * Opens the protocol's socket for a session's request, on the host its path names. Like an app's token, the query
 * the page gave must reach the server along with the session's own.
 */
export function upgrade(request: Request, server: Server<Data>) {
    const url = new URL(request.url);
    if (url.searchParams.get("token") !== "checks") return new Response(null, { status: 403 });
    const id = url.searchParams.get("id") ?? "";
    const data = { url: request.url, id, host: url.pathname === "/full" ? full : host };
    return server.upgrade(request, { data }) ? undefined : new Response(null, { status: 400 });
}

export const websocket = {
    data: {} as Data,
    open(ws: ServerWebSocket<Data>) {
        sockets.set(ws.data.id, ws);
        const send = (data: string | Uint8Array) => {
            if (!held) return void ws.send(data);
            const copy = typeof data === "string" ? data : new Uint8Array(data);
            held.push(() => ws.send(copy));
        };
        ws.data.attachment = ws.data.host.attach(
            { send, close: (code, reason) => ws.close(code, reason), getBufferedAmount: () => ws.getBufferedAmount() },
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
    await Promise.all([host.dispose(), full.dispose()]);
    rmSync(home, { recursive: true, force: true });
}

/** Runs the checks in pages of `browser` that `server` serves, and returns those that failed. */
export async function checkSession(browser: Browser, server: URL): Promise<Findings> {
    const found = new Findings();
    const expect = (what: string, actual: unknown, expected: unknown) => found.expect(what, actual, expected);
    const id = `vim-${browser.browserType().name()}`;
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
    /** Opens a page with a session on a shell, Vim's unless named, at `url`, and focuses its view. */
    const open = async (shellID = id, url = "/terminal?token=checks") => {
        const tab = await browser.newPage();
        found.listen(tab);
        tabs.push(tab);
        await tab.goto(new URL("/view", server).href);
        await tab.waitForFunction(() => window.TerminalSession);
        await tab.evaluate(
            ({ id, url }) => {
                const order: string[] = (window.order = []);
                const { getContext } = HTMLCanvasElement.prototype;
                HTMLCanvasElement.prototype.getContext = function (
                    this: HTMLCanvasElement,
                    kind: string,
                    options?: unknown,
                ) {
                    if (kind === "webgl2") order.push("context");
                    return getContext.call(this, kind, options);
                } as typeof getContext;
                const { clear } = WebGL2RenderingContext.prototype;
                WebGL2RenderingContext.prototype.clear = function (mask) {
                    order.push("draw");
                    clear.call(this, mask);
                };
                window.WebSocket = class extends WebSocket {
                    constructor(url: string | URL) {
                        order.push("socket");
                        super(url);
                    }
                };
                window.session = new window.TerminalSession({ url, id });
                const element = document.getElementById("first")!;
                window.view = new window.TerminalView({ element, session: window.session, blinksCursor: false });
            },
            { id: shellID, url },
        );
        await tab.click("#first");
        return tab;
    };
    /** The cursor's cell in a page, where the view keeps its textarea. */
    const cursor = async (tab: Page) => (await tab.locator("#first textarea").boundingBox())!;
    /** What ⌘C copies in a page. */
    const copied = async (tab: Page) => {
        const copy = tab.evaluate(
            () =>
                new Promise<string>((done) =>
                    document.addEventListener("copy", (event) => done(event.clipboardData!.getData("text/plain")), {
                        once: true,
                    }),
                ),
        );
        await tab.keyboard.press("Meta+c");
        return copy;
    };
    /**
     * Holds what the host sends to the next socket a page opens for the shell, presses Up in that page, waits for the
     * spinner, then lets the host's ready and replay go. Returns the page, what the shell got, and the spinner's label
     * and whether it was the font's size, centered on the cursor's cell.
     */
    const pressBeforeReplay = async (connect: () => Promise<Page>) => {
        const last = sockets.get(id);
        held = [];
        try {
            const tab = await connect();
            await until("A new socket", () => sockets.get(id) !== last);
            const before = shell().input.length;
            await tab.keyboard.press("ArrowUp");
            const spinner = await tab.waitForSelector("svg[role=status]", { timeout: 10_000 });
            // The spinner turns about its center, so its box finds the center and its style its side.
            const [box, cell] = [(await spinner.boundingBox())!, await cursor(tab)];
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
            const label = await spinner.getAttribute("aria-label");
            const shown = [
                label,
                side === size && Math.abs(x - width / 2) < 0.5 && Math.abs(y - cell.height / 2) < 0.5,
            ];
            held.splice(0).forEach((send) => send());
            held = undefined;
            await status(tab, "connected");
            await tab.waitForSelector("svg[role=status]", { state: "detached", timeout: 10_000 });
            await until("Up reaching the shell", () => shell().input.length > before);
            return [tab, shell().input.slice(before), shown] as const;
        } finally {
            held?.forEach((send) => send());
            held = undefined;
        }
    };

    try {
        const first = await open();
        await status(first, "connected");
        expect("what a session's page does first", await first.evaluate(() => window.order.slice(0, 3)), [
            "socket",
            "context",
            "draw",
        ]);
        writeFileSync(join(home, "greeting.txt"), "hello world\n");
        await first.keyboard.type("vim -u NONE -i NONE -N greeting.txt");
        await first.keyboard.press("Enter");
        await until("Vim's application cursor keys", () => shell().output.includes("\x1b[?1h"));
        await until("Vim showing the file", () => shell().output.includes("hello"));
        const [, resumed, reconnecting] = await pressBeforeReplay(async () => {
            sockets.get(id)!.terminate();
            return first;
        });
        expect("Up while a dropped socket resumes", resumed.includes("\x1bOA"), true);
        expect("the spinner while a dropped socket resumes", reconnecting, ["Reconnecting", true]);

        // The second page's terminal is blank until the replay, so it would send Up in the normal cursor mode.
        const [second, taken, connecting] = await pressBeforeReplay(() => open());
        expect(
            "Up before the replay of a shell another page had",
            [taken.includes("\x1bOA"), taken.includes("\x1b[A")],
            [true, false],
        );
        expect("the spinner while a page takes a shell over", connecting, ["Connecting", true]);
        expect("the page that had it", await first.evaluate(() => window.session.status), "disconnected");

        // The page that had the shell still shows Vim, with its cursor on the first word.
        const taker = sockets.get(id);
        const { x, y, height } = await cursor(first);
        await first.mouse.dblclick(x + 2, y + height / 2);
        await Bun.sleep(1_000);
        expect(
            "double-clicking a word in the page that lost the shell",
            [await copied(first), sockets.get(id) === taker],
            ["hello", true],
        );
        await first.mouse.click(x + 2, y + height / 2);
        await status(first, "connected");
        await status(second, "disconnected");
        // An app that keeps only the view closes its session through it, after disposing it too.
        const closed = await first.evaluate(() => {
            window.view.dispose();
            window.view.session?.close();
            return window.view.session === window.session;
        });
        expect("the session of a disposed view", closed, true);
        await until("The shell ending", () => shell().ended);

        // A second session finds the one-shell host full. It keeps its spinner and connects once the first closes.
        const holder = await open(`${id}-holder`, "/full?token=checks");
        await status(holder, "connected");
        const turnedAway = await open(`${id}-turned-away`, "/full?token=checks");
        await status(turnedAway, "full");
        const spinner = await turnedAway.waitForSelector("svg[role=status]", { timeout: 10_000 });
        expect("the spinner while the server is full", await spinner.getAttribute("aria-label"), "Connecting");
        await holder.evaluate(() => window.session.close());
        await status(turnedAway, "connected");
        await turnedAway.evaluate(() => window.session.close());

        await first.evaluate(() => {
            window.session = new window.TerminalSession({ url: "/terminal?token=checks" });
            window.session.close();
        });
        await status(first, "closed");
        expect("closing a session with no ID", sockets.has(""), false);
    } catch (error) {
        found.stop(error);
    } finally {
        for (const tab of tabs) await tab.close();
    }
    return found.finish();
}
