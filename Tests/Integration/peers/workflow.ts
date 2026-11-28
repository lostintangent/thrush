// Plays a recording to a WebSocket client at its recorded grid and checks every input, reply and resize
// the client sends. Run directly, it plays the shell, Vim and Codex recordings to the integration client.
import assert from "node:assert/strict";
import type { ServerWebSocket } from "bun";
import { setTimeout as delay } from "node:timers/promises";

const recordings = { shell: "shell-workflow", vim: "vim-resume", codex: "codex-session" } as const;
type Grid = { columns: number; rows: number };
type Event = {
    name: string; offsetMicroseconds: number; bytes?: string; input?: string; reply?: string;
    replyOffsetMicroseconds?: number; resize?: Grid; checkpoint?: unknown;
    lifecycle?: { type: "ready" | "detach"; resumed?: boolean; clientId: string };
};
type Recording = Grid & { events: Event[] };
type Socket = ServerWebSocket<{ id: string; grid: Grid; run?: Run }>;
type Message = { kind: "stdin"; bytes: Buffer } | { kind: "resize"; grid: Grid } | { kind: "detach" | "resume" };
type Completion = { clientId: string; attachments: number };
const sameGrid = (a: Grid, b: Grid) => a.columns === b.columns && a.rows === b.rows;
const gridLabel = (g: Grid) => g.columns + "×" + g.rows;
const validGrid = (g: Grid) => Number.isSafeInteger(g.columns) && Number.isSafeInteger(g.rows)
    && g.columns >= 2 && g.rows >= 1;
// A client that owes input and sends nothing for this long has missed it.
const stallSeconds = 15;

const controlNames: Record<number, string> = {
    0x00: "NUL", 0x07: "BEL", 0x08: "BS", 0x09: "HT", 0x0a: "LF", 0x0b: "VT", 0x0c: "FF", 0x0d: "CR",
    0x0e: "SO", 0x0f: "SI", 0x18: "CAN", 0x1a: "SUB", 0x1b: "ESC", 0x7f: "DEL",
};
const hex = (value: number) => "0x" + value.toString(16).toUpperCase();
const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });

/** Decoded characters, or the single bytes that don't begin a valid UTF-8 sequence. */
function* units(bytes: Uint8Array): Generator<string | number> {
    for (let i = 0; i < bytes.length;) {
        const length = bytes[i] < 0xc0 ? 1 : bytes[i] < 0xe0 ? 2 : bytes[i] < 0xf0 ? 3 : 4;
        try { yield utf8.decode(bytes.subarray(i, i + length)); i += length; }
        catch { yield bytes[i++]; }
    }
}

/** Reads bytes the way recording failures do, such as `ESC[?1;2c`, `ESCOA` or `a CR b`. */
export function printable(bytes: Uint8Array): string {
    if (!bytes.length) return "none";
    const tokens: string[] = [];
    let token = "", state: "text" | "escape" | "control" | "string" | "stringEscape" = "text";
    const finish = () => { if (token) tokens.push(token); token = ""; state = "text"; };
    for (const unit of units(bytes)) {
        const code = typeof unit === "string" ? unit.codePointAt(0)! : undefined;
        const byte = code !== undefined && code < 0x80 ? code : undefined;
        const name = typeof unit === "number" ? hex(unit)
            : byte !== undefined ? controlNames[byte] ?? (byte < 0x20 ? hex(byte) : unit)
            : code! < 0xa0 ? "U+" + hex(code!).slice(2) : unit;
        switch (state) {
        case "escape":
            token += name;
            // SS3, as in `ESCOA`, takes one final byte the way a control sequence does.
            if (byte === 0x5b || byte === 0x4f) state = "control";
            else if (byte !== undefined && "]P_^X".includes(unit as string)) state = "string";
            else if (byte === undefined || byte < 0x20 || byte > 0x2f) finish();
            break;
        case "control":
            if (byte === 0x1b) { finish(); token = "ESC"; state = "escape"; break; }
            token += byte !== undefined && byte < 0x20 ? " " + name + " " : name;
            if (byte !== undefined && (byte >= 0x40 && byte <= 0x7e || byte === 0x18 || byte === 0x1a)) finish();
            break;
        case "string": case "stringEscape":
            if (byte === 0x07 || (state === "stringEscape" && byte === 0x5c)) { token += byte === 0x07 ? " BEL" : "\\"; finish(); }
            else if (byte === 0x1b) { token += " ESC"; state = "stringEscape"; }
            else { token += name; state = "string"; }
            break;
        case "text":
            if (byte === 0x1b) { finish(); token = "ESC"; state = "escape"; }
            else if (typeof unit === "number" || (byte !== undefined && (byte < 0x20 || byte === 0x7f))) { finish(); tokens.push(name); }
            else token += name;
        }
    }
    finish();
    return tokens.join(" ");
}

const describe = (message: Message, offset = 0) => message.kind === "stdin"
    ? "stdin " + printable(message.bytes.subarray(offset, offset + 32)) + (message.bytes.length - offset > 32 ? " …" : "")
    : message.kind === "resize" ? "resize to " + gridLabel(message.grid) : message.kind;

// Socket frames are ordered. A host may split one semantic input over many binary
// frames, or deliver multiple keyboard/reply writes together. Controls cannot cut a byte sequence.
class Inbox {
    private queue: Message[] = [];
    private offset = 0;
    private bytes = 0;
    private wake?: () => void;
    private stopped = false;

    push(message: Message) {
        if (this.stopped) return;
        if (message.kind === "stdin") {
            if (!message.bytes.length) return;
            this.bytes += message.bytes.length;
        }
        if (this.bytes > 64 * 1024 || this.queue.length >= 1024) throw Error("Too much input ahead of the recording");
        this.queue.push(message);
        this.wake?.();
    }
    stop() { this.stopped = true; this.wake?.(); }
    /** What the client sent next, if anything is unread. */
    get next() { return this.queue.length ? describe(this.queue[0], this.offset) : undefined; }

    private async head(): Promise<Message> {
        while (!this.stopped && !this.queue.length) {
            let timer: ReturnType<typeof setTimeout> | undefined;
            const arrived = await new Promise<boolean>(resolve => {
                this.wake = () => resolve(true);
                timer = setTimeout(resolve, stallSeconds * 1000, false);
            });
            clearTimeout(timer);
            this.wake = undefined;
            if (!arrived) throw Error("no input for " + stallSeconds + " seconds");
        }
        if (this.stopped) throw Error("Attachment closed");
        return this.queue[0];
    }
    async byte(): Promise<number> {
        const message = await this.head();
        if (message.kind !== "stdin") throw Error(describe(message));
        const byte = message.bytes[this.offset++];
        this.bytes--;
        if (this.offset === message.bytes.length) { this.offset = 0; this.queue.shift(); }
        return byte;
    }
    /** Up to `count` unread stdin bytes, without consuming them. */
    peek(count: number) {
        const bytes: number[] = [];
        let offset = this.offset;
        for (const message of this.queue) {
            if (message.kind !== "stdin") break;
            bytes.push(...message.bytes.subarray(offset, offset + count - bytes.length));
            offset = 0;
        }
        return Buffer.from(bytes);
    }
    async control(kind: "resize" | "detach" | "resume") {
        let message: Message;
        try { message = await this.head(); }
        catch (error) { throw Error("expected " + kind + ", got " + (error as Error).message); }
        if (message.kind !== kind) throw Error("expected " + kind + ", got " + describe(message, this.offset));
        this.queue.shift();
        return message;
    }
}

/** Consumes the recorded input or reply, failing with both sides as soon as the client's bytes differ. */
async function match(kind: "input" | "reply", expected: Buffer, inbox: Inbox) {
    const mismatch = (got: string) => Error("expected " + kind + " " + printable(expected) + ", got " + got);
    for (let i = 0; i < expected.length; i++) {
        let actual: number;
        try { actual = await inbox.byte(); }
        catch (error) {
            const instead = (error as Error).message;
            throw mismatch(i ? printable(expected.subarray(0, i)) + " then " + instead : instead);
        }
        if (actual !== expected[i]) {
            const rest = inbox.peek(expected.length - i - 1);
            throw mismatch(printable(Buffer.concat([expected.subarray(0, i), Buffer.of(actual), rest])));
        }
    }
}

class Run {
    readonly inbox = new Inbox();
    private abort = new AbortController();
    private expiry?: ReturnType<typeof setTimeout>;
    private socket?: Socket;
    private phase: "attached" | "expectDetach" | "orphan" | "done" | "closed" = "attached";
    private attachments = 1;
    private at = "initial attachment";
    private grid: Grid;

    constructor(private fixture: Recording, socket: Socket, private finish: (result: Completion | Error) => void) {
        this.grid = socket.data.grid;
        this.socket = socket;
        socket.data.run = this;
    }
    start() {
        this.sendReady(false);
        void this.play().catch(error => this.fail(error));
    }
    resume(socket: Socket) {
        if ((this.phase !== "orphan" && this.phase !== "expectDetach") || !sameGrid(this.grid, socket.data.grid))
            throw Error("Expected an explicitly detached workflow at " + gridLabel(this.grid));
        if (this.phase === "expectDetach") {
            // URLSession cancellation can reach the peer after its replacement socket's
            // upgrade. Displace the old owner only at the recorded detach boundary.
            const displaced = this.socket;
            this.socket = undefined;
            this.inbox.push({ kind: "detach" });
            displaced?.close(4000, "replaced");
        }
        clearTimeout(this.expiry);
        this.socket = socket;
        socket.data.run = this;
        this.attachments++;
        this.phase = "attached";
        this.inbox.push({ kind: "resume" });
    }
    message(socket: Socket, data: string | Buffer) {
        if (socket !== this.socket || this.phase === "closed") return;
        if (typeof data === "string") {
            const control = JSON.parse(data);
            if (control?.type === "close") {
                if (this.phase !== "done") throw Error("Explicit close before the final checkpoint");
                this.phase = "closed";
                this.inbox.stop();
                socket.close(1000);
                this.finish({ clientId: socket.data.id, attachments: this.attachments });
                return;
            }
            const grid = { columns: control?.cols, rows: control?.rows };
            if (control?.type !== "resize" || !validGrid(grid)) throw Error("expected a resize or close control, got " + data);
            this.inbox.push({ kind: "resize", grid });
        } else {
            this.inbox.push({ kind: "stdin", bytes: Buffer.from(data) });
        }
        if (this.phase === "done" && this.inbox.next)
            throw Error("expected nothing after the final checkpoint, got " + this.inbox.next);
    }
    disconnect(socket: Socket) {
        if (this.socket !== socket || this.phase === "closed") return;
        this.socket = undefined;
        if (this.phase !== "expectDetach") { this.fail(Error("Unexpected detach")); return; }
        this.phase = "orphan";
        this.inbox.push({ kind: "detach" });
        this.expiry = setTimeout(() => this.fail(Error("30-second reattach window expired")), 30_000);
    }
    fail(cause: unknown) {
        if (this.phase === "closed") return;
        const error = Error(this.at + ": " + (cause instanceof Error ? cause.message : String(cause)));
        this.phase = "closed";
        this.abort.abort();
        clearTimeout(this.expiry);
        this.inbox.stop();
        this.socket?.close(1002, "Workflow mismatch (see peer log)");
        this.finish(error);
    }
    private sendReady(resumed: boolean) {
        if (!this.socket || this.socket.sendText(JSON.stringify({ type: "ready", resumed })) === 0)
            throw Error("Could not send ready control");
    }
    private async play() {
        const events = this.fixture.events;
        let origin = performance.now() - events[0].offsetMicroseconds / 1000;
        for (const event of events) {
            this.at = event.name;
            const sync = (offset = event.offsetMicroseconds) => { origin = performance.now() - offset / 1000; };
            if (event.lifecycle?.type === "detach") {
                this.phase = "expectDetach";
                console.log("Workflow waiting for detach and reattach with the same client ID");
                await this.inbox.control("detach");
                sync();
            } else if (event.lifecycle?.type === "ready") {
                await this.inbox.control("resume");
                this.sendReady(true);
                sync();
            }
            if (event.resize) {
                const message = await this.inbox.control("resize");
                if (message.kind !== "resize" || !sameGrid(message.grid, event.resize))
                    throw Error("expected resize to " + gridLabel(event.resize) + ", got " + describe(message));
                this.grid = message.grid;
                const answer = JSON.stringify({ type: "resize", cols: this.grid.columns, rows: this.grid.rows });
                if (!this.socket || this.socket.sendText(answer) === 0) throw Error("Could not answer the resize");
                sync();
            }
            if (event.bytes) {
                const wait = origin + event.offsetMicroseconds / 1000 - performance.now();
                if (wait >= 1) await delay(wait, undefined, { signal: this.abort.signal });
                if (!this.socket || this.socket.sendBinary(Buffer.from(event.bytes, "base64")) === 0)
                    throw Error("Could not send output");
            }
            if (event.reply) {
                await match("reply", Buffer.from(event.reply, "base64"), this.inbox);
                sync(event.replyOffsetMicroseconds);
            }
            if (event.input) {
                await match("input", Buffer.from(event.input, "base64"), this.inbox);
                sync();
            }
            // Checkpoints without wire data observe already-painted output. Their offsets can
            // include time spent inspecting the screen. Keep inter-output timing and skip this idle.
            if (event.checkpoint && !event.bytes && !event.input) sync();
        }
        if (this.inbox.next) throw Error("expected nothing after the final checkpoint, got " + this.inbox.next);
        this.phase = "done";
        console.log("Workflow complete for " + this.socket?.data.id + ". Waiting for explicit close.");
    }
}

/** Start one fixture per attaching client ID, on a free loopback port. Completion requires explicit close after the last output. */
export async function serveWorkflow(workflow: string) {
    if (!Object.hasOwn(recordings, workflow)) throw Error("Expected shell, vim, or codex workflow");
    const name = recordings[workflow as keyof typeof recordings];
    const fixture: Recording = await Bun.file(new URL("../../Fixtures/recordings/" + name + ".json", import.meta.url)).json();
    const completed = Promise.withResolvers<Completion>();
    void completed.promise.catch(() => {}); // Each run also logs its failure to stderr.
    const runs = new Map<string, Run>();
    const server = Bun.serve({
        hostname: "127.0.0.1", port: 0,
        fetch(request, server) {
            const url = new URL(request.url);
            const query = url.searchParams;
            const id = query.get("clientId");
            const grid = { columns: Number(query.get("cols")), rows: Number(query.get("rows")) };
            if (url.pathname !== "/socket" || query.get("service") !== "terminal" || !id || !validGrid(grid))
                return new Response("Expected terminal attachment with clientId, cols and rows", { status: 400 });
            if (!runs.has(id) && !sameGrid(grid, fixture))
                return new Response("Start this workflow at " + gridLabel(fixture), { status: 400 });
            if (!server.upgrade(request, { data: { id, grid } })) return new Response("WebSocket required", { status: 426 });
        },
        websocket: {
            data: {} as Socket["data"],
            idleTimeout: 0,
            maxPayloadLength: 64 * 1024,
            open(socket) {
                const id = socket.data.id;
                const existing = runs.get(id);
                if (existing) {
                    try { existing.resume(socket); }
                    catch (error) { console.error(error); socket.close(1008, "Unexpected reattachment"); }
                    return;
                }
                const run = new Run(fixture, socket, result => {
                    runs.delete(id);
                    if (result instanceof Error) { console.error(name + " / " + id + ": " + result.message); completed.reject(result); }
                    else completed.resolve(result);
                });
                runs.set(id, run);
                try { run.start(); } catch (error) { run.fail(error); }
            },
            message(socket, data) {
                const run = socket.data.run;
                try { run?.message(socket, data); } catch (error) { run?.fail(error); }
            },
            close(socket) { socket.data.run?.disconnect(socket); },
        },
    });
    return { server, completed: completed.promise };
}

if (import.meta.main) {
    const client = process.argv[2];
    if (!client) throw Error("Usage: bun Tests/Integration/peers/workflow.ts PATH_TO_CLIENT");
    for (const [workflow, name] of Object.entries(recordings)) {
        const { server, completed } = await serveWorkflow(workflow);
        const child = Bun.spawn([client, "--workflow", name, server.url.origin], { stdout: "inherit", stderr: "inherit" });
        const deadline = Promise.withResolvers<never>();
        const timeout = setTimeout(() => deadline.reject(Error("Timed out playing the " + workflow + " workflow")), 90_000);
        try {
            const exchange = Promise.all([
                completed, child.exited.then(code => assert.equal(code, 0, "Apple client failed for " + workflow)),
            ]);
            const [result] = await Promise.race([exchange, deadline.promise]);
            assert.equal(result.attachments, workflow === "vim" ? 2 : 1);
        } finally {
            clearTimeout(timeout);
            child.kill();
            await server.stop(true);
        }
    }
}
