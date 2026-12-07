import AppKit
import XCTest

/// Takes what the shell's command marks give Thrush for Mac: marks on tabs nobody is looking at, for a long command that
/// finishes, one that fails, the bell and a program's notification, each of which goes as its tab comes in front, and
/// Select Output.
@MainActor final class NotificationsTests: XCTestCase {
    private var app: XCUIApplication!

    func testMarks() throws {
        try launch()
        defer { app.terminate() }

        // Four tabs start something that ends a moment later, and a fifth after them is the one in front by then. The
        // server's zsh marks each command's start and end itself.
        for command in ["sleep 14",
                        "sleep 6; false",
                        "sleep 6; printf '\\a'",
                        "sleep 6; printf '\\e]9;Build finished\\a'"] {
            app.typeKey("t", modifierFlags: .command)
            app.typeText(command + "\n")
        }
        app.typeKey("t", modifierFlags: .command)

        let bells = app.images.matching(NSPredicate(format: "label == 'Bell'"))
        XCTAssertTrue(wait(timeout: 10) { bells.count == 2 && self.app.images["Failed"].exists },
                      "The bell, a program's notification and a failed command should mark their tabs. \(app.debugDescription)")
        XCTAssertTrue(app.images["Finished"].waitForExistence(timeout: 15),
                      "A command that ran for 10 s should mark its tab as it finishes. \(app.debugDescription)")
        save("marks")
        save("marks-screen", screen: true)

        // The tab before this one posted a notification, and its mark goes as it comes in front.
        app.typeKey("[", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { bells.count == 1 }, "A tab's mark should go as it comes in front. \(app.debugDescription)")
        save("seen")

        for _ in 0..<5 { app.typeKey("w", modifierFlags: .command) }
    }

    /// ⇧⌘A selects the last command's output, below its command line, which ⌘C then copies.
    func testSelectOutput() throws {
        try launch()
        defer { app.terminate() }
        let focused = app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        XCTAssertTrue(focused.waitForExistence(timeout: 20), "The terminal should have the keyboard. \(app.debugDescription)")
        app.typeText("printf 'one\\ntwo\\n'; echo three-$((2 * 2))\n")
        NSPasteboard.general.clearContents()
        let copied = { NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        // The command finishes a moment after it's typed, so select and copy until its output is there.
        XCTAssertTrue(wait {
            app.typeKey("a", modifierFlags: [.command, .shift])
            app.typeKey("c", modifierFlags: .command)
            return copied() == "one\ntwo\nthree-4"
        }, "Select Output should take the command's output alone, not \(copied() ?? "nothing").")
        save("selected-output")
    }

    private func launch() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    private func save(_ name: String, screen: Bool = false) {
        Thread.sleep(forTimeInterval: 0.4)
        let shot = screen ? XCUIScreen.main.screenshot() : app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-notifications-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
