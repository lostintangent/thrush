import Foundation
import XCTest

/// Dogfoods ⌘↑ and ⌘↓ from a hardware keyboard on the iPhone over a real zsh with marks, upright and turned. Every key
/// is a hardware key, since the terminal's input view is hidden from accessibility, so XCUITest's typeText finds
/// nothing focused to type into.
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
        // Commands that need no Shift, since each character is one key.
        for command in ["clear", "seq 1 6", "ls /nonexistent", "seq 101 140", "seq 201 240", "seq 301 340"] {
            type(command)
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

    /// Types a command and Return on the hardware keyboard, one key at a time.
    private func type(_ command: String) {
        for character in command {
            app.typeKey(character == " " ? XCUIKeyboardKey.space.rawValue : String(character), modifierFlags: [])
        }
        app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
    }

    private func save(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__bar-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
