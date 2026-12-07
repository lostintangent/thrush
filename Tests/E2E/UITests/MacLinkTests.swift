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
            let attachment = XCTAttachment(string: "window: \(window.frame)\n[" + text + "]")
            attachment.name = "thrush-e2e__links-mac-dark-\(name)-text__"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        // The log's rows are 17 pt tall from 49.5 pt below the window's top, and its cells 8 pt wide from 13 pt in.
        let origin = window.coordinate(withNormalizedOffset: .zero)
        func at(_ column: CGFloat, _ row: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: 13 + 8 * column, dy: 49.5 + 17 * row + 8.5))
        }
        func drag(_ from: XCUICoordinate, _ to: XCUICoordinate) {
            from.click(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        save(window.screenshot(), "sel-0-start", "dark")
        // A click that wobbles 3 pt back across a cell's left edge selects nothing.
        drag(at(20.125, 2), at(19.75, 2))
        note("sel-1-wobble-left")
        // A wobble of 3 pt to the right, staying short of the cell's middle, selects nothing.
        drag(at(20.05, 3), at(20.4, 3))
        note("sel-2-wobble-right")
        // A drag from past a line's end onto the next row takes its break and the next row's first 10 columns.
        drag(at(60.3, 4), at(10.2, 5))
        note("sel-3-past-end-down")
        // A drag that ends past a row's text stops at the text.
        drag(at(6.1, 7), at(70.3, 7))
        note("sel-4-past-end-right")
        // A drag into the first half of a wide character leaves it out, and into its second half takes it.
        drag(at(25.1, 9), at(25.7, 9))
        note("sel-5-wide-first-half")
        drag(at(25.1, 10), at(26.6, 10))
        note("sel-6-wide-second-half")
        // A drag that starts past a row's end and goes back takes the row's text, not the blanks.
        drag(at(70.2, 12), at(14.2, 12))
        note("sel-7-back-from-past-end")
        // A double-click takes a word, and a shift-click extends it.
        at(9, 14).doubleClick()
        note("sel-8-word")
        XCUIElement.perform(withKeyModifiers: .shift) { at(16.2, 15).click() }
        note("sel-9-word-shift-extend")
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
