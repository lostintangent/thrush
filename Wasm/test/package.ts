import { Terminal } from "thrush";
import type { TerminalView, TerminalViewOptions } from "thrush/web";

// Checks the installed package as Bun, Node and a Bun-compiled binary run it, and as TypeScript
// reads its declarations.

const text = (value: string) => new TextEncoder().encode(value);

function same(actual: Uint8Array | undefined, expected: Uint8Array | undefined, what: string) {
    // A byte array's string lists its bytes.
    if (String(actual) === String(expected)) return;
    throw new Error(`${what}: ${actual ? JSON.stringify(new TextDecoder().decode(actual)) : "undefined"}`);
}

function fails(action: () => unknown, kind: typeof Error, what: string) {
    try {
        action();
    } catch (error) {
        if (error instanceof Error && error.constructor === kind) return;
        throw error;
    }
    throw new Error(`${what} didn't throw a ${kind.name}`);
}

const terminal = new Terminal(80, 24);
same(terminal.write(text("\x1b[1;31mhello\r\nworld")), undefined, "Text gets no reply");
same(terminal.write(text("\x1b[6n")), text("\x1b[2;6R"), "A cursor position request");

// A replay redraws a terminal on a blank one of the same size, which then replays the same bytes.
const redraw = (source: Terminal, columns: number, rows: number) => {
    const client = new Terminal(columns, rows);
    same(client.write(source.replay()), undefined, "A replay gets no reply");
    same(client.replay(), source.replay(), `A replay at ${columns} by ${rows}`);
    return client;
};
redraw(terminal, 80, 24);
terminal.resize(3, 24);
redraw(terminal, 3, 24);

// A disposed terminal stays inert, even after another takes its place in the module.
terminal.dispose();
terminal.dispose();
const next = redraw(new Terminal(40, 10), 40, 10);
fails(() => terminal.write(text("x")), Error, "Writing to a disposed terminal");
fails(() => terminal.resize(80, 24), Error, "Resizing a disposed terminal");
fails(() => terminal.replay(), Error, "Replaying a disposed terminal");
redraw(next, 40, 10);

for (const [columns, rows] of [
    [0, 24],
    [80, 1.5],
    [2049, 24],
    [80, NaN],
]) {
    fails(() => new Terminal(columns, rows), RangeError, `A ${columns} by ${rows} terminal`);
    fails(() => next.resize(columns, rows), RangeError, `Resizing to ${columns} by ${rows}`);
}
fails(() => next.write("text" as unknown as Uint8Array), TypeError, "Writing a string");
console.log(`thrush works in ${navigator.userAgent}`);

/** What a page does with thrush/web, whose module needs a page, so this only type-checks it. */
export function mount(view: TerminalView, element: HTMLElement): TerminalViewOptions["onFit"] {
    view.mount(element);
    return (columns, rows) => view.resize(columns, rows);
}
