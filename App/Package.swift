// swift-tools-version: 6.4
import PackageDescription

// Thrush for Mac takes Thrush as any app would, through its library products alone.
let package = Package(
    name: "ThrushApp",
    platforms: [.macOS("27.0")],
    dependencies: [.package(name: "thrush", path: "..")],
    targets: [
        // The library's module is Thrush, so the app's is ThrushApp, and its bundle names the executable Thrush.
        .executableTarget(name: "ThrushApp", dependencies: [
            .product(name: "Thrush", package: "thrush"),
            .product(name: "ThrushServer", package: "thrush"),
        ]),
        .testTarget(name: "ThrushAppTests", dependencies: ["ThrushApp"]),
    ],
    swiftLanguageModes: [.v6]
)
