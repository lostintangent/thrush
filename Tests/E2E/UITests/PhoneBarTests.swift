import Foundation
import XCTest

/// Dogfoods ⌘↑ and ⌘↓ from a hardware keyboard on the iPhone over a real zsh with marks, upright and turned.
@MainActor final class PhoneBarTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")

    func testBar() throws {
        XCUIDevice.shared.appearance = .dark
        XCUIDevice.shared.orientation = .portrait
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_SERVER"])
        app.launchArguments = ["--endpoint", server, "--keyboard"]
        app.launch()
        defer { app.terminate() }
        Thread.sleep(forTimeInterval: 4)
        save("launched")
        for command in ["clear", "seq -f 'line %g' 1 6", "ls /nonexistent", "seq -f 'a %g' 1 40",
                        "seq -f 'b %g' 1 40", "seq -f 'c %g' 1 40"] {
            app.typeText(command + "\n")
            Thread.sleep(forTimeInterval: 0.8)
        }
        Thread.sleep(forTimeInterval: 1)
        save("latest")
        jump("portrait", [("up1", true), ("up2", true), ("down1", false), ("down2", false), ("down3", false)])

        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 2)
        save("landscape-latest")
        jump("landscape", [("up1", true), ("down1", false)])
        XCUIDevice.shared.orientation = .portrait
        Thread.sleep(forTimeInterval: 2)
        save("portrait-again")
    }

    private func jump(_ orientation: String, _ keys: [(String, Bool)]) {
        for (index, key) in keys.enumerated() {
            app.typeKey(key.1 ? XCUIKeyboardKey.upArrow : .downArrow, modifierFlags: .command)
            Thread.sleep(forTimeInterval: 0.45)
            save("\(orientation)-\(index)-\(key.0)")
            Thread.sleep(forTimeInterval: 1.4)
            if index == 0 { save("\(orientation)-\(index)-\(key.0)-faded") }
        }
    }

    private func save(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__bar-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
