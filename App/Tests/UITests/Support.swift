import AppKit
import XCTest

/// What every test of Thrush for Mac does as a person would: open the app against the test's server, type a command
/// into the terminal with the keyboard, find a terminal by what it printed, open an address from ⌘L, wait for the app to
/// catch up, and keep a shot along the way.
@MainActor class AppTestCase: XCTestCase {
    var app: XCUIApplication!
    /// Counts the test's commands, so each one's marker is its own and an earlier run's line never answers.
    var step = 0

    /// Opens Thrush for Mac against the test's server, with any arguments of the test's own, and waits for its window's
    /// first terminal.
    func launch(_ arguments: [String] = []) throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])] + arguments
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Types a command into the terminal with the keyboard, once that's none of the others' and, given one, is the
    /// one that printed `terminal`, and waits for the command to print in it. It returns the command's marker, its last
    /// word with the step after it.
    @discardableResult
    func run(_ command: String, in terminal: String? = nil, notIn others: [String] = []) -> String {
        step += 1
        let output = "\(command.split(separator: " ").last!)-\(step)"
        let mine = { (value: String) in
            others.allSatisfy { !value.contains($0) } && (terminal.map { value.contains($0) } ?? true)
        }
        let focused = app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        XCTAssertTrue(wait { focused.exists && mine(focused.value as? String ?? "") },
                      "The terminal should have the keyboard. \(app.debugDescription)")
        app.typeText("\(command)-\(step)\n")
        XCTAssertTrue(wait(timeout: 20) { self.terminal(output).map { mine($0.value as? String ?? "") } ?? false },
                      "\(command) should run. \(app.debugDescription)")
        return output
    }

    /// The terminal on screen that printed a command's marker, which shows once as typed and again as printed.
    func terminal(_ marker: String) -> XCUIElement? {
        visibleTerminals().first { ($0.value as? String ?? "").components(separatedBy: marker).count > 2 }
    }

    func visibleTerminals() -> [XCUIElement] {
        app.textViews.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
    }

    /// Opens a page or folder from ⌘L's field, in a new tab beside the selected one.
    func open(_ entry: String) {
        app.typeKey("l", modifierFlags: .command)
        let field = app.windows.firstMatch.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(entry + "\n")
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    /// A menu item on screen, rather than its namesake in the menu bar.
    func shown(_ title: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let items = app.menuItems.matching(NSPredicate(format: "title == %@", title))
        _ = wait(timeout: timeout) { items.allElementsBoundByIndex.contains { $0.isHittable } }
        return items.allElementsBoundByIndex.first { $0.isHittable }
    }

    /// A row's text in one of the strip's glass lists, which hang below the strip, rather than a tab of that name.
    func listed(_ text: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let window = app.windows.firstMatch
        let texts = window.staticTexts.matching(NSPredicate(format: "value == %@", text))
        let row = { texts.allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > window.frame.minY + 52 } }
        _ = wait(timeout: timeout) { row() != nil }
        return row()
    }

    /// Settings, the list under the gear in the strip's corner.
    var settingsList: XCUIElement {
        let list = NSPredicate(format: "label == 'Settings' AND elementType != %d",
                               XCUIElement.ElementType.button.rawValue)
        return app.windows.firstMatch.descendants(matching: .any).matching(list).firstMatch
    }

    /// A row of Settings, which reads its value, or a choice on one of its pages, by its name.
    func setting(_ title: String) -> XCUIElement {
        settingsList.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    /// Opens Settings with ⌘,, which opens a window first when there's none.
    func openSettings() {
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(settingsList.waitForExistence(timeout: 10), "⌘, should open Settings. \(app.debugDescription)")
    }

    /// Closes Settings with Esc, which goes back from a page first.
    func closeSettings() {
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(settingsList.waitForNonExistence(timeout: 10),
                      "Esc should close Settings. \(app.debugDescription)")
    }

    func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    /// Keeps a shot of the app's window, or of another window or the whole screen, once a moment's motion settles.
    func save(_ name: String, of subject: (any XCUIScreenshotProviding)? = nil) {
        Thread.sleep(forTimeInterval: 0.4)
        let shot = (subject ?? app.windows.firstMatch).screenshot()
        let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
