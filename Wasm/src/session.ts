// The browser's end of the terminal protocol, which docs/protocol.md describes. A TerminalSession connects the view
// that shows it to a shell on a protocol server, with a WebSocket for each attachment. The protocol's SessionState
// decides what happens, the same state a native session drives, in an instance of session.wasm. The driver here
// hands it each event and performs the actions it returns with the socket, a timer and the view's terminal.

/** Whether a session can reach its shell. */
export type TerminalSessionStatus = "disconnected" | "full" | "connected" | "closed";

export interface TerminalSessionOptions {
    /**
     * Where the server takes terminal sockets, http, https, ws or wss, which may be relative to the page. The session
     * opens it as given, with the shell's ID and grid added to its query.
     */
    url: string | URL;
    /**
     * The shell's ID. Pass the same ID to come back to the same shell, after the page reloads too. A session with no
     * ID gets a shell that ends when its socket closes, as when the view is hidden or the network drops.
     */
    id?: string;
    /** Receives the session's status each time it changes. */
    onStatus?(status: TerminalSessionStatus): void;
}

/**
 * A shell on a protocol server, which a `TerminalView` shows. The view opens the session at the grid that fits it,
 * and the session holds a socket only while the view shows it. Disposing the view leaves the shell on the server,
 * which keeps it for a while, so a new view on the same ID comes back to it. A session with no ID has nothing to come
 * back to, so its shell ends with its socket.
 */
export class TerminalSession {
    readonly #driver: Driver;

    constructor(options: TerminalSessionOptions) {
        this.#driver = new Driver(options);
        drivers.set(this, this.#driver);
    }

    /**
     * Whether the session can reach its shell. It's disconnected while it connects or reconnects, while no view
     * shows it and after another client takes the shell. It's full while the server has every shell it allows open,
     * and it keeps trying and connects once one lets go. A closed session never reconnects.
     */
    get status(): TerminalSessionStatus {
        return this.#driver.status;
    }

    /** Ends the shell, even while no view shows the session, and closes the session. It never throws. */
    close() {
        this.#driver.close();
    }
}

/** The view that shows a session, which the session's driver changes. */
export interface View {
    /** Writes the program's output to the terminal, and returns the terminal's reply, if any. */
    write(bytes: Uint8Array): Uint8Array<ArrayBuffer> | undefined;
    resize(columns: number, rows: number): void;
    /** Starts over at a grid for the replay the driver writes next. */
    prepareReplay(columns: number, rows: number): void;
    /** Starts a new shell's screen at a grid, below the previous shell's in history. */
    startNewShell(columns: number, rows: number): void;
    /** The theme's appearance, for a program that asked to hear it, if any. */
    report(): Uint8Array<ArrayBuffer> | undefined;
    /** Shows where the session is, as each time it changes, and as it is when the view starts to show it. */
    status(status: Status): void;
}

/** Encodes what a person typed again, under the modes the program set by now. */
type Encode = () => Uint8Array<ArrayBuffer> | undefined;

/** What session.wasm exports. Wasm/Sources/ThrushWasmSession/Exports.swift numbers its events and actions. */
interface State {
    _initialize(): void;
    handle(event: number, x: number, y: number, z: number): void;
}

const enum Event {
    show,
    hide,
    opened,
    ready,
    binary,
    answer,
    exit,
    dropped,
    malformed,
    retry,
    input,
    fit,
    close,
}

/** SessionState's statuses, in its order. */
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

/** The module each session's state runs in, compiled as the page loads, so a session's state exists as it's made. */
let module: WebAssembly.Module;
/** Settles once session.wasm compiles. The view's module fetches thrush.wasm meanwhile, and awaits both. */
export const compiled = WebAssembly.compileStreaming(fetch(new URL("./session.wasm", import.meta.url))).then(
    (result) => void (module = result),
);

/** Each session's driver, which the view that shows it reaches it through. */
export const drivers = new WeakMap<TerminalSession, Driver>();

export class Driver {
    status: TerminalSessionStatus = "disconnected";
    /** SessionState's status, which the view shows. */
    #phase = Status.idle;
    /** The view that shows the session. */
    view: View | undefined;
    readonly #socketURL: (columns: number, rows: number) => string;
    readonly #hasID: boolean;
    readonly #onStatus: TerminalSessionOptions["onStatus"];
    readonly #state: State;
    /** Events and the bytes they carry, in order, until the state is free to take them. */
    readonly #events: [Event, number, number, number, Uint8Array<ArrayBuffer>?, Encode?][] = [];
    #handling = false;
    readonly #actions: number[][] = [];
    /** Typed input that waits for a shell. */
    #held: Encode[] = [];
    #socket: WebSocket | undefined;
    #retry: { attachment: number; timer: ReturnType<typeof setTimeout> } | undefined;

    constructor({ url, id, onStatus }: TerminalSessionOptions) {
        // The socket opens at the URL as given, with its own path and query kept, as a native session's does. The ID
        // escapes `+` and `&`, so a server reads it intact however it decodes a query.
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
        this.#hasID = id !== undefined;
        this.#onStatus = onStatus;
        const perform = (action: number, x: number, y: number, z: number) => this.#actions.push([action, x, y, z]);
        this.#state = new WebAssembly.Instance(module, { thrush: { perform } }).exports as unknown as State;
        this.#state._initialize();
    }

    /** Shows the session in its view at the grid that fits, which opens it there. */
    show(columns: number, rows: number) {
        this.view?.status(this.#phase);
        this.#handle(Event.fit, columns, rows);
        this.#handle(Event.show);
    }

    hide() {
        this.view = undefined;
        this.#handle(Event.hide);
    }

    fit(columns: number, rows: number) {
        this.#handle(Event.fit, columns, rows);
    }

    /** Takes a shell another client took back, as a person's click does. */
    reclaim() {
        this.#handle(Event.show, 1);
    }

    /** Input for the program, and for what a person typed, how to encode it again. */
    input(bytes: Uint8Array<ArrayBuffer>, encode?: Encode) {
        this.#handle(Event.input, bytes.length, encode ? 1 : 0, 0, bytes, encode);
    }

    close() {
        this.#handle(Event.close);
    }

    #handle(event: Event, x = 0, y = 0, z = 0, bytes?: Uint8Array<ArrayBuffer>, encode?: Encode) {
        this.#events.push([event, x, y, z, bytes, encode]);
        this.#drain();
    }

    /**
     * Hands the state each event in turn, and once it returns, performs the actions it decided on, before handing it
     * the next. An event that comes while an action is performed, as from an app that hears a status, waits its turn.
     */
    #drain() {
        if (this.#handling) return;
        this.#handling = true;
        try {
            for (let next; (next = this.#events.shift());) {
                const [event, x, y, z, bytes, encode] = next;
                this.#state.handle(event, x, y, z);
                for (const action of this.#actions.splice(0)) this.#perform(action, bytes, encode);
            }
        } finally {
            this.#handling = false;
        }
    }

    /**
     * Performs an action, numbered as Wasm/Sources/ThrushWasmSession/Exports.swift numbers them, with what the event
     * carried: a binary message, or input and how to encode it again.
     */
    #perform([action, x = 0, y = 0, z = 0]: number[], bytes?: Uint8Array<ArrayBuffer>, encode?: Encode) {
        const view = this.view;
        switch (action) {
            case 0: // connect
                this.#connect(x, this.#socketURL(y, z));
                break;
            case 1: // exitShell
                // It attaches as usual and sends exit once the socket opens. A shell with no ID ended with its socket.
                if (this.#hasID) this.#connect(x, this.#socketURL(y, z));
                else this.#handle(Event.exit, x);
                break;
            case 2: // disconnect
                this.#disconnect();
                break;
            case 3: // send
                this.#send(bytes);
                break;
            case 4: // hold
                this.#held.push(encode!);
                break;
            case 5: // drop
                break;
            case 6: // release
                // The program's modes by now decide each key's bytes.
                for (const encode of this.#held) this.#send(encode());
                this.#held = [];
                break;
            case 7: // discard
                this.#held = [];
                break;
            case 8: // reset, which a view does to its blank terminal as it would for a replay
            case 10: // prepareReplay
                view?.prepareReplay(x, y);
                break;
            case 9: // startNewShell
                view?.startNewShell(x, y);
                break;
            case 11: // write
                this.#send(view?.write(bytes!));
                break;
            case 12: // resizeTerminal
                view?.resize(x, y);
                break;
            case 13: // sendResize
                this.#socket?.send(JSON.stringify({ type: "resize", cols: x, rows: y }));
                break;
            case 14: // sendExit
                this.#socket?.send(JSON.stringify({ type: "exit" }));
                break;
            case 15: // report
                this.#send(view?.report());
                break;
            case 16: // wait
                this.#wait(x, y);
                break;
            case 17: // status
                this.#enter(x, y === 1);
        }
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
            const { type, resumed, cols, rows } = parse(data);
            if (type === "ready" && typeof resumed === "boolean") this.#handle(Event.ready, attachment, +resumed);
            else if (type === "resize" && count(cols) && count(rows))
                this.#handle(Event.answer, attachment, cols, rows);
            else if (type === "exit") this.#handle(Event.exit, attachment);
            else this.#handle(Event.malformed, attachment);
        };
        socket.onclose = ({ code }) => this.#handle(Event.dropped, attachment, code);
    }

    #disconnect() {
        const socket = this.#socket;
        this.#socket = undefined;
        if (!socket) return;
        socket.onopen = socket.onmessage = socket.onclose = null;
        // Anything sent before, such as an exit, goes out first.
        socket.close(1000);
    }

    #send(bytes: Uint8Array<ArrayBuffer> | undefined) {
        if (bytes?.length) this.#socket?.send(bytes);
    }

    /** Tries again after `milliseconds`, or at once when the page comes back into view, since a hidden page's timers slow. */
    #wait(milliseconds: number, attachment: number) {
        this.#retry = { attachment, timer: setTimeout(() => this.#handle(Event.retry, attachment), milliseconds) };
        document.addEventListener("visibilitychange", this.#visible);
    }

    readonly #visible = () => {
        if (document.visibilityState === "visible" && this.#retry) this.#handle(Event.retry, this.#retry.attachment);
    };

    /** Enters a status, `full` when the server turned the last socket away because it has every shell it allows. */
    #enter(next: Status, full: boolean) {
        if (next !== Status.waiting && this.#retry) {
            clearTimeout(this.#retry.timer);
            this.#retry = undefined;
            document.removeEventListener("visibilitychange", this.#visible);
        }
        this.#phase = next;
        this.view?.status(next);
        const reach = next === Status.connected ? "connected" : next >= Status.closing ? "closed" : "disconnected";
        const status = full ? "full" : reach;
        if (status === this.status) return;
        this.status = status;
        this.#onStatus?.(status);
    }
}

/** A control the server sent, or nothing for one that isn't JSON. */
function parse(text: string): { type?: unknown; resumed?: unknown; cols?: unknown; rows?: unknown } {
    try {
        return JSON.parse(text) ?? {};
    } catch {
        return {};
    }
}

/** Whether a control's number counts columns or rows. */
function count(value: unknown): value is number {
    return Number.isInteger(value) && (value as number) > 0;
}
