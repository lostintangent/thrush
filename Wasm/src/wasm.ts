// ThrushCore's WebAssembly modules, whose exports Wasm/Sources/ThrushWasmView/Exports.swift documents. Bytes cross
// through a module's memory: a call copies a chunk, a key, text or a theme into its input buffer, and reads a reply,
// input for the program, a replay, a layout or a frame from its output buffer.

/**
 * The exports both modules have. A handle names a terminal, and a count is bytes or 32-bit words. A boolean crosses
 * as 1 or 0, which WebAssembly makes of it.
 */
export interface Exports {
    readonly memory: WebAssembly.Memory;
    _initialize(): void;
    thrush_new(columns: number, rows: number, historyLimit: number): number;
    thrush_dispose(handle: number): void;
    thrush_input(count: number): number;
    thrush_output(): number;
    thrush_write(handle: number, count: number): number;
    thrush_resize(handle: number, columns: number, rows: number): void;
}

/** The exports of the module `thrush/core` carries, for a server's terminals. */
export interface CoreExports extends Exports {
    thrush_replay(handle: number): number;
    thrush_keeps_prompt_rows(handle: number): number;
}

/** The exports of thrush.wasm, the module `thrush` loads for a browser's views. */
export interface ViewExports extends Exports {
    client_new(command: boolean, paces: boolean): number;
    client_dispose(handle: number): void;
    client_handle(handle: number, event: number, x: number, y: number, z: number): void;
    client_command(handle: number): number;
    thrush_layout(
        handle: number,
        width: number,
        height: number,
        inset: number,
        scale: number,
        paddingTop: number,
        paddingRight: number,
        paddingBottom: number,
        paddingLeft: number,
        pointSize: number,
        lineHeight: number,
        advance: number,
        ascent: number,
        xHeight: number,
        ascender: number,
        underlinePosition: number,
        underlineThickness: number,
        boxStroke: number,
    ): number;
    thrush_theme(handle: number): number;
    thrush_default_theme(dark: boolean): number;
    thrush_selection_foreground(handle: number): number;
    thrush_frame(
        handle: number,
        marksLinks: boolean,
        showsCursor: boolean,
        focused: boolean,
        time: number,
        cursorBlinks: boolean,
        cursorShape: number,
        reducesMotion: boolean,
        accent: number,
    ): number;
    thrush_next_frame(handle: number, time: number): number;
    thrush_restart_cursor_blink(handle: number, time: number): number;
    thrush_reset(handle: number, columns: number, rows: number, newShell: boolean, historyLimit: number): void;
    thrush_report(handle: number): number;
    thrush_changes(handle: number): number;
    thrush_shows_prompt(handle: number): number;
    thrush_at_prompt(handle: number): number;
    thrush_bells(handle: number): number;
    thrush_notifications(handle: number): number;
    thrush_commands(handle: number): number;
    thrush_last_commands(handle: number, count: number): number;
    thrush_screen_text(handle: number): number;
    thrush_copied(handle: number): number;
    thrush_reset_rows(handle: number): void;
    thrush_stop_blinking(handle: number): void;
    thrush_forget_view(handle: number): void;
    thrush_scroll_to(handle: number, position: number): void;
    thrush_rest(handle: number): number;
    thrush_end_scroll(handle: number): void;
    thrush_scroll_to_latest(handle: number): void;
    thrush_land_on_command(handle: number, older: boolean): number;
    thrush_key(handle: number, key: number, modifiers: number): number;
    thrush_character_key(handle: number, scalar: number, shifted: number, modifiers: number): number;
    thrush_line_key(handle: number, end: boolean, shift: boolean): number;
    thrush_text(handle: number, count: number, paste: boolean): number;
    thrush_focus(handle: number, focused: boolean): number;
    thrush_program_listens(handle: number, listens: boolean): void;
    thrush_pointer(
        handle: number,
        event: number,
        button: number,
        clicks: number,
        modifiers: number,
        x: number,
        y: number,
    ): number;
    thrush_pointer_shape(handle: number): number;
    thrush_wheel(handle: number, distance: number, modifiers: number, x: number, y: number): number;
    thrush_link(handle: number, x: number, y: number): number;
    thrush_selected_text(handle: number): number;
    thrush_glow_copy(handle: number): void;
    thrush_find(handle: number, count: number, flags: number): void;
    thrush_end_find(handle: number): void;
}

/** The actions the view's module performs during a client's `client_handle`, which its driver takes right after. */
export const actions: [number, number, number, number][] = [];

/** Starts thrush.wasm, which adds each action it performs to `actions`. */
export function startView(module: WebAssembly.Module): ViewExports {
    const perform = (action: number, x: number, y: number, z: number) => actions.push([action, x, y, z]);
    return start<ViewExports>(module, { thrush: { perform } });
}

/** Starts an instance of a module, with any imports it has besides the system call. */
export function start<T extends { readonly memory: WebAssembly.Memory; _initialize(): void }>(
    module: WebAssembly.Module,
    imports: WebAssembly.Imports = {},
): T {
    const wasi = {
        // The one system call ThrushCore makes, to seed hashing.
        random_get(pointer: number, length: number) {
            crypto.getRandomValues(new Uint8Array(core.memory.buffer, pointer, length));
            return 0;
        },
    };
    const core = new WebAssembly.Instance(module, { ...imports, wasi_snapshot_preview1: wasi }).exports as unknown as T;
    core._initialize();
    return core;
}

/** Compiles a module from the base64 `thrush/core` carries it in, which Bun and Node decode themselves. */
export function compile(base64: string): WebAssembly.Module {
    return new WebAssembly.Module(Buffer.from(base64, "base64"));
}

// Every terminal is a handle into one instance of a module, which shares its 4 GiB of memory among them. At
// the largest size, a screen and history styled cell by cell hold about 150 MiB, and their replay briefly needs
// about 550 MiB more.
const largest = 2048;

/** The rows of history a terminal keeps unless it's given another limit. */
export const defaultHistoryLimit = 1000;

/** Throws unless a terminal can keep `historyLimit` rows of history. */
export function checkHistoryLimit(historyLimit: number) {
    if (!Number.isInteger(historyLimit) || historyLimit < 0 || historyLimit > 10_000) {
        throw new RangeError(`A terminal keeps 0 to 10,000 rows of history, not ${historyLimit}.`);
    }
}

/** Throws unless a terminal can be `columns` by `rows`. */
export function checkSize(columns: number, rows: number) {
    const fits = (count: number) => Number.isInteger(count) && count >= 1 && count <= largest;
    if (!fits(columns) || !fits(rows)) {
        throw new RangeError(
            `A terminal is 1 to ${largest} columns by 1 to ${largest} rows, not ${columns} by ${rows}.`,
        );
    }
}

/** The UTF-8 decoder and encoder every part of the package shares. */
export const decoder = new TextDecoder(),
    encoder = new TextEncoder();

/** Copies `bytes` into the input buffer. */
export function input(core: Exports, bytes: Uint8Array) {
    // Making room can grow the memory, which replaces its buffer.
    const start = core.thrush_input(bytes.length);
    new Uint8Array(core.memory.buffer, start, bytes.length).set(bytes);
}

/** A copy of the first `length` bytes of the output buffer. */
export function output(core: Exports, length: number): Uint8Array<ArrayBuffer> {
    // The first call that names the output buffer makes it, which can grow the memory too.
    const start = core.thrush_output();
    return new Uint8Array(core.memory.buffer, start, length).slice();
}

/** The text in the `length` bytes at `offset` in the output buffer, decoded where it lies. */
export function outputText(core: Exports, length: number, offset = 0) {
    if (!length) return "";
    // Naming the output buffer comes before reading the memory, since making it can grow the memory.
    const start = core.thrush_output();
    return decoder.decode(new Uint8Array(core.memory.buffer, start + offset, length));
}

/** The first `count` words of the output buffer, in place, until the next call into the module. */
export function words(core: Exports, count: number): Uint32Array<ArrayBuffer> {
    const start = core.thrush_output();
    return new Uint32Array(core.memory.buffer, start, count);
}
