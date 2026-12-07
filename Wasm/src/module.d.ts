// thrush/core's WebAssembly modules in base64 and the shells' scripts, which Wasm/build.ts writes beside the package's
// code.

/** ThrushCore, for each Terminal. */
export declare const core: string;
/** The protocol's ServerState, for each TerminalServer. */
export declare const server: string;
/** Each shell's script from Sources/ThrushServer/Shells, by the shell's name. */
export declare const shells: Readonly<Record<string, string>>;
