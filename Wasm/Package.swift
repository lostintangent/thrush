// swift-tools-version: 6.4
import PackageDescription

// ThrushCore built for WebAssembly with Embedded Swift, behind a few exports over linear memory. The core's
// sources are the repository's own, linked in unchanged. Two modules compile the same Exports.swift, each with
// only the exports its entry point calls, so neither carries code only the other runs. Two more drive the
// protocol's two ends, SessionState for a browser's sessions and HostState for a server's shells.
let module: [LinkerSetting] = [
    // The host calls the exports, and nothing runs at start.
    .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"]),
    // Embedded Swift links the standard library's Unicode tables only when asked, and these modules don't ask.
    // A String comparison, hash or Character walk that needs them fails to link here, rather than adding their
    // bytes to every page that loads a module.
]

let package = Package(
    name: "ThrushWasm",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "ThrushCore"),
        .target(name: "ThrushProtocol", dependencies: ["ThrushCore"]),
        // thrush.wasm, which `thrush` loads for a browser's views.
        .executableTarget(name: "ThrushWasmView", dependencies: ["ThrushCore"], swiftSettings: [.define("VIEW")],
                          linkerSettings: module),
        // The module `thrush/core` carries for a server's terminals.
        .executableTarget(name: "ThrushWasmCore", dependencies: ["ThrushCore"], swiftSettings: [.define("CORE")],
                          linkerSettings: module),
        // session.wasm, which `thrush` loads beside thrush.wasm for its TerminalSessions. It imports the driver's
        // `perform`, which takes the Extern feature.
        .executableTarget(name: "ThrushWasmSession", dependencies: ["ThrushProtocol"],
                          swiftSettings: [.enableExperimentalFeature("Extern")], linkerSettings: module),
        // The module `thrush/core` carries for its first TerminalHost, which imports `perform` the same way.
        .executableTarget(name: "ThrushWasmHost", dependencies: ["ThrushProtocol"],
                          swiftSettings: [.enableExperimentalFeature("Extern")], linkerSettings: module),
        // It links both modules' Exports.swift and makes the same calls natively, so the check can compare
        // their replies, replays and drawings with it byte for byte.
        .executableTarget(name: "NativeReplay", dependencies: ["ThrushCore"],
                          swiftSettings: [.define("VIEW"), .define("CORE")]),
    ]
)
