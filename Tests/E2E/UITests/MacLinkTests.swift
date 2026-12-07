import AppKit
import XCTest

/// Opens a web link Claude Code's trust prompt sends through real clicks in the packaged Mac end-to-end test app.
/// ⌘ engages the link under the pointer, a ⌘-click opens it in the default browser, and its right-click menu
/// copies it. Then it finds a word in the prompt with real keys.
@MainActor final class MacLinkTests: XCTestCase {
    private static let guide = "Security guide"
    private static let destination = "https://code.claude.com/docs/en/security"
    private var app: XCUIApplication!

    func testDarkLinks() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_E2E_APP"])))
        app.launchArguments = ["--test", "log", "--appearance", "dark",
                               "--endpoint", try XCTUnwrap(env["THRUSH_CAPTURE_ENDPOINT"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        Thread.sleep(forTimeInterval: 4)
        func note(_ name: String) {
            save(window.screenshot(), name, "dark")
            NSPasteboard.general.clearContents()
            app.typeKey("c", modifierFlags: .command)
            let text = NSPasteboard.general.string(forType: .string) ?? "<nothing copied>"
            let attachment = XCTAttachment(string: "window: \(window.frame)\n" + text)
            attachment.name = "thrush-e2e__links-mac-dark-\(name)-text__"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        save(window.screenshot(), "edge-0-start", "dark")
        let middle = window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6))
        // Held above the window, past the rows' top.
        middle.click(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -40)), withVelocity: .default, thenHoldForDuration: 2.0)
        note("edge-1-top")
        // Held below the window, past the rows' bottom, back toward the latest.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).click(forDuration: 0.05,
            thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 1)).withOffset(CGVector(dx: 0, dy: 20)),
            withVelocity: .default, thenHoldForDuration: 0.6)
        note("edge-2-bottom")
        // Just inside the window's top edge, slowly.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).click(forDuration: 0.05,
            thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: 3)),
            withVelocity: .default, thenHoldForDuration: 1.5)
        note("edge-3-titlebar")
    }

    func unusedLinks() throws { try capture(appearance: "dark") }

    private func capture(appearance: String) throws {
        let env = ProcessInfo.processInfo.environment
        let opener = try XCTUnwrap(NSWorkspace.shared.urlForApplication(toOpen: URL(string: Self.destination)!))
        let browser = XCUIApplication(bundleIdentifier: try XCTUnwrap(Bundle(url: opener)?.bundleIdentifier))
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_E2E_APP"])))
        app.launchArguments = ["--test", "links", "--appearance", appearance,
                               "--endpoint", try XCTUnwrap(env["THRUSH_CAPTURE_ENDPOINT"])]
        app.launch()
        defer { app.terminate() }
        let guide = link(Self.guide)
        XCTAssertTrue(guide.waitForExistence(timeout: 20), app.debugDescription)
        save(app.windows.firstMatch.screenshot(), "rest", appearance)

        // ⌘ engages the link under the pointer.
        center(of: guide).hover()
        let resting = cursor()
        XCUIElement.perform(withKeyModifiers: .command) {
            expectCursor("pointing hand", "⌘ should engage the link under the pointer.")
        }
        expectCursor(resting, "Letting go of ⌘ should let the link go.")

        // A ⌘-click opens a web link where the system opens it.
        XCUIElement.perform(withKeyModifiers: .command) { center(of: guide).click() }
        XCTAssertTrue(browser.wait(for: .runningForeground, timeout: 30), "A ⌘-click should open the Security guide.")
        browser.terminate()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))

        // A right-click puts the link's items in the menu, and Copy Link copies it.
        NSPasteboard.general.clearContents()
        center(of: guide).rightClick()
        let copyLink = app.menuItems["Copy Link"]
        XCTAssertTrue(copyLink.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.menuItems["Open Link"].exists)
        save(XCUIScreen.main.screenshot(), "link-menu", appearance)
        copyLink.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.destination)

        // ⌘F gives the find bar's field the keyboard, and Esc ends find with the match selected and the keyboard
        // back in the terminal, so ⌘C copies the match.
        app.typeKey("f", modifierFlags: .command)
        let field = app.searchFields["terminal.find.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("trust")
        XCTAssertEqual(field.value as? String, "trust", "⌘F should give the find field the keyboard.")
        save(app.windows.firstMatch.screenshot(), "find", appearance)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Esc should close the find bar.")
        NSPasteboard.general.clearContents()
        app.typeKey("c", modifierFlags: .command)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "trust", "Ending find should select the match.")
    }

    /// Waits for the system cursor to become `expected`, failing only after 30 s. A still of the window doesn't show
    /// the pointer, so the cursor is how the test sees a link engage.
    private func expectCursor(_ expected: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(30)
        while cursor() != expected, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(cursor(), expected, message, file: file, line: line)
    }

    /// The system cursor, told apart from the pointing hand by its hot spot and size.
    private func cursor() -> String {
        guard let current = NSCursor.currentSystem else { return "hidden" }
        let hand = NSCursor.pointingHand
        return hand.hotSpot == current.hotSpot && hand.image.size == current.image.size
            ? "pointing hand" : "\(current.hotSpot) \(current.image.size)"
    }

    private func link(_ text: String) -> XCUIElement {
        app.links.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    private func center(of element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func save(_ screenshot: XCUIScreenshot, _ name: String, _ appearance: String) {
        let attachment = XCTAttachment(data: screenshot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__links-mac-\(appearance)-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
