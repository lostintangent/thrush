// thrush/core's WebAssembly modules in base64 and the shells' scripts, which Wasm/build.ts writes beside the package's
// code.

/** ThrushCore, for each Terminal. */
export declare const core: string;
/** The protocol's HostState, for each TerminalHost. */
export declare const host: string;
/** Each shell's script from Sources/ThrushHost/Shells, by the shell's name. */
export declare const shells: Readonly<Record<string, string>>;
