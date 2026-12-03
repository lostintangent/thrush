import { type Core, input, output, start } from "./core.ts";
import module from "./module.js";

// Every terminal is a handle into one instance of ThrushCore's WebAssembly module, which shares its 4 GiB of
// memory among them. At the largest size, a screen and history styled cell by cell hold about 150 MiB, and
// their replay briefly needs about 550 MiB more.
const largest = 2048;
let instance: Core | undefined;
const terminals = new FinalizationRegistry((handle: number) => instance!.thrush_dispose(handle));

/**
 * A terminal without a display, for a server that keeps a program's screen while no client shows it.
 * Write the program's output to it, and it keeps the screen, history and modes as a terminal would.
 * Its replay redraws them on a client that attaches later.
 *
 * Every terminal lives in one instance of ThrushCore's WebAssembly module, which starts with the first.
 */
export class Terminal {
    #handle: number;

    /** A blank terminal of `columns` by `rows`, each from 1 to 2,048. */
    constructor(columns: number, rows: number) {
        checkSize(columns, rows);
        this.#handle = core().thrush_new(columns, rows);
        terminals.register(this, this.#handle, this);
    }

    /**
     * Writes a program's output to this terminal, and returns its reply, the bytes that answer any
     * queries in it, such as a cursor position request, or `undefined` when it asks nothing. A client
     * that receives the same output answers it too, so send each reply to the program, in order, only
     * for output no client receives. Characters and escape sequences can span writes.
     */
    write(bytes: Uint8Array): Uint8Array | undefined {
        const handle = this.#live();
        if (!(bytes instanceof Uint8Array)) throw new TypeError("Write a terminal's output as a Uint8Array.");
        const thrush = core();
        input(thrush, bytes);
        const length = thrush.thrush_write(handle, bytes.length);
        return length === 0 ? undefined : output(thrush, length);
    }

    /** Resizes the grid, reflowing history at soft wraps. Give the program's PTY the same size. */
    resize(columns: number, rows: number) {
        const handle = this.#live();
        checkSize(columns, rows);
        core().thrush_resize(handle, columns, rows);
    }

    /** The bytes that redraw this terminal's screen, history and modes on a blank one of the same size. */
    replay(): Uint8Array {
        const handle = this.#live();
        const thrush = core();
        return output(thrush, thrush.thrush_replay(handle));
    }

    /** Frees this terminal now, rather than when it's collected. Its other methods throw afterward. */
    dispose() {
        if (this.#handle < 0) return;
        terminals.unregister(this);
        core().thrush_dispose(this.#handle);
        this.#handle = -1;
    }

    #live(): number {
        if (this.#handle < 0) throw new Error("This terminal was disposed.");
        return this.#handle;
    }
}

function checkSize(columns: number, rows: number) {
    const fits = (count: number) => Number.isInteger(count) && count >= 1 && count <= largest;
    if (!fits(columns) || !fits(rows)) {
        throw new RangeError(
            `A terminal is 1 to ${largest} columns by 1 to ${largest} rows, not ${columns} by ${rows}.`,
        );
    }
}

/** Starts the module the first time a terminal needs it, synchronously from the bytes it carries. */
function core(): Core {
    if (instance) return instance;
    const text = atob(module);
    const bytes = new Uint8Array(text.length);
    for (let index = 0; index < text.length; index++) bytes[index] = text.charCodeAt(index);
    instance = start(new WebAssembly.Module(bytes));
    return instance;
}
