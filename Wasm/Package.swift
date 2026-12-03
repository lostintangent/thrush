// swift-tools-version: 6.4
import PackageDescription

// ThrushCore built for WebAssembly with Embedded Swift, behind a few exports over linear memory.
// The core's sources are the repository's own, linked in unchanged.
let package = Package(
    name: "ThrushWasm",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "ThrushCore"),
        .executableTarget(
            name: "ThrushWasm",
            dependencies: ["ThrushCore"],
            linkerSettings: [
                // The host calls the exports, and nothing runs at start.
                .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor"]),
                // Embedded Swift links the standard library's Unicode tables only when asked, and this module
                // doesn't ask. A String comparison, hash or Character walk that needs them fails to link here,
                // rather than adding their bytes to every page that loads the module.
            ]
        ),
        // It links the module's Exports.swift and makes the same calls natively, so the check can compare
        // both builds' replies, replays and drawings byte for byte.
        .executableTarget(name: "NativeReplay", dependencies: ["ThrushCore"]),
    ]
)
