import AppKit
import XCTest

/// Finds in the log test's history with real keys in the packaged Mac end-to-end test app. ⌘F opens the find bar
/// with its field holding the keyboard, typing reveals the newest match up in history, Return goes to an older one,
/// and Esc ends find with that match selected and the keyboard back in the terminal, so ⌘C copies the match.
@MainActor final class MacFindTests: XCTestCase {
    private static let query = "unit-042"
    private var app: XCUIApplication!

    func testDarkFind() throws { try find(appearance: "dark") }

    private func find(appearance: String) throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_E2E_APP"])))
        app.launchArguments = ["--test", "log", "--appearance", appearance,
                               "--endpoint", try XCTUnwrap(env["THRUSH_CAPTURE_ENDPOINT"])]
        app.launch()
        defer { app.terminate() }
        let terminal = app.textViews.firstMatch
        XCTAssertTrue(showing(terminal, "1030  compile"), "The log should reach its last unit. \(app.debugDescription)")

        app.typeKey("f", modifierFlags: .command)
        let field = app.searchFields["terminal.find.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(focused(field), "⌘F should give the find field the keyboard.")
        save("open", appearance)

        // The newest match is unit 429's, far up in history, so typing reveals it.
        field.typeText(Self.query)
        XCTAssertTrue(showing(terminal, "0429  compile"), "Typing should reveal the newest match.")
        XCTAssertFalse(terminal.value as? String ?? "" ~= "1030  compile")
        save("typed", appearance)
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(showing(terminal, "0428  compile"), "Return should go up to the next match.")
        save("next", appearance)

        field.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Esc should close the find bar.")
        XCTAssertTrue(focused(terminal), "Ending find should give the terminal the keyboard back.")
        NSPasteboard.general.clearContents()
        app.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.query, "Ending find should select the match.")
        save("ended", appearance)
    }

    /// Waits up to 20 s for the terminal's visible text to hold `text`.
    private func showing(_ terminal: XCUIElement, _ text: String) -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if (terminal.value as? String)?.contains(text) == true { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func focused(_ element: XCUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if element.value(forKey: "hasKeyboardFocus") as? Bool == true { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func save(_ name: String, _ appearance: String) {
        let attachment = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                       uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__find-mac-\(appearance)-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private func ~= (text: String, part: String) -> Bool { text.contains(part) }
