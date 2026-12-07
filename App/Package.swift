// swift-tools-version: 6.4
import PackageDescription

// Thrush for Mac takes Thrush as any app would, through its library products alone.
let package = Package(
    name: "ThrushApp",
    platforms: [.macOS("27.0")],
    dependencies: [.package(name: "thrush", path: "..")],
    targets: [
        // The library's module is Thrush, so the app's is ThrushApp. Its executable is ThrushDesktop, as its bundle ID
        // is, and its bundle names the executable Thrush.
        .target(name: "ThrushApp", dependencies: [
            .product(name: "Thrush", package: "thrush"),
            .product(name: "ThrushServer", package: "thrush"),
        ]),
        .executableTarget(name: "ThrushDesktop", dependencies: [
            "ThrushApp",
            .product(name: "ThrushServer", package: "thrush"),
        ], path: "Sources/Main"),
        // The same app with its benchmark, which plays every motion and times its frames, so Thrush.app ships none of it.
        .executableTarget(name: "ThrushAppBench", dependencies: [
            "ThrushApp",
            .product(name: "Thrush", package: "thrush"),
            .product(name: "ThrushServer", package: "thrush"),
        ], path: "Benchmarks"),
        .testTarget(name: "ThrushAppTests", dependencies: ["ThrushApp", "ThrushAppBench"]),
    ],
    swiftLanguageModes: [.v6]
)
