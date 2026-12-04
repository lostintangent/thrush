// The server's end of the terminal protocol, which docs/protocol.md describes. A TerminalHost keeps the shells an app
// starts, each with a terminal for its replay, and attaches each socket the app accepts to the shell it asks for. The
// protocol's HostState decides what happens, the same state ThrushServer drives, in an instance of the module
// thrush/core carries. The driver here hands it each event and performs the actions it returns with the app's sockets
// and PTYs, a timer and each shell's terminal.

import { Terminal } from "./core.ts";
import { host as base64 } from "./module.js";
import { compile, start } from "./wasm.ts";

type Size = { columns: number; rows: number };

/** The PTY an app starts a shell's program in. */
type PTY = {
    write(bytes: Uint8Array): unknown;
    resize(size: Size): unknown;
    /** Ends the program, as closing its PTY does. The host waits for a promise it returns when it's disposed. */
    close(): unknown;
};

/**
 * A server's WebSocket, such as a Bun socket, one from `ws` or a crossws peer. The host reads how much it has queued,
 * so a client that falls behind skips output and catches up with a replay instead.
 */
type Socket = {
    send(data: Uint8Array | string): unknown;
    close(code: number, reason?: string): unknown;
    readonly bufferedAmount?: number;
    getBufferedAmount?(): number;
};

export interface TerminalHostOptions {
    /**
     * Starts the program for a new shell's terminal in a PTY of the terminal's `columns` by `rows`, and returns the PTY,
     * or a promise of it. The host keeps the terminal's screen for replays and shows it to the attached client. Its `id`
     * is the ID the shell's socket asked for, or undefined for a socket with no ID, and its `columns` and `rows` follow
     * each resize. Write each chunk the PTY reads to the terminal, and close it when the program ends by itself. A
     * program that fails to start has ended, and the host holds what it writes to one until the promise settles.
     */
    spawn(terminal: {
        readonly id?: string;
        readonly columns: number;
        readonly rows: number;
        write(bytes: Uint8Array): void;
        close(): void;
    }): PTY | Promise<PTY>;
    /**
     * How long a shell no client shows lives on once it writes nothing, in whole minutes, 5 by default. A shell with a
     * client never times out.
     */
    idleTimeout?: number;
    /**
     * How many shells the host keeps, 16 by default. A new one past that ends the detached shell idle longest, or
     * turns the new socket away with 4001 when every shell has a client, and the session that opened it keeps trying.
     */
    limit?: number;
}

/** What the host module exports. Wasm/Sources/ThrushWasmHost/Exports.swift numbers its events and actions. */
interface State {
    readonly memory: WebAssembly.Memory;
    _initialize(): void;
    start(idleTimeout: number, limit: number): void;
    handle(event: number, x: number, y: number, z: number, w: number): void;
    attachment(shell: number): number;
}

const enum Event {
    attach,
    binary,
    resize,
    exit,
    malformed,
    detach,
    drained,
    output,
    finished,
    expire,
    attachWithNoID,
}

/** A shell the host keeps, and its program once it starts. */
interface Shell {
    readonly id?: string;
    readonly terminal: Terminal;
    /** The terminal the app's spawn holds, whose size the host keeps current. */
    readonly size: Size;
    pty: Promise<PTY | undefined>;
    timer?: ReturnType<typeof setTimeout>;
}

/** A socket attached to a shell, and the bytes it was sent since its last replay. */
interface Connection {
    readonly socket: Socket;
    sent: number;
    /** Checks whether a socket that fell behind has sent everything it queued. */
    poll?: ReturnType<typeof setInterval>;
}

/** The module each host's state runs in, which the first host compiles. */
let module: WebAssembly.Module | undefined;

/**
 * The shells a JavaScript server keeps for `TerminalSession`s, which speaks the terminal protocol on the sockets the
 * server accepts. Each socket asks for a shell by ID, and the host starts it with the app's `spawn` or attaches the
 * socket to it again. A shell no socket shows lives on until it has written nothing for the idle timeout, and its
 * terminal redraws what the client missed when one comes back. A socket with no ID gets a shell of its own, which ends
 * when the socket closes.
 */
export class TerminalHost {
    readonly #spawn: TerminalHostOptions["spawn"];
    readonly #state: State;
    /** Events and what they carry, in order, until the state can take them. */
    readonly #events: [Event, number, number, number, number, Uint8Array?, string?][] = [];
    #handling = false;
    readonly #actions: [number, number, number, number][] = [];
    readonly #connections = new Map<number, Connection>();
    #attachments = 0;
    readonly #shells = new Map<number, Shell>();
    /** The state's number for each shell, by its ID. */
    readonly #numbers = new Map<string, number>();
    #count = 0;
    #disposed = false;

    /** Takes the app's `spawn`, or options with it that change the defaults. */
    constructor(options: TerminalHostOptions | TerminalHostOptions["spawn"]) {
        if (typeof options === "function") options = { spawn: options };
        const { spawn, idleTimeout = 5, limit = 16 } = options;
        const fits = (value: number, least: number, scale = 1) =>
            Number.isInteger(value) && value >= least && value * scale < 2 ** 31;
        if (!fits(idleTimeout, 0, 60_000) || !fits(limit, 1)) {
            throw new RangeError(`A host's idle timeout is whole minutes and its limit at least one shell.`);
        }
        this.#spawn = spawn;
        module ??= compile(base64);
        const perform = (action: number, x: number, y: number, z: number) => this.#actions.push([action, x, y, z]);
        this.#state = start<State>(module, { thrush: { perform } });
        this.#state.start(idleTimeout * 60_000, limit);
    }

    /**
     * Attaches a socket the server accepted to the shell its request URL asks for, which `TerminalSession` writes,
     * with the shell's ID and grid. Check who may reach the shell before attaching. Hand the attachment each message
     * the socket receives as its library hands it over, with whether the message was binary when the library says so
     * beside it, as `ws` does, and call its `close` when the socket closes.
     */
    attach(socket: Socket, url: string | URL): { message(data: unknown, isBinary?: boolean): void; close(): void } {
        const a = ++this.#attachments;
        const base = "http://host";
        const query = URL.canParse(String(url), base) ? new URL(url, base).searchParams : new URLSearchParams();
        const id = query.get("id") ?? undefined;
        const columns = count(query.get("cols"));
        const rows = count(query.get("rows"));
        if (this.#disposed || id === "" || columns === undefined || rows === undefined) {
            attempt(() => socket.close(this.#disposed ? 1001 : 1008));
            return { message() {}, close() {} };
        }
        this.#connections.set(a, { socket, sent: 0 });
        this.#handle(id === undefined ? Event.attachWithNoID : Event.attach, a, 0, columns, rows, undefined, id);
        return {
            message: (data, isBinary) => {
                // Binary carries typing and text carries controls. Anything else is malformed.
                const bytes = view(data);
                if (bytes && isBinary !== false) return this.#handle(Event.binary, a, 0, 0, 0, bytes);
                const text = typeof data === "string" && isBinary !== true ? data : bytes && decoder.decode(bytes);
                const { type, cols, rows } = text === undefined ? {} : parse(text);
                if (type === "exit") this.#handle(Event.exit, a);
                else if (type === "resize" && Number.isInteger(cols) && Number.isInteger(rows)) {
                    this.#handle(Event.resize, a, clamp(cols as number), clamp(rows as number));
                } else this.#handle(Event.malformed, a);
            },
            close: () => this.#detach(a),
        };
    }

    /** Closes every socket with 1001 and ends every shell, and resolves once each `close` it called settles. */
    async dispose() {
        if (this.#disposed) return;
        this.#disposed = true;
        this.#events.length = 0;
        for (const { socket, poll } of this.#connections.values()) {
            clearInterval(poll);
            attempt(() => socket.close(1001));
        }
        this.#connections.clear();
        const kills = [...this.#shells.keys()].map((number) => this.#kill(number));
        await Promise.all(kills);
    }

    #handle(event: Event, x = 0, y = 0, z = 0, w = 0, bytes?: Uint8Array, id?: string) {
        if (this.#disposed) return;
        // Bytes that wait their turn are copied, since a runtime may reuse its buffer once the call returns.
        this.#events.push([event, x, y, z, w, this.#handling && bytes ? new Uint8Array(bytes) : bytes, id]);
        this.#drain();
    }

    /**
     * Hands the state each event in turn, and once it returns, performs the actions it decided on, before handing it
     * the next. An event that comes while an action is performed, such as a detach when the host closes a socket,
     * waits its turn.
     */
    #drain() {
        if (this.#handling) return;
        this.#handling = true;
        try {
            for (let next; (next = this.#events.shift());) {
                const [event, x, , z, w, bytes, id] = next;
                let y = next[2];
                // The state numbers shells, so a request names one by its number, or a new one when it starts a shell.
                // A socket with no ID always starts one.
                if (id !== undefined) y = this.#numbers.get(id) ?? ++this.#count;
                if (event === Event.attachWithNoID) y = ++this.#count;
                if (event === Event.output) y = this.#queued(x);
                this.#state.handle(event, x, y, z, w);
                for (const action of this.#actions.splice(0)) this.#perform(action, bytes, id);
                // A shell whose program ended is forgotten once the state has caught its socket up.
                if (event === Event.finished) this.#forget(x);
            }
        } finally {
            this.#handling = false;
        }
    }

    /**
     * Performs an action, numbered as Wasm/Sources/ThrushWasmHost/Exports.swift numbers them, with what the event
     * carried: a binary message or output, or the ID of a shell to start.
     */
    #perform([action, x, y, z]: [number, number, number, number], bytes?: Uint8Array, id?: string) {
        // The first five actions and the last name a shell first, and the rest a socket.
        const shell = action <= 4 || action === 11 ? this.#shells.get(x) : undefined;
        switch (action) {
            case 0: // spawn
                this.#start(x, id, y, z);
                break;
            case 1: // kill
                this.#kill(x);
                break;
            case 2: {
                // forward
                if (!shell) break;
                // The write waits for the program, and the socket may reuse its buffer before then.
                const input = bytes!.slice();
                use(shell, (pty) => pty.write(input));
                break;
            }
            case 3: // resize
                if (!shell) break;
                shell.terminal.resize(y, z);
                Object.assign(shell.size, { columns: y, rows: z });
                use(shell, (pty) => pty.resize({ columns: y, rows: z }));
                break;
            case 4: {
                // write
                if (!shell) break;
                const reply = shell.terminal.write(bytes!);
                if (!y) break;
                if (reply) use(shell, (pty) => pty.write(reply));
                // A socket that missed this output catches up once it sends what it has queued.
                const a = this.#state.attachment(x);
                if (a >= 0) this.#watch(a);
                break;
            }
            case 5: // send
                this.#send(x, bytes!);
                break;
            case 6: // ready
                this.#send(x, `{"type":"ready","resumed":${y === 1}}`);
                break;
            case 7: {
                // replay
                const connection = this.#connections.get(x);
                const replay = this.#shells.get(y)?.terminal.replay();
                if (!connection || !replay) break;
                if (replay.length > 64 * 1024 * 1024) {
                    this.#detach(x, 1009);
                    break;
                }
                this.#send(x, replay);
                connection.sent = 0;
                break;
            }
            case 8: // answer
                this.#send(x, `{"type":"resize","cols":${y},"rows":${z}}`);
                break;
            case 9: // sendExit
                this.#send(x, `{"type":"exit"}`);
                break;
            case 10: // close
                this.#detach(x, y);
                break;
            case 11: // schedule
                if (!shell) break;
                clearTimeout(shell.timer);
                shell.timer = setTimeout(() => this.#handle(Event.expire, x, y), z);
        }
    }

    #start(number: number, id: string | undefined, columns: number, rows: number) {
        const current = () => this.#shells.get(number) === shell;
        const terminal = {
            id,
            columns,
            rows,
            write: (bytes: Uint8Array) => {
                if (current()) this.#handle(Event.output, number, 0, 0, 0, bytes);
            },
            close: () => {
                if (current()) this.#handle(Event.finished, number);
            },
        };
        const shell: Shell = {
            id,
            terminal: new Terminal(columns, rows),
            size: terminal,
            pty: Promise.resolve(undefined),
        };
        this.#shells.set(number, shell);
        if (id !== undefined) this.#numbers.set(id, number);
        try {
            shell.pty = Promise.resolve(this.#spawn(terminal)).catch(() => {
                terminal.close();
                return undefined;
            });
        } catch {
            terminal.close();
        }
    }

    /** Forgets a shell and ends its program, and returns a promise that settles once it ends. */
    #kill(number: number): Promise<unknown> {
        const shell = this.#shells.get(number);
        this.#forget(number);
        return shell ? use(shell, (pty) => pty.close()) : Promise.resolve();
    }

    #forget(number: number) {
        const shell = this.#shells.get(number);
        if (!shell) return;
        this.#shells.delete(number);
        if (shell.id !== undefined) this.#numbers.delete(shell.id);
        clearTimeout(shell.timer);
        shell.terminal.dispose();
    }

    #send(a: number, data: Uint8Array | string) {
        const connection = this.#connections.get(a);
        if (!connection) return;
        attempt(() => connection.socket.send(data));
        connection.sent += data.length;
    }

    /** Forgets a socket, closing it with `code` when the host ends it. */
    #detach(a: number, code?: number) {
        const connection = this.#connections.get(a);
        if (!connection) return;
        this.#connections.delete(a);
        clearInterval(connection.poll);
        if (code) attempt(() => connection.socket.close(code, reasons[code]));
        // A socket that's gone hears no more output, so the shell's terminal answers in its place.
        this.#handle(Event.detach, a);
    }

    /** How many bytes of output a shell's socket has queued. */
    #queued(number: number): number {
        const connection = this.#connections.get(this.#state.attachment(number));
        if (!connection) return 0;
        // A replay may be larger than the backlog the state allows, so only what was sent since counts toward it.
        return Math.min(buffered(connection.socket), connection.sent, 2 ** 31 - 1);
    }

    /** Checks a socket that fell behind every 100 ms, and tells the state once it has sent everything. */
    #watch(a: number) {
        const connection = this.#connections.get(a);
        if (!connection || connection.poll) return;
        connection.poll = setInterval(() => {
            if (buffered(connection.socket) > 0) return;
            clearInterval(connection.poll);
            connection.poll = undefined;
            this.#handle(Event.drained, a);
        }, 100);
    }
}

/** The reasons the protocol's own close codes carry, the same bytes ThrushServer sends. */
const reasons: Record<number, string> = { 4000: "Another client took the shell", 4001: "The server is full" };

/** Calls a shell's program once it has started, if it did, and settles once the call does. */
function use(shell: Shell, call: (pty: PTY) => unknown): Promise<unknown> {
    return shell.pty.then((pty) => pty && call(pty)).catch(() => {});
}

/** Calls the app's socket, which may throw once it has closed. */
function attempt(call: () => unknown) {
    try {
        call();
    } catch {
        // The socket closed, which the app tells the host about too.
    }
}

function buffered(socket: Socket): number {
    try {
        return socket.bufferedAmount ?? socket.getBufferedAmount?.() ?? 0;
    } catch {
        return 0;
    }
}

/** A count from a request's query, or nothing for one that isn't a whole number. */
function count(text: string | null): number | undefined {
    return text && /^-?\d+$/.test(text) ? clamp(+text) : undefined;
}

/** Keeps a count within what crosses to the module. The state clamps it to a grid both ends accept. */
function clamp(value: number): number {
    return Math.min(Math.max(value, 0), 65_535);
}

const decoder = new TextDecoder();

/** A message's bytes, or nothing for text or anything else. */
function view(data: unknown): Uint8Array | undefined {
    if (data instanceof ArrayBuffer) return new Uint8Array(data);
    if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
}

/** A control the client sent, or nothing for one that isn't JSON. */
function parse(text: string): { type?: unknown; cols?: unknown; rows?: unknown } {
    try {
        return JSON.parse(text) ?? {};
    } catch {
        return {};
    }
}
