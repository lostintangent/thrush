// The page that shows Thrush's browser view, as the thrush package ships it, at 200 × 60 in Menlo. The page is the
// program, which echoes what a key types.

import { TerminalClient, TerminalView } from "thrush";
import { start } from "./page.ts";

start((echo) => {
    const element = document.getElementById("terminal")!;
    // The view fits its grid to its element, which stays hidden until it's sized to fit 200 × 60, so the program opens
    // at that grid.
    element.style.display = "none";
    /** Writes the program's output once the client connects, and what the page writes before then waits for it. */
    let output: ((bytes: Uint8Array) => void) | undefined, opened: typeof output;
    const waiting: (() => void)[] = [];
    const client = new TerminalClient({
        pty: (terminal) => {
            const { columns, rows } = terminal;
            if (columns !== 200 || rows !== 60) throw new Error(`The page fits ${columns} × ${rows}, not 200 × 60.`);
            opened = (bytes) => terminal.write(bytes);
            // A program hears its input a moment after it's sent, once the client has sent it.
            return { write: (bytes) => queueMicrotask(() => echo(bytes)), resize() {}, close() {} };
        },
        onStatus: (status) => {
            if (status !== "connected") return;
            output = opened;
            for (const write of waiting.splice(0)) write();
        },
    });
    const view = new TerminalView({ element, client, fontFamily: "Menlo", fontSize: 13, blinksCursor: false });
    // Half a cell to spare: 200.5 of the font's digits across and 60.5 rows down, each row a whole number of device
    // pixels, inside the view's padding of 12 px at the sides and 10 at the top and bottom.
    const row = Math.round(view.fontSize * view.lineHeight * devicePixelRatio) / devicePixelRatio;
    Object.assign(element.style, {
        display: "",
        font: `${view.fontSize}px ${view.fontFamily}`,
        width: "calc(200.5ch + 24px)",
        height: `${60.5 * row + 20}px`,
    });
    const write = (bytes: Uint8Array, parsed?: () => void) => {
        if (!output) return void waiting.push(() => write(bytes, parsed));
        output(bytes);
        parsed?.();
    };
    return {
        write,
        // A full reset clears both screens and history, so each run starts from an empty terminal.
        reset: () => write(new TextEncoder().encode("\x1bc")),
        focus: () => view.focus(),
    };
});
