// The browser's terminal client. A TerminalClient runs a terminal for a program, which reaches it on a protocol server,
// with a WebSocket for each attachment as docs/protocol.md describes, or through a PTY the app opens. The protocol's
// ClientState decides what happens, the same state a native client drives, in the view's module. The driver here
// hands it each event and performs the actions it returns with the socket or PTY, timers and the terminal.

import { control, EventQueue, type PTY } from "./protocol.ts";
import {
    actions,
    checkHistoryLimit,
    decoder,
    defaultHistoryLimit,
    encoder,
    input,
    output,
    outputText,
    startView,
    words,
} from "./wasm.ts";

export const core = startView(await WebAssembly.compileStreaming(fetch(new URL("./thrush.wasm", import.meta.url))));
/** Frees a client's state and its terminal, if it has one, once the page lets go of the client. */
const clients = new FinalizationRegistry(({ state, terminal }: Handles) => {
    core.client_dispose(state);
    if (terminal >= 0) core.thrush_dispose(terminal);
});
/** The states of OSC 9;4 from 1, as the core numbers them. */
const progressStates = ["normal", "error", "indeterminate", "paused"] as const;

export type { PTY };

/** Whether a client can reach its program. */
export type TerminalClientStatus = "disconnected" | "full" | "connected" | "closed";

/** How far a program says a long task has come, such as a build, which it reports with OSC 9;4. */
export interface TerminalProgress {
    /** An indeterminate task has no measure of how far it has come, and its percent is 0. */
    state: "normal" | "error" | "indeterminate" | "paused";
    /** From 0 to 100. */
    percent: number;
}

/** A notification a program posts, such as an agent saying it's done, with OSC 9 or OSC 777. */
export interface TerminalNotification {
    /** Empty for OSC 9, which has none. */
    title: string;
    body: string;
}

/** A command the shell ran, as its OSC 133 marks show it. */
export interface TerminalCommand {
    /** What the command printed, as a copy of it reads, without the blank rows after its last text. */
    output: string;
    /**
     * The command's exit status, once it has ended with one. A command that ends without one, as one still running
     * when the next prompt starts does, has none.
     */
    status: number | undefined;
    /** Whether the command still runs, so its output is what it has printed so far. */
    isRunning: boolean;
}

/** A client takes a `url` or a `pty`, and each callback is optional. */
export interface TerminalClientOptions {
    /**
     * Where a protocol server takes terminal sockets, http, https, ws or wss, which may be relative to the page. The
     * client opens it as given, with the shell's ID and grid added to its query.
     */
    url?: string | URL;
    /**
     * The shell's ID on the server at `url`. Pass the same ID to come back to the same shell, after the page reloads
     * too. A client with no ID gets a shell that ends when its socket closes, as when the view is disposed or the
     * network drops.
     */
    id?: string;
    /**
     * Opens the program's PTY at the terminal's `columns` by `rows`, and returns it or a promise of it. The client
     * calls it once, with the grid that fits the first view that shows the client, so the program starts at the size
     * it's shown at.
     *
     * Write each chunk the PTY reads to the terminal, and close the terminal when the program ends by itself. Output
     * written before the PTY returns reaches the terminal once it does, in order. The client writes what a person types
     * and pastes and the terminal's replies to the PTY, asks it to resize to the grid that fits the view, and closes it
     * when the app closes the client. It asks for a drag's first grid at once, then for the newest once the program has
     * drawn for the last, as a server's shell does.
     *
     * The terminal takes a grid only when the program reports it with `resize`, in order with its output, and its
     * `columns` and `rows` follow. So a plain PTY reports each grid once it resizes, and a program that comes back
     * from elsewhere, as a restored shell does, reports the grid it last had before the output it printed there. A
     * PTY that fails, at once or in a promise, ends the program.
     */
    pty?(terminal: {
        readonly columns: number;
        readonly rows: number;
        write(bytes: Uint8Array): void;
        resize(columns: number, rows: number): void;
        close(): void;
    }): PTY | Promise<PTY>;
    /**
     * A command to run in the shell the client starts, such as `npm test`. The client types it and Return at the
     * shell's first prompt, as a person would, so it lands in the shell's history and the shell stays when it ends.
     * Keys a person types before then follow it. It never types it into a shell it comes back to, as after a reload.
     */
    command?: string;
    /**
     * With a `pty`, the rows of history the terminal keeps, from 0 to 10,000, and 1,000 by default. Over a socket, it
     * keeps as many as the server says it keeps.
     */
    historyLimit?: number;
    /** Receives the client's status each time it changes. */
    onStatus?(status: TerminalClientStatus): void;
    /**
     * Receives the title the program sets, such as the directory a shell shows or the file Vim edits, whenever it
     * changes. An empty title asks for the app's own.
     */
    onTitle?(title: string): void;
    /**
     * Receives the directory the shell reports it's in whenever it changes, as the file URL the shell sent, such as
     * `file://host/Users/me/a%20b`. The host names the shell's computer. An empty URL means the shell doesn't say.
     * fish reports it on its own, and other shells once they're set up to.
     */
    onWorkingDirectory?(url: string): void;
    /**
     * Receives how far a program says a long task has come whenever it changes, such as cargo's build, or undefined
     * once the program removes it or resets the terminal. A program that exits can leave it in place.
     */
    onProgress?(progress: TerminalProgress | undefined): void;
    /**
     * Called once for each write of output in which the program rang the bell, however many times it rang, so an app
     * can play a sound, flash or badge the tab. Thrush never sounds or flashes on its own, so an app without it shows
     * nothing. A replay never rings, so a bell rung while no client was attached isn't heard.
     */
    onBell?(): void;
    /**
     * Receives each notification a program posts, in order. A replay never posts one, so a notification posted while
     * no client was attached is missed.
     */
    onNotification?(notification: TerminalNotification): void;
    /**
     * Called as each command a shell marks with OSC 133 starts, so an app can say when a long build is done. A replay
     * starts and ends none, so a client that comes back while a command runs hears it end without hearing it start.
     */
    onCommandStart?(): void;
    /**
     * Receives each command's exit status as it ends, or undefined when the shell gave none, before `onTitle` hears
     * the title the shell sets next. A command that ends while no client is attached isn't heard to end.
     */
    onCommandEnd?(status: number | undefined): void;
}

/**
 * A terminal and the program it runs, which a `TerminalView` shows. The client reaches the program on a protocol
 * server, or through a PTY the app opens. It opens at the grid that fits the first view that shows it, and shows in
 * one view at a time. It calls back in order once each task ends, so a write's replies reach the program first.
 *
 * Over a socket, the client holds the socket and its terminal only while a view shows it, since the server keeps the
 * shell's screen and replays it to the next view. Disposing the view leaves the shell on the server, which keeps it for
 * a while, so a new view of a client with the same ID comes back to it. Unlike a native client, which keeps its last
 * screen, it frees its terminal, to spare the page's memory. A client with no ID has nothing to come back to, so its
 * shell ends with its socket.
 *
 * With a PTY, the client keeps reading the program's output while no view shows it, and a new view shows its screen
 * at once. To start a program over, make a new client.
 */
export class TerminalClient {
    readonly #driver: Driver;

    constructor(options: TerminalClientOptions) {
        this.#driver = new Driver(options);
        drivers.set(this, this.#driver);
    }

    /**
     * Whether the client can reach its program. It's disconnected while it connects or reconnects, while no view
     * shows it over a socket and after another client takes the shell. It's full while the server has every shell it
     * allows open, and it keeps trying and connects once one lets go. A closed client never reconnects, and its view
     * keeps its last screen.
     */
    get status(): TerminalClientStatus {
        return this.#driver.status;
    }

    /**
     * Types `text` into the program as a person would, so `send("make\r")` runs make at a prompt. It's never a
     * bracketed paste, whatever the program turned on. Text waits while the client connects or reconnects, as keys do,
     * and while no view shows a client over a socket, and goes in order once the program can take it, after the
     * client's `command`. Like a keystroke, it takes back a shell another client took. A closed client drops it, as
     * does one already holding 64 KB of input.
     */
    send(text: string) {
        this.#driver.send(text);
    }

    /**
     * The shell's last `count` commands, oldest first, each with its output and exit status, read from the terminal's
     * history and screen as the shell marked them with OSC 133, even while a program such as Vim shows its own screen.
     * A command still running reads its output so far. A shell that marks no commands has none to read, and neither
     * does a client over a socket from when its view is disposed until a new view shows it, since it has no terminal.
     */
    commands(count: number): TerminalCommand[] {
        return this.#driver.commands(count);
    }

    /**
     * The screen the program shows, as text: the alternate screen while a program such as Vim shows it, or else the
     * normal screen's rows, without history or where a person scrolled. Each row is a line, read as a copy reads it
     * without its trailing spaces, that ends in a line break, and the blank rows after the last text are left out. A
     * client with no terminal reads "": one before its first view shows it, and one over a socket from when its view is
     * disposed until a new view shows it.
     */
    screenText(): string {
        return this.#driver.screenText();
    }

    /**
     * Whether the shell waits at its prompt, so a command `send` types now runs where `commands` reads it. It's true
     * from the prompt's OSC 133 mark until its command starts, once the shell has shown it marks its commands, as zsh
     * and bash 4.4 do at their first prompt and fish 4 does once it has run a command. So it's false while a command
     * runs, in a shell that marks no commands, such as bash 3.2, and while the client isn't connected.
     */
    get isAtPrompt(): boolean {
        return this.#driver.isAtPrompt;
    }

    /** Ends the program, even while no view shows the client, and closes the client. It never throws. */
    close() {
        this.#driver.close();
    }
}

/** The view that shows a client, which the client's driver tells of each change. */
export interface View {
    /** Draws the terminal at the next frame. */
    requestFrame(): void;
    /** Shows where the client is, as each time it changes, and as it is when the view starts to show it. */
    status(status: Status): void;
}

/** Encodes what a person typed again, under the modes the program set by now. */
type Encode = () => number;
/**
 * Gives the bytes of typed input that waited, once it goes: a key encoded again under the program's modes by then, or
 * an app's text as it was.
 */
type Bytes = () => Uint8Array<ArrayBuffer> | undefined;

/** The client's state in the module, and its terminal's handle, or -1 while it has none. */
type Handles = { state: number; terminal: number };

const enum Event {
    attach,
    detach,
    opened,
    ready,
    binary,
    answer,
    exit,
    dropped,
    malformed,
    input,
    fit,
    close,
    prompted,
    expire,
}

/** ClientState's statuses, in its order. */
export const enum Status {
    idle,
    connecting,
    resuming,
    connected,
    waiting,
    displaced,
    closing,
    closed,
}

/** Each client's driver, which the view that shows it reaches it through. */
export const drivers = new WeakMap<TerminalClient, Driver>();

export class Driver {
    status: TerminalClientStatus = "disconnected";
    /** ClientState's status, which the view shows. */
    #phase = Status.idle;
    /** The view that shows the client. */
    view: View | undefined;
    readonly #options: TerminalClientOptions;
    readonly #socketURL: ((columns: number, rows: number) => string) | undefined;
    readonly #handles: Handles;
    readonly #events = new EventQueue();
    /** Typed input that waits for the program, each as what gives its bytes once it goes. */
    #held: Bytes[] = [];
    /** How many rows of history the terminal keeps, as the server's ready last said or the app chose. */
    #historyLimit: number | undefined;
    #socket: WebSocket | undefined;
    /** The PTY the app opened, and the attachment it belongs to, or 0 while none is opening or open. */
    #pty: PTY | undefined;
    #attachment = 0;
    /** The terminal's end of the PTY, which the program writes to. */
    #program: { columns: number; rows: number } | undefined;
    /**
     * The title, working directory and progress the app last heard, with the progress as its state × 256 + percent.
     * They outlive the terminal, which a socket client lets go of while no view shows it, so a new one's replay tells
     * the app only what changed.
     */
    #heard: [string, string, number] = ["", "", 0];

    constructor(options: TerminalClientOptions) {
        const { url, id, pty, historyLimit } = options;
        if ((url === undefined) === (pty === undefined)) throw new TypeError("A client takes a url or a pty.");
        if (pty && typeof pty !== "function") throw new TypeError("A client's pty is a function that opens it.");
        if (url !== undefined) {
            // The socket opens at the URL as given, with its own path and query kept, as a native client's does. The
            // ID escapes `+` and `&`, so a server reads it intact however it decodes a query.
            const socket = new URL(url, location.href);
            if (!/^(http|ws)s?:$/.test(socket.protocol)) {
                throw new TypeError(`A terminal socket's URL is http, https, ws or wss, not ${socket.href}.`);
            }
            socket.protocol = socket.protocol.replace("http", "ws");
            socket.hash = "";
            const query = socket.search.length > 1 ? `${socket.search.slice(1)}&` : "";
            const shell = id === undefined ? "" : `id=${encodeURIComponent(id)}&`;
            this.#socketURL = (columns, rows) => {
                socket.search = `${query}${shell}cols=${columns}&rows=${rows}`;
                return socket.href;
            };
        }
        if (historyLimit !== undefined) checkHistoryLimit(historyLimit);
        this.#historyLimit = pty ? historyLimit : undefined;
        this.#options = options;
        this.#handles = { state: core.client_new(options.command !== undefined, !!pty), terminal: -1 };
        clients.register(this, this.#handles);
    }

    /** Attaches the client to `view`, and returns its terminal's handle, which the client makes for its first view. */
    attach(view: View): number {
        if (this.view) throw new Error("A client shows in one view at a time.");
        this.view = view;
        if (this.#handles.terminal < 0) {
            this.#handles.terminal = core.thrush_new(80, 24, this.#historyLimit ?? defaultHistoryLimit);
        }
        return this.#handles.terminal;
    }

    /** Opens the client in its view at the grid that fits, once the view is laid out. */
    open(columns: number, rows: number) {
        this.view?.status(this.#phase);
        this.#handle(Event.fit, columns, rows);
        this.#handle(Event.attach);
    }

    /**
     * Lets go of the view. Over a socket, the client lets go of the socket too, and then of its terminal, unless a new
     * view took it first. A PTY's client reads on.
     */
    detach() {
        this.view = undefined;
        if (this.#options.pty) return;
        this.#handle(Event.detach);
        this.#events.push(() => {
            if (this.view || this.#handles.terminal < 0) return;
            core.thrush_dispose(this.#handles.terminal);
            this.#handles.terminal = -1;
        });
    }

    fit(columns: number, rows: number) {
        this.#handle(Event.fit, columns, rows);
    }

    /** Takes a shell another client took back, as a person's click does. */
    reclaim() {
        this.#handle(Event.attach, 1);
    }

    /** Whether the terminal's shell waits at its prompt, which the client knows only while it's connected. */
    get isAtPrompt(): boolean {
        const terminal = this.#handles.terminal;
        return this.status === "connected" && terminal >= 0 && core.thrush_at_prompt(terminal) === 1;
    }

    /** The terminal's last `count` commands, oldest first, or none while the client has no terminal. */
    commands(count: number): TerminalCommand[] {
        const terminal = this.#handles.terminal;
        if (terminal < 0) return [];
        const bytes = output(core, core.thrush_last_commands(terminal, Math.min(count, 2 ** 31 - 1)));
        const fields = new DataView(bytes.buffer);
        const commands: TerminalCommand[] = [];
        for (let offset = 0; offset < bytes.length;) {
            const status = fields.getUint32(offset, true),
                end = offset + 12 + fields.getUint32(offset + 8, true);
            commands.unshift({
                output: decoder.decode(bytes.subarray(offset + 12, end)),
                status: status ? status - 1 : undefined,
                isRunning: fields.getUint32(offset + 4, true) === 1,
            });
            offset = end;
        }
        return commands;
    }

    /** The screen the terminal's program shows as text, or a blank one while the client has no terminal. */
    screenText(): string {
        const terminal = this.#handles.terminal;
        return terminal < 0 ? "" : outputText(core, core.thrush_screen_text(terminal));
    }

    /** Takes `count` input bytes from the module now, or, for a held key, encodes it again when the program opens. */
    input(count: number, encode?: Encode) {
        const again = encode && (() => answer(encode()));
        if (count > 0) this.#handle(Event.input, count, encode ? 1 : 0, 0, output(core, count), again);
    }

    /** Takes text an app types, which waits for the program as a key does, as the same bytes. */
    send(text: string) {
        const bytes = encoder.encode(text);
        if (bytes.length) this.#handle(Event.input, bytes.length, 1, 0, bytes, () => bytes);
    }

    close() {
        this.#handle(Event.close, this.#socketURL && this.#options.id !== undefined ? 1 : 0);
    }

    #handle(event: Event, x = 0, y = 0, z = 0, bytes?: Uint8Array, held?: Bytes) {
        this.#events.push(() => {
            core.client_handle(this.#handles.state, event, x, y, z);
            for (const action of actions.splice(0)) this.#perform(...action, bytes, held);
        });
    }

    /**
     * Performs an action, numbered as Wasm/Sources/ThrushWasmView/Client.swift numbers them, with what the event
     * carried: the program's output, or input and what gives its bytes if it waits.
     */
    #perform(action: number, x: number, y: number, z: number, bytes?: Uint8Array, held?: Bytes) {
        switch (action) {
            case 0: // connect
                if (this.#socketURL) this.#connect(x, this.#socketURL(y, z));
                else this.#openPTY(x, y, z);
                break;
            case 1: // disconnect
                this.#disconnect();
                break;
            case 2: // send, the input the view gave
                this.#send(bytes as Uint8Array<ArrayBuffer>);
                break;
            case 3: // hold
                this.#held.push(held!);
                break;
            case 4: // drop
                break;
            case 5: // release
                // The program's modes by now decide each key's bytes.
                for (const bytes of this.#held) this.#send(bytes());
                this.#held = [];
                break;
            case 6: // discard
                this.#held = [];
                break;
            case 7: // reset
            case 8: // startNewShell
                this.#reset(x, y, action === 8);
                break;
            case 9: // write, a replay at x columns by y rows unless x is zero
                if (x) this.#reset(x, y, false);
                this.#send(this.#write(bytes!, x > 0));
                break;
            case 10: // resizeTerminal
                if (this.#handles.terminal < 0) break;
                core.thrush_resize(this.#handles.terminal, x, y);
                if (this.#program) [this.#program.columns, this.#program.rows] = [x, y];
                this.view?.requestFrame();
                break;
            case 11: // sendResize
                if (this.#socket) this.#socket.send(JSON.stringify({ type: "resize", cols: x, rows: y }));
                else this.#call((pty) => pty.resize(x, y));
                break;
            case 12: // sendExit, which a PTY hears as its close
                this.#socket?.send(JSON.stringify({ type: "exit" }));
                break;
            case 13: // report
                if (this.#handles.terminal >= 0) this.#send(answer(core.thrush_report(this.#handles.terminal)));
                break;
            case 14: {
                // typeCommand, encoded as typing it and pressing Return are under the program's modes
                const terminal = this.#handles.terminal;
                if (terminal < 0) break;
                const command = encoder.encode(this.#options.command);
                input(core, command);
                this.#send(answer(core.thrush_text(terminal, command.length, false)));
                this.#send(answer(core.thrush_key(terminal, 9, 0)));
                break;
            }
            case 15: // status
                this.#enter(x, y === 1);
                break;
            case 16: // schedule, timer x after y milliseconds
                setTimeout(() => this.#handle(Event.expire, x, this.#handles.terminal), y);
        }
    }

    /**
     * Starts the terminal over at a grid for the replay the driver writes next, or for a new shell below the last
     * one's screen, keeping as many rows of history as the client keeps.
     */
    #reset(columns: number, rows: number, newShell: boolean) {
        const terminal = this.#handles.terminal;
        if (terminal < 0) return;
        core.thrush_reset(terminal, columns, rows, newShell, this.#historyLimit ?? -1);
        this.view?.requestFrame();
        if (newShell) this.#tell();
    }

    /**
     * Writes the program's output to the terminal, tells the app which commands it started and ended, what it changed
     * of the title, working directory and progress and whether it rang the bell or posted notifications, puts what it
     * copied on the clipboard, and returns the replies to any queries in it. A replay writes the marks it restores,
     * which start and end no command.
     */
    #write(bytes: Uint8Array, replay: boolean): Uint8Array<ArrayBuffer> | undefined {
        const terminal = this.#handles.terminal;
        if (terminal < 0) return;
        input(core, bytes);
        const replies = answer(core.thrush_write(terminal, bytes.length));
        this.view?.requestFrame();
        const { onBell, onNotification, onCommandStart, onCommandEnd } = this.#options;
        // An app hears a command end while the title is the one it ran under, not the one the shell sets next.
        const commands = replay ? 0 : core.thrush_commands(terminal);
        if (commands) {
            for (const word of words(core, commands)) {
                if (word) this.#tellLater(onCommandEnd, word > 1 ? word - 2 : undefined);
                else this.#tellLater(onCommandStart);
            }
        }
        this.#tell();
        if (core.thrush_bells(terminal)) this.#tellLater(onBell);
        const count = onNotification ? core.thrush_notifications(terminal) : 0;
        if (count) {
            const fields = outputText(core, count).split("\0");
            for (let index = 0; index + 1 < fields.length; index += 2) {
                this.#tellLater(onNotification, { title: fields[index]!, body: fields[index + 1]! });
            }
        }
        const copied = core.thrush_copied(terminal);
        if (copied) copy(outputText(core, copied));
        if (core.client_command(this.#handles.state) && core.thrush_shows_prompt(terminal)) {
            this.#handle(Event.prompted);
        }
        return replies;
    }

    /** Tells the app what changed of the title, working directory and progress since it last heard. */
    #tell() {
        const { onTitle, onWorkingDirectory, onProgress } = this.#options;
        const count = onTitle || onWorkingDirectory || onProgress ? core.thrush_changes(this.#handles.terminal) : 0;
        if (!count) return;
        const report = output(core, count),
            state = report[0]!,
            percent = report[1]!,
            [title, url] = decoder.decode(report.subarray(2)).split("\0") as [string, string],
            progress = state * 256 + percent,
            [lastTitle, lastURL, lastProgress] = this.#heard;
        this.#heard = [title, url, progress];
        if (title !== lastTitle) this.#tellLater(onTitle, title);
        if (url !== lastURL) this.#tellLater(onWorkingDirectory, url);
        if (progress !== lastProgress) {
            this.#tellLater(onProgress, state ? { state: progressStates[state - 1]!, percent } : undefined);
        }
    }

    /**
     * Calls back once the task ends, after what the app has yet to hear, as a native client tells its app. So a
     * write's replies go first, and what a callback writes is heard after the rest of the write that called it.
     */
    #tellLater<T extends unknown[]>(callback: ((...args: T) => void) | undefined, ...args: T) {
        if (callback) queueMicrotask(() => callback(...args));
    }

    #connect(attachment: number, url: string) {
        let socket: WebSocket;
        try {
            socket = this.#socket = new WebSocket(url);
        } catch {
            // A page served over https can't open a ws socket, which the state tries again like any failure.
            return this.#handle(Event.dropped, attachment, 1006);
        }
        socket.binaryType = "arraybuffer";
        socket.onopen = () => this.#handle(Event.opened, attachment);
        socket.onmessage = ({ data }) => {
            if (typeof data !== "string") return this.#handle(Event.binary, attachment, 0, 0, new Uint8Array(data));
            const { type, resumed, history, cols, rows } = control(data);
            if (type === "ready" && typeof resumed === "boolean") {
                if (Number.isInteger(history)) this.#historyLimit = Math.min(Math.max(history as number, 0), 10_000);
                this.#handle(Event.ready, attachment, +resumed);
            } else if (type === "resize" && count(cols) && count(rows))
                this.#handle(Event.answer, attachment, cols, rows);
            else if (type === "exit") this.#handle(Event.exit, attachment);
            // A server may add a control, and a client that doesn't know it carries on.
            else if (typeof type !== "string" || type === "ready" || type === "resize")
                this.#handle(Event.malformed, attachment);
        };
        socket.onclose = ({ code }) => this.#handle(Event.dropped, attachment, code);
    }

    /**
     * Opens the app's PTY at `columns` by `rows`. Opening it starts a fresh program, a grid the program reports is its
     * answer, and its close or a failure ends it, as in a native client's PTY.
     */
    async #openPTY(attachment: number, columns: number, rows: number) {
        this.#attachment = attachment;
        // What the program says before its PTY opens waits for it, in order.
        let waiting: (() => void)[] | undefined = [];
        const hear = (event: () => void) => (waiting ? waiting.push(event) : event());
        const terminal = {
            columns,
            rows,
            write: (bytes: Uint8Array) => {
                if (!(bytes instanceof Uint8Array)) throw new TypeError("Write a program's output as a Uint8Array.");
                // Output the client takes later is a copy, since the app may reuse its buffer.
                const later = waiting || this.#events.handling ? bytes.slice() : bytes;
                if (later.length) hear(() => this.#handle(Event.binary, attachment, 0, 0, later));
            },
            resize: (columns: number, rows: number) =>
                hear(() => this.#handle(Event.answer, attachment, columns, rows)),
            close: () =>
                hear(() => {
                    // The program ended, so its PTY needs no close.
                    if (this.#attachment === attachment) this.#attachment = 0;
                    this.#handle(Event.exit, attachment);
                }),
        };
        this.#program = terminal;
        let pty: PTY;
        try {
            pty = await this.#options.pty!(terminal);
        } catch (error) {
            reportError(error);
            return this.#handle(Event.exit, attachment);
        }
        // A client that closed while the PTY opened closes it at once.
        if (this.#attachment !== attachment) return close(pty);
        this.#pty = pty;
        this.#handle(Event.opened, attachment);
        this.#handle(Event.ready, attachment, 0);
        for (const event of waiting) event();
        waiting = undefined;
    }

    #disconnect() {
        const socket = this.#socket,
            pty = this.#attachment ? this.#pty : undefined;
        this.#socket = this.#pty = undefined;
        this.#attachment = 0;
        if (pty) close(pty);
        if (!socket) return;
        socket.onopen = socket.onmessage = socket.onclose = null;
        // Anything sent before, such as an exit, goes out first.
        socket.close(1000);
    }

    #send(bytes: Uint8Array<ArrayBuffer> | undefined) {
        if (!bytes?.length) return;
        if (this.#socket) this.#socket.send(bytes);
        else this.#call((pty) => pty.write(bytes));
    }

    /** Calls the PTY at once. A failure, at once or in a promise it returns, ends the program, as a native one does. */
    #call(use: (pty: PTY) => unknown) {
        const pty = this.#pty,
            attachment = this.#attachment;
        if (!pty) return;
        (async () => use(pty))().catch((error) => {
            reportError(error);
            this.#handle(Event.exit, attachment);
        });
    }

    /**
     * Attaches the client again as the page comes back into view, so a client that waits tries at once, since a hidden
     * page's timers slow.
     */
    readonly #visible = () => {
        if (document.visibilityState === "visible") this.#handle(Event.attach);
    };

    /** Enters a status, `full` when the server turned the last socket away because it has every shell it allows. */
    #enter(next: Status, full: boolean) {
        if (next === Status.waiting) document.addEventListener("visibilitychange", this.#visible);
        else document.removeEventListener("visibilitychange", this.#visible);
        // A closed client holds no socket, not even one that closed while it waited to try again.
        if (next === Status.closed) this.#disconnect();
        this.#phase = next;
        this.view?.status(next);
        const reach = next === Status.connected ? "connected" : next >= Status.closing ? "closed" : "disconnected";
        const status = full ? "full" : reach;
        if (status === this.status) return;
        this.status = status;
        this.#options.onStatus?.(status);
    }
}

/** A copy of the `count` bytes the core left in its output buffer, or nothing for none. */
function answer(count: number): Uint8Array<ArrayBuffer> | undefined {
    return count > 0 ? output(core, count) : undefined;
}

/** The latest copy a program made that the clipboard hasn't taken. A page has one clipboard, so it has one. */
let waitingCopy: string | undefined;

/**
 * Puts a program's copy on the clipboard. A browser lets a page write it only while it has focus, or only soon after a
 * key or press, so a copy it refuses waits for the page's next key or pointer-up. That writes it before the key or
 * press acts, which then goes on as it would have, so a ⌘V pastes it, even when the V is that key. A newer copy takes
 * a waiting one's place.
 */
function copy(text: string) {
    waitingCopy = text;
    navigator.clipboard?.writeText(text).then(
        () => {
            if (waitingCopy === text) waitingCopy = undefined;
        },
        () => {},
    );
}

for (const type of ["keydown", "pointerup"]) {
    window.addEventListener(
        type,
        () => {
            if (waitingCopy === undefined) return;
            window.addEventListener("copy", writeWaitingCopy, true);
            document.execCommand("copy");
            window.removeEventListener("copy", writeWaitingCopy, true);
        },
        true,
    );
}

/**
 * Sets the waiting copy as the page's own copy, in place of a view's selection, so focus stays where it is. A browser
 * fires the copy only where it then writes it, and if it still refuses, the copy waits on.
 */
function writeWaitingCopy(event: ClipboardEvent) {
    event.stopImmediatePropagation();
    event.preventDefault();
    event.clipboardData!.setData("text/plain", waitingCopy!);
    waitingCopy = undefined;
}

/**
 * Closes a PTY, whose failure, at once or in a promise it returns, the page hears, since the program has ended either
 * way.
 */
function close(pty: PTY) {
    (async () => pty.close())().catch(reportError);
}

/** Whether a control's number counts columns or rows. */
function count(value: unknown): value is number {
    return Number.isInteger(value) && (value as number) > 0;
}
