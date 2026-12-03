// ThrushCore's WebAssembly module, whose exports Wasm/Sources/ThrushWasm/Exports.swift documents. Bytes cross
// through its memory: a call copies a chunk or a theme into its input buffer, and reads a reply, a replay, a
// layout or a drawing from its output buffer.

/** The module's exports. A handle names a terminal, and a count is bytes or 32-bit words. */
export interface Core {
    readonly memory: WebAssembly.Memory;
    _initialize(): void;
    thrush_new(columns: number, rows: number): number;
    thrush_dispose(handle: number): void;
    thrush_input(count: number): number;
    thrush_output(): number;
    thrush_write(handle: number, count: number): number;
    thrush_resize(handle: number, columns: number, rows: number): void;
    thrush_replay(handle: number): number;
    thrush_layout(
        handle: number,
        width: number,
        height: number,
        inset: number,
        scale: number,
        pointSize: number,
        lineHeight: number,
        paddingX: number,
        paddingY: number,
        advance: number,
        ascent: number,
        xHeight: number,
        ascender: number,
        underlinePosition: number,
        underlineThickness: number,
        boxStroke: number,
    ): number;
    thrush_theme(handle: number): void;
    thrush_default_theme(dark: number): number;
    thrush_draw(handle: number, focused: number): number;
    thrush_reset_rows(handle: number): void;
}

/** Starts an instance of the module. */
export function start(module: WebAssembly.Module): Core {
    const wasi = {
        // The one system call ThrushCore makes, to seed hashing.
        random_get(pointer: number, length: number) {
            crypto.getRandomValues(new Uint8Array(core.memory.buffer, pointer, length));
            return 0;
        },
    };
    const core = new WebAssembly.Instance(module, { wasi_snapshot_preview1: wasi }).exports as unknown as Core;
    core._initialize();
    return core;
}

/** Copies `bytes` into the input buffer. */
export function input(core: Core, bytes: Uint8Array) {
    // Making room can grow the memory, which replaces its buffer.
    const start = core.thrush_input(bytes.length);
    new Uint8Array(core.memory.buffer, start, bytes.length).set(bytes);
}

/** A copy of the first `length` bytes of the output buffer. */
export function output(core: Core, length: number): Uint8Array {
    // The first call that names the output buffer makes it, which can grow the memory too.
    const start = core.thrush_output();
    return new Uint8Array(core.memory.buffer, start, length).slice();
}

/** The first `count` words of the output buffer, in place, until the next call into the module. */
export function words(core: Core, count: number): Uint32Array {
    const start = core.thrush_output();
    return new Uint32Array(core.memory.buffer, start, count);
}
