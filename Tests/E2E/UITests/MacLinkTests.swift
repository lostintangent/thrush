import AppKit
import XCTest

/// Opens a web link Claude Code's trust prompt sends through real clicks in the packaged Mac end-to-end test app.
/// ⌘ engages the link under the pointer, a ⌘-click opens it in the default browser, and its right-click menu
/// copies it. The still pointer takes the shape a program names, and an engaged link's hand still wins over it. Then
/// it finds a word in the prompt with real keys.
@MainActor final class MacLinkTests: XCTestCase {
    private static let guide = "Security guide"
    private static let destination = "https://code.claude.com/docs/en/security"
    private var app: XCUIApplication!

    func testDarkLinks() throws { try capture(appearance: "dark") }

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

        // The still pointer takes the shape a program names with OSC 22, which the mock server sends for < and takes
        // back for >, and an engaged link's hand still wins over it.
        app.typeText("<")
        expectCursor("column resize", "OSC 22 should shape the still pointer.")
        XCUIElement.perform(withKeyModifiers: .command) {
            expectCursor("pointing hand", "⌘ should engage the link over the program's pointer shape.")
        }
        expectCursor("column resize", "Letting go of ⌘ should give the pointer the program's shape back.")
        app.typeText(">")
        expectCursor(resting, "Taking the shape back should give the pointer the terminal's own.")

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

    /// The system cursor, told apart from the pointing hand and the column resize cursor by its hot spot and size.
    private func cursor() -> String {
        guard let current = NSCursor.currentSystem else { return "hidden" }
        let named = [("pointing hand", NSCursor.pointingHand), ("column resize", NSCursor.columnResize)]
        return named.first { $0.1.hotSpot == current.hotSpot && $0.1.image.size == current.image.size }?.0
            ?? "\(current.hotSpot) \(current.image.size)"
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
