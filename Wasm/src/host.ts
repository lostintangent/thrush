// The server's end of the terminal protocol, which docs/protocol.md describes. A TerminalHost keeps the shells an app
// starts, each with a terminal for its replay, and attaches each socket the app accepts to the shell it asks for. The
// protocol's HostState decides what happens, the same state the Mac's TerminalHost drives, in an instance of the module
// thrush/core carries. The driver here hands it each event and performs the actions it returns with the app's sockets
// and PTYs, timers and each shell's terminal.

import { Terminal } from "./core.ts";
import { host as base64, shells } from "./module.js";
import { control, EventQueue } from "./protocol.ts";
import { compile, defaultHistoryLimit, start } from "./wasm.ts";

type Size = { columns: number; rows: number };

/** The PTY an app starts a shell's program in. */
type PTY = {
    write(bytes: Uint8Array): unknown;
    resize(columns: number, rows: number): unknown;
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
     * Starts the terminal's `shell` for a new shell, with its `environment` over the app's own, in a PTY of the
     * terminal's `columns` by `rows`, and returns the PTY, or a promise of it. The host keeps the terminal's screen
     * for replays and shows it to the attached client. Its `id` is the ID the shell's socket asked for, or undefined
     * for a socket with no ID, and its `columns` and `rows` follow each resize of the PTY. Write each chunk the PTY
     * reads to the terminal, and close it when the program ends by itself, with the status it exited with or the
     * signal that ended it, such as `close({ status: 0 })`, so the client can say how it ended. A program that fails
     * to start has ended, and the host holds what it writes to one until the promise settles.
     */
    spawn(terminal: {
        readonly id?: string;
        /** The path of the shell to start, the host's `shell` when the terminal was made. */
        readonly shell: string;
        /**
         * What Thrush adds to the shell's environment: `TERM`, `COLORTERM` and what sets zsh and bash up to report
         * their folder, as fish does on its own.
         */
        readonly environment: Readonly<Record<string, string>>;
        readonly columns: number;
        readonly rows: number;
        write(bytes: Uint8Array): void;
        close(ending?: { status: number } | { signal: number }): void;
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
    /** The path of the shell each new terminal starts, `$SHELL` or else /bin/sh by default. */
    shell?: string;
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
    /** The terminal the app's spawn holds, whose size follows the PTY's. */
    readonly size: Size;
    pty: Promise<PTY | undefined>;
    readonly timers: Set<ReturnType<typeof setTimeout>>;
    /** The exit control that says how the program ended, once it has. */
    exit?: string;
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
    /**
     * The path of the shell each new terminal starts, from the options. Changing it changes the shell of the next new
     * terminal, and those already running keep theirs.
     */
    shell: string;
    readonly #spawn: TerminalHostOptions["spawn"];
    readonly #state: State;
    readonly #events = new EventQueue();
    readonly #actions: [number, number, number, number][] = [];
    readonly #connections = new Map<number, Connection>();
    #attachments = 0;
    readonly #shells = new Map<number, Shell>();
    /** The state's number for each shell, by its ID. */
    readonly #numbers = new Map<string, number>();
    #disposed = false;

    /** Takes the app's `spawn`, or options with it that change the defaults. */
    constructor(options: TerminalHostOptions | TerminalHostOptions["spawn"]) {
        if (typeof options === "function") options = { spawn: options };
        const { spawn, idleTimeout = 5, limit = 16 } = options;
        this.shell = options.shell ?? (globalThis.process?.env.SHELL || "/bin/sh");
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
        this.#handle(id === undefined ? Event.attachWithNoID : Event.attach, a, a, columns, rows, undefined, id);
        return {
            message: (data, isBinary) => {
                // Binary carries typing and text carries controls. Anything else is malformed.
                const bytes = view(data);
                if (bytes && isBinary !== false) return this.#handle(Event.binary, a, 0, 0, 0, bytes);
                const text = typeof data === "string" && isBinary !== true ? data : bytes && decoder.decode(bytes);
                const { type, cols, rows } = text === undefined ? {} : control(text);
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
        this.#events.clear();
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
        if (this.#events.handling && bytes) bytes = new Uint8Array(bytes);
        this.#events.push(() => {
            // The state numbers shells, and a new one takes the number of the socket that starts it. A request names
            // a shell by its ID at its turn, since an event before it can start or end that shell.
            if (id !== undefined) y = this.#numbers.get(id) ?? y;
            if (event === Event.output) y = this.#queued(x);
            const exit = event === Event.finished ? this.#shells.get(x)?.exit : undefined;
            this.#state.handle(event, x, y, z, w);
            for (const action of this.#actions.splice(0)) this.#perform(action, bytes, id, exit);
            // A shell whose program ended is forgotten once the state has caught its socket up.
            if (event === Event.finished) this.#forget(x);
        });
    }

    /**
     * Performs an action, numbered as Wasm/Sources/ThrushWasmHost/Exports.swift numbers them, with what the event
     * carried: a binary message or output, the ID of a shell to start, or how a shell's program ended.
     */
    #perform([action, x, y, z]: [number, number, number, number], bytes?: Uint8Array, id?: string, exit?: string) {
        // The first five actions and the last two name a shell first, and the rest a socket.
        const shell = action <= 4 || action >= 11 ? this.#shells.get(x) : undefined;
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
            case 3: // resizeTerminal
                shell?.terminal.resize(y, z);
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
                this.#send(x, `{"type":"ready","resumed":${y === 1},"history":${defaultHistoryLimit}}`);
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
                this.#send(x, exit ?? `{"type":"exit"}`);
                break;
            case 10: // close
                this.#detach(x, y);
                break;
            case 11: {
                // schedule
                if (!shell) break;
                const timer = setTimeout(() => {
                    shell.timers.delete(timer);
                    this.#handle(Event.expire, x, y);
                }, z);
                shell.timers.add(timer);
                break;
            }
            case 12: // resizePTY
                if (!shell) break;
                Object.assign(shell.size, { columns: y, rows: z });
                use(shell, (pty) => pty.resize(y, z));
        }
    }

    #start(number: number, id: string | undefined, columns: number, rows: number) {
        const current = () => this.#shells.get(number) === shell;
        const terminal = {
            id,
            shell: this.shell,
            environment: environment(this.shell),
            columns,
            rows,
            write: (bytes: Uint8Array) => {
                if (current()) this.#handle(Event.output, number, 0, 0, 0, bytes);
            },
            close: (ending?: { status: number } | { signal: number }) => {
                if (!current()) return;
                const status = ending && "status" in ending ? ending.status : undefined;
                const signal = ending && "signal" in ending ? ending.signal : undefined;
                if (Number.isInteger(status)) shell.exit = `{"type":"exit","status":${status}}`;
                else if (Number.isInteger(signal)) shell.exit = `{"type":"exit","signal":${signal}}`;
                this.#handle(Event.finished, number);
            },
        };
        const shell: Shell = {
            id,
            terminal: new Terminal(columns, rows),
            size: terminal,
            pty: Promise.resolve(undefined),
            timers: new Set(),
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
        shell.timers.forEach(clearTimeout);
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

/** The reasons the protocol's own close codes carry, the same bytes the Mac's TerminalHost sends. */
const reasons: Record<number, string> = { 4000: "Another client took the shell", 4001: "The server is full" };

/**
 * What Thrush adds to a shell's environment, with what sets the shell up to run its script from
 * Sources/ThrushHost/Shells, the one row per shell here. zsh starts with `ZDOTDIR` at a folder whose `.zshenv` is its
 * script, which puts back any `ZDOTDIR` the server has, and bash runs its script as `PROMPT_COMMAND`. A shell with no
 * row, such as fish, starts as it is.
 */
function environment(shell: string): Record<string, string> {
    const environment: Record<string, string> = { TERM: "xterm-256color", COLORTERM: "truecolor" };
    switch (shell.slice(shell.lastIndexOf("/") + 1)) {
        case "zsh": {
            const folder = zsh(shells.zsh!);
            if (folder === undefined) break;
            const zdotdir = globalThis.process?.env.ZDOTDIR;
            if (zdotdir !== undefined) environment.THRUSH_ZDOTDIR = zdotdir;
            environment.ZDOTDIR = folder;
            break;
        }
        case "bash":
            // Without the script's last newline, a command the user's startup files add after it still parses.
            environment.PROMPT_COMMAND = shells.bash!.trimEnd();
            break;
    }
    return environment;
}

/**
 * The folder whose `.zshenv` is zsh's `script`, which the host writes again when the system clears temporary files,
 * or nothing when it can't. A shell whose `ZDOTDIR` has no `.zshenv` would skip the user's own, so it starts without
 * one instead.
 */
function zsh(script: string): string | undefined {
    try {
        const fs = process.getBuiltinModule("node:fs");
        // Each version of the script has a folder of its own, so hosts that carry different ones share none.
        const hash = process.getBuiltinModule("node:crypto").createHash("sha256").update(script).digest("hex");
        const folder = `${process.getBuiltinModule("node:os").tmpdir()}/thrush-zsh-${hash.slice(0, 16)}`;
        const file = `${folder}/.zshenv`;
        fs.mkdirSync(folder, { recursive: true, mode: 0o700 });
        // Others can write to a temporary folder such as Linux's /tmp, so a folder by this name may not be the host's.
        const stat = fs.lstatSync(folder);
        if (!stat.isDirectory() || stat.uid !== process.getuid?.() || stat.mode & 0o077) return undefined;
        if (!fs.existsSync(file) || fs.readFileSync(file, "utf8") !== script) {
            fs.writeFileSync(`${file}.${process.pid}`, script);
            fs.renameSync(`${file}.${process.pid}`, file);
        }
        return folder;
    } catch {
        return undefined;
    }
}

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
