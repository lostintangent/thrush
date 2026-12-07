// swift-tools-version: 6.4
import PackageDescription

// ThrushCore built for WebAssembly with Embedded Swift, behind a few exports over linear memory. The core's
// sources are the repository's own, linked in unchanged. Two modules compile the same Exports.swift, each with
// only the exports its entry point calls. The view also drives its clients. A third module starts only when
// a server makes a host.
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
        .executableTarget(name: "ThrushWasmView", dependencies: ["ThrushCore", "ThrushProtocol"],
                          swiftSettings: [.define("VIEW"), .enableExperimentalFeature("Extern")],
                          linkerSettings: module),
        // The module `thrush/core` carries for a server's terminals.
        .executableTarget(name: "ThrushWasmCore", dependencies: ["ThrushCore"], swiftSettings: [.define("CORE")],
                          linkerSettings: module),
        // The module `thrush/core` carries for its first TerminalServer, which imports `perform` the same way.
        .executableTarget(name: "ThrushWasmServer", dependencies: ["ThrushProtocol"],
                          swiftSettings: [.enableExperimentalFeature("Extern")], linkerSettings: module),
        // It links both modules' Exports.swift and makes the same calls natively, so the check can compare
        // their replies, replays and drawings with it byte for byte.
        .executableTarget(name: "NativeReplay", dependencies: ["ThrushCore"],
                          swiftSettings: [.define("VIEW"), .define("CORE")]),
    ]
)
