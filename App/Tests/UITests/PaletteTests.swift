import AppKit
import XCTest

/// Takes Thrush for Mac's command palette back to the last tab and the one before, through an action, a folder opened
/// as a split, a tab in another window and a toggle, and closes it with Esc, ⇧⌘P and a click outside. Its captures are
/// the two frames of design.md's palette.png.
final class PaletteTests: AppTestCase {

    func testThePalette() throws {
        // Hosted Macs reduce motion, and the recording should show the panel grow as it comes in.
        try launch(["-reduceMotion", "NO"])
        defer { app.terminate() }

        // Three tabs like the design's, and two folders opened from ⌘L, which become recents. Each folder's tab closes
        // again, so the palette's tabs are the three.
        let thrush = run("printf '\\e]2;thrush\\a'; mkdir -p /tmp/palette/splash /tmp/palette/thrush-specs; echo thrush")
        let field = app.windows.firstMatch.textFields.firstMatch
        for folder in ["splash", "thrush-specs"] {
            app.typeKey("l", modifierFlags: .command)
            XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
            app.typeText("/tmp/palette/\(folder)\n")
            run("echo \(folder)", notIn: [thrush])
            app.typeKey("w", modifierFlags: .command)
            XCTAssertTrue(wait { self.terminal(thrush) != nil }, "⌘W should close \(folder)'s tab.")
        }
        app.typeKey("t", modifierFlags: .command)
        let codex = run("printf '\\e]2;codex \\342\\200\\224 toy-box\\a'; ls -l /usr/bin | head -8; echo codex",
                        notIn: [thrush])
        app.typeKey("t", modifierFlags: .command)
        let server = run("ls -l /usr/lib | head -8; echo server", notIn: [thrush, codex])
        app.typeKey("d", modifierFlags: .command)
        let vite = run("printf '\\e]2;vite \\342\\200\\224 site\\a'; ls -l /usr/sbin | head -4; echo vite",
                       notIn: [thrush, codex, server])

        // With nothing typed it lists the other tabs, the last one shown first, and starts on it, wherever the pointer
        // goes. Return goes back to it, and ⇧⌘P and Return again come back, as ⌘Tab does.
        let palette = open()
        XCTAssertEqual(selected()?.label, "codex — toy-box", app.debugDescription)
        app.buttons["thrush"].hover()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(selected()?.label, "codex — toy-box", "The pointer alone shouldn't move the selection.")
        save("palette")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "Return should close the palette.")
        XCTAssertTrue(wait { self.terminal(codex) != nil }, "Return should show the last tab. \(app.debugDescription)")
        open()
        XCTAssertEqual(selected()?.label, "vite — site")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { self.terminal(server) != nil }, "⇧⌘P and Return should come back to the tab before.")

        // Typing finds actions at the start of a word first, then folders. Return runs the action on the focused split.
        let terminals = visibleTerminals().count
        open()
        app.typeText("sp")
        XCTAssertEqual(selected()?.label, "Split Right", app.debugDescription)
        XCTAssertTrue(app.buttons["splash"].exists, "A recent folder should match. \(app.debugDescription)")
        save("palette-typed")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { self.visibleTerminals().count == terminals + 1 }, "Split Right should split the tab.")
        let split = run("echo right", notIn: [server, vite])

        // ⌥Return opens a folder in a split beside the focused one.
        open()
        app.typeText("splash")
        XCTAssertEqual(selected()?.label, "splash", app.debugDescription)
        app.typeKey(.return, modifierFlags: .option)
        XCTAssertTrue(wait { self.visibleTerminals().count == terminals + 2 }, "⌥Return should open a split.")
        let folder = run("pwd; echo folder", notIn: [split])
        XCTAssertTrue((terminal(folder)?.value as? String ?? "").contains("/tmp/palette/splash"),
                      "The split should open in the folder.")

        // Esc, ⇧⌘P and a click outside each close it, and the keyboard is back where it was.
        open()
        app.typeText("zz")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "Esc should close the palette.")
        run("echo back", in: folder)
        open()
        app.typeKey("p", modifierFlags: [.command, .shift])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "⇧⌘P should close the palette.")
        open()
        // A click on the panel between its rows keeps it open, and one outside closes it.
        app.staticTexts["Actions"].click()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(palette.exists, "A click on the panel shouldn't close it.")
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).click()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "A click outside should close the palette.")
        run("echo again", in: folder)

        // A click on a row acts on it.
        open()
        app.typeText("codex")
        app.buttons["codex — toy-box"].click()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "A click on a row should close the palette.")
        XCTAssertTrue(wait { self.terminal(codex) != nil }, "A click on a tab's row should show it.")

        // A tab in another window brings that window to the front.
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(wait { self.app.windows.count == 2 }, app.debugDescription)
        run("echo other", notIn: [thrush, codex, server, split, folder])
        open()
        app.typeText("thrush")
        XCTAssertEqual(selected()?.label, "thrush", app.debugDescription)
        save("palette-windows")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { self.terminal(thrush) != nil }, "The tab's window should come forward with it shown.")
        run("echo front", in: thrush)

        // Return on a toggle sets it, and while it's on its row shows the menu's checkmark in its shortcut's place.
        open()
        app.typeText("secure")
        XCTAssertEqual(selected()?.label, "Secure Keyboard Entry", app.debugDescription)
        XCTAssertEqual(selected()?.value as? String, "", "A toggle that's off should show no checkmark.")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "Return should close the palette.")
        open()
        app.typeText("secure")
        XCTAssertEqual(selected()?.value as? String, "On", "Return should turn the toggle on. \(app.debugDescription)")
        save("palette-toggle")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(palette.waitForNonExistence(timeout: 10), "Return should close the palette.")
    }

    /// Opens the palette with ⇧⌘P and returns its field, which has the keyboard.
    @discardableResult
    private func open() -> XCUIElement {
        app.typeKey("p", modifierFlags: [.command, .shift])
        let field = app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Actions, tabs and folders"))
            .firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "⇧⌘P should open the palette. \(app.debugDescription)")
        return field
    }

    /// The palette's selected row.
    private func selected() -> XCUIElement? {
        let rows = app.buttons.matching(NSPredicate(format: "isSelected == true"))
        _ = wait(timeout: 5) { rows.firstMatch.exists }
        return rows.firstMatch.exists ? rows.firstMatch : nil
    }
}
