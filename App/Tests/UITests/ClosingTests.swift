import AppKit
import XCTest

/// Takes Thrush for Mac's close sheet through a tab running a program: Esc keeps it, Return closes it, ⇧⌘T brings it
/// back still running, and Don’t ask again stops the asking until Settings turns it back on. Then the window's close
/// button asks for the window, a tab at its prompt closes at once, and Quit and Close All Terminals asks with Cancel
/// as its default.
final class ClosingTests: AppTestCase {

    func testClosingARunningProgramAsksFirst() throws {
        try launch()
        defer { app.terminate() }
        let first = run("echo first")
        app.typeKey("t", modifierFlags: .command)
        let busy = run("echo busy", notIn: [first])
        app.typeText("sleep 600\n")
        // The server says what's running a tenth of a second after the shell starts it.
        Thread.sleep(forTimeInterval: 2)

        // ⌘W on a tab running a program asks first, naming it, and Esc keeps it.
        let sheet = app.sheets.firstMatch
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "⌘W should ask first. \(app.debugDescription)")
        let text = "sleep is still running. It keeps running for 30 seconds, and ⇧⌘T brings it back until then."
        XCTAssertTrue(sheet.staticTexts[text].exists, sheet.debugDescription)
        save("closing")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "Esc should cancel.")
        XCTAssertNotNil(terminal(busy), "Cancel should keep the terminal.")

        // Return closes it, and ⇧⌘T brings it back still running, so closing it again asks again.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { self.terminal(busy) == nil && self.terminal(first) != nil }, "Return should close the tab.")
        app.typeKey("t", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.terminal(busy) != nil }, "⇧⌘T should bring the tab back.")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "The program should still be running.")

        // Don’t ask again closes it and every running program after it at once, until Settings asks again.
        sheet.checkBoxes["Don’t ask again"].click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { self.terminal(busy) == nil }, app.debugDescription)
        app.typeKey("t", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.terminal(busy) != nil }, app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(busy) == nil }, "Closing shouldn't ask again.")
        XCTAssertFalse(sheet.exists, "Closing shouldn't ask again.")
        app.typeKey("t", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.terminal(busy) != nil }, app.debugDescription)
        app.typeKey(",", modifierFlags: .command)
        // A grouped form draws a toggle as a switch beside its title, which is a text of its own.
        let title = app.staticTexts.matching(NSPredicate(format: "value == %@", "Ask before closing a running program"))
            .firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        let ask = try XCTUnwrap(app.switches.allElementsBoundByIndex.first { abs($0.frame.midY - title.frame.midY) < 6 },
                                app.debugDescription)
        XCTAssertEqual("\(ask.value ?? "")", "0", "Don’t ask again should turn the setting off.")
        ask.click()
        XCTAssertTrue(wait { "\(ask.value ?? "")" == "1" }, "The switch should turn asking back on.")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(busy) != nil }, "⌘W should close Settings alone.")

        // The window's close button asks for the whole window.
        app.windows.firstMatch.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Closing the window should ask first.")
        XCTAssertTrue(sheet.staticTexts["Close this window?"].exists, sheet.debugDescription)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), app.debugDescription)

        // A tab at its prompt closes at once.
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(first) != nil }, app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(busy) != nil }, "A tab at its prompt should close at once.")
        XCTAssertFalse(sheet.exists, "A tab at its prompt shouldn't ask.")

        // Quit and Close All Terminals asks, and both Return and Esc press Cancel.
        for key in [XCUIKeyboardKey.return, .escape] {
            app.typeKey("q", modifierFlags: [.command, .option])
            XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Quit and Close All Terminals should ask first.")
            XCTAssertTrue(sheet.buttons["Close All"].exists, sheet.debugDescription)
            if key == .return { save("closing-all") }
            app.typeKey(key, modifierFlags: [])
            XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "\(key.rawValue) should cancel. \(app.debugDescription)")
            XCTAssertNotNil(terminal(busy), "Cancel should keep every terminal.")
        }
    }
}
