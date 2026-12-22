// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Thrush",
    platforms: [.macOS("27.0"), .iOS("27.2")],
    products: [
        .library(name: "Thrush", targets: ["Thrush"]),
        // A Mac app's own shells, which outlive its windows.
        .library(name: "ThrushServer", targets: ["ThrushServer"]),
    ],
    targets: [
        .target(name: "ThrushCore"),
        // The client's and the server's ends of the terminal protocol, as state machines that use only the standard library.
        .target(name: "ThrushProtocol", dependencies: ["ThrushCore"]),
        .target(name: "Thrush", dependencies: ["ThrushCore", "ThrushProtocol"]),
        // The end-to-end tests mount the sample app's window, which they compile from examples/swiftui through Sample.
        .executableTarget(name: "ThrushE2E", dependencies: ["Thrush", "ThrushFixtures"],
                          path: "Tests/E2E/App", exclude: ["Sample/Sample.swift"]),
        .testTarget(name: "ThrushTests", dependencies: ["Thrush", "ThrushCore", "ThrushFixtures"], exclude: ["Fonts"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
        // Each shell's script compiles in as bytes, so an app that runs the server carries no resource bundle.
        .target(name: "ThrushServer", dependencies: ["ThrushCore", "ThrushProtocol"],
                resources: [.embedInCode("Shells")]),
        // The server for development and the live checks, with an isolated home and any shell.
        .executableTarget(name: "thrush-server", dependencies: ["ThrushServer"]),
        .testTarget(name: "ThrushServerTests", dependencies: ["Thrush", "ThrushServer", "thrush-server"]),
        .target(
            name: "ThrushFixtures",
            dependencies: ["ThrushCore"],
            path: "Tests/Fixtures",
            exclude: ["reference"],
            resources: [.copy("recordings")]
        ),
        .executableTarget(name: "ThrushBench", dependencies: ["ThrushCore", "ThrushFixtures"],
                          path: "Benchmarks/ThrushBench"),
        .executableTarget(name: "ConformanceRunner", dependencies: ["ThrushCore", "ThrushFixtures"],
                          path: "Tests/Fixtures/reference/conformance/runner"),
        .testTarget(
            name: "ThrushConformanceTests",
            dependencies: ["ThrushCore", "ThrushFixtures"],
            resources: [.copy("Cases"), .copy("KnownGaps.json"), .copy("ReferenceDefects.json")]
        ),
        .executableTarget(name: "ThrushIntegration", dependencies: ["Thrush", "ThrushServer", "ThrushFixtures"],
                          path: "Tests/Integration/Client"),
        .testTarget(name: "ThrushCoreTests", dependencies: ["ThrushCore", "ThrushFixtures"]),
        .testTarget(name: "ThrushProtocolTests", dependencies: ["ThrushProtocol", "ThrushCore"]),
    ],
    swiftLanguageModes: [.v6]
)
