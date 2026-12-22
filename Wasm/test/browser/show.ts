// How the view and client checks show a client in a page, through the package as it ships.

import type {
    PTY,
    TerminalClient,
    TerminalClientOptions,
    TerminalTheme,
    TerminalView,
    TerminalViewOptions,
} from "../../src/index.ts";

/** The terminal's end of a client's PTY, which the program writes to. */
type Program = Parameters<NonNullable<TerminalClientOptions["pty"]>>[0];

/** What a check shows: the client's options and the view's, with an element or the style of one of its own. */
type Showing = Omit<TerminalClientOptions, "pty"> &
    Omit<Partial<TerminalViewOptions>, "client"> & {
        /** What `window.views` keeps it under. */
        name?: string;
        style?: Partial<CSSStyleDeclaration>;
        /** Opens the program's PTY, of which it need only give what the check looks at. */
        pty?(program: Program): Partial<PTY> | void | Promise<Partial<PTY>>;
    };

/** A view a check shows, and what its client did. */
interface Shown {
    readonly element: HTMLElement;
    readonly view: TerminalView;
    /** The program in the client's PTY, once it opens. */
    program?: Program;
    /** The input the client sent the program, a write at a time. */
    readonly sent: string[];
    /** The grid the client opened the PTY at, and each it asked it for. */
    readonly fits: [number, number][];
    /** What the app and the PTY heard, such as the title, the bell, find's matches and that it closed. */
    readonly told: unknown[][];
    /** Writes the program's output. */
    write(text: string): void;
    /** Disposes the view, closes its client and takes the element away. */
    close(): void;
}

declare global {
    interface Window {
        TerminalView: typeof TerminalView;
        TerminalTheme: typeof TerminalTheme;
        TerminalClient: typeof TerminalClient;
        /** The views the checks named. */
        views: Record<string, Shown>;
        /** Shows a client in a view. */
        show(showing: Showing): Shown;
        /** Waits for the views to draw. */
        settle(): Promise<void>;
        /** Waits until `condition` holds, or for `patience` milliseconds at most. */
        until(condition: () => boolean, patience?: number): Promise<void>;
        /** The pixels of a PNG in base64. */
        pixels(png: string): Promise<ImageData>;
    }
}

/** Puts in a page what its checks call there. */
export function prepare() {
    window.show = ({ name, element: given, style, pty, ...options }) => {
        const element = given ?? document.body.appendChild(document.createElement("div"));
        if (!given) Object.assign(element.style, { width: "240px", height: "64px", ...style });
        if (name && !given) element.id = name;
        const [sent, fits, told]: [string[], [number, number][], unknown[][]] = [[], [], []];
        const whole = (own: Partial<PTY> | void): PTY => ({
            write(bytes) {
                sent.push(new TextDecoder().decode(bytes));
                own?.write?.(bytes);
            },
            resize(columns, rows) {
                fits.push([columns, rows]);
                own?.resize?.(columns, rows);
            },
            close() {
                told.push(["closed"]);
                return own?.close?.();
            },
        });
        const heard = {
            onTitle: (title) => told.push(["title", title]),
            onWorkingDirectory: (url) => told.push(["directory", url]),
            onProgress: (progress) => told.push(["progress", progress ?? "none"]),
            onBell: () => told.push(["bell"]),
            onNotification: ({ title, body }) => told.push(["notification", title, body]),
            onCommandStart: () => told.push(["command"]),
            onCommandEnd: (status) => told.push(["ended", status ?? "none"]),
            onMatches: (count, current) => told.push(["matches", count, current]),
        } satisfies Showing;
        const client = new window.TerminalClient({
            ...heard,
            ...options,
            pty: options.url
                ? undefined
                : (program) => {
                      shown.program = program;
                      fits.push([program.columns, program.rows]);
                      const opened = pty?.(program);
                      return opened instanceof Promise ? opened.then(whole) : whole(opened);
                  },
        });
        const view = new window.TerminalView({ cursorBlinks: false, ...heard, ...options, element, client });
        const shown: Shown = {
            element,
            view,
            sent,
            fits,
            told,
            write: (text) => shown.program!.write(new TextEncoder().encode(text)),
            close() {
                view.dispose();
                view.client.close();
                if (!given) element.remove();
            },
        };
        if (name) window.views[name] = shown;
        return shown;
    };
    window.settle = () => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done())));
    window.until = async (condition, patience = Infinity) => {
        const start = performance.now();
        while (!condition() && performance.now() - start < patience) await new Promise((done) => setTimeout(done, 10));
    };
    window.pixels = async (png) => {
        const bytes = Uint8Array.from(atob(png), (character) => character.charCodeAt(0));
        const bitmap = await createImageBitmap(new Blob([bytes]));
        const context = new OffscreenCanvas(bitmap.width, bitmap.height).getContext("2d")!;
        context.drawImage(bitmap, 0, 0);
        return context.getImageData(0, 0, bitmap.width, bitmap.height);
    };
}
