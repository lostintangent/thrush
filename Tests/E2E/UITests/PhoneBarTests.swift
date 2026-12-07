import Foundation
import XCTest

/// Dogfoods ⌘↑ and ⌘↓ from a hardware keyboard on the iPhone over a real zsh with marks, upright and turned. The runner
/// types every key on the Mac into Simulator with its hardware keyboard connected, the way a keyboard reaches a phone,
/// since XCUITest only types into an element accessibility reports as focused. This records what the phone shows.
@MainActor final class PhoneBarTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")

    func testBar() throws {
        XCUIDevice.shared.appearance = .dark
        XCUIDevice.shared.orientation = .portrait
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_SERVER"])
        app.launchArguments = ["--endpoint", server, "--keyboard"]
        app.launch()
        defer { app.terminate() }
        Thread.sleep(forTimeInterval: 3)
        // The runner starts typing once it sees this frame.
        save("launched")
        let start = Date()
        var index = 0
        var turned = false
        while Date().timeIntervalSince(start) < 60 {
            if !turned, Date().timeIntervalSince(start) > 40 {
                XCUIDevice.shared.orientation = .landscapeLeft
                turned = true
            }
            save(String(format: "frame-%03d", index))
            index += 1
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCUIDevice.shared.orientation = .portrait
    }

    private func save(_ name: String) {
        let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__bar-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
