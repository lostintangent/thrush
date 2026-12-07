import AppKit
import XCTest

/// Takes Thrush for Mac's Settings window through Option as Meta and the font size with a terminal open, which follows
/// each change as it's made, and steps one split's font size from the keyboard. Then it quits and opens the app again
/// to find them all kept. It also names the shell new terminals start.
@MainActor final class SettingsTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    func testOpenTerminalsFollowSettings() throws {
        try launch()
        defer { app.terminate() }

        // With Option as Meta off, ⌥B types ∫ as in any Mac app. ⌘W closes Settings, not the terminal behind it.
        change(optionAsMeta: "Off", size: 13)
        XCTAssertTrue(wait { self.visibleTerminals().count == 1 }, "⌘W should close only Settings. \(app.debugDescription)")
        typeBackWord("off", expecting: "two∫x")
        let columns = self.columns()

        // ⌘= and ⌘+ each step the split's font size up a point, and ⌘− steps it down, to 15 points.
        for key in ["=", "=", "+", "-"] { app.typeKey(key, modifierFlags: .command) }
        let stepped = self.columns()
        XCTAssertLessThan(stepped, columns, "⌘+ should make the font larger.")

        // A split made from it starts at its size, so ⌘0 there makes its font smaller and leaves the first split's.
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(wait { self.visibleTerminals().count == 2 }, app.debugDescription)
        let split = self.columns()
        app.typeKey("0", modifierFlags: .command)
        XCTAssertGreaterThan(self.columns(), split, "The new split should start at 15 points and reset to 13.")
        save("split-reset")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.visibleTerminals().count == 1 }, app.debugDescription)
        XCTAssertEqual(self.columns(), stepped, "The first split should keep its size.")

        // Both Option keys become Meta, so ⌥B moves back a word, and a larger font gives every open terminal fewer
        // columns. The split keeps its two points over it, at 22.
        change(optionAsMeta: "Both Option Keys", size: 20)
        typeBackWord("both", expecting: "xtwo")
        let larger = self.columns()
        XCTAssertLessThan(larger, columns * 2 / 3, "The open terminal should take the larger font.")
        save("larger")

        // Quitting and opening again keeps both settings and the split's step, which ⌘0 then clears.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        typeBackWord("kept", expecting: "xtwo")
        XCTAssertEqual(self.columns(), larger, "The font size should be kept.")
        save("relaunched")
        app.typeKey("0", modifierFlags: .command)
        let reset = self.columns()
        XCTAssertGreaterThan(reset, larger, "⌘0 should bring the split back to the Settings size.")
        XCTAssertLessThan(reset, columns * 3 / 4, "⌘0 should keep the Settings size.")

        // With no terminal window open, ⌘W still closes Settings.
        app.typeKey("w", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.app.windows.count == 0 }, app.debugDescription)
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { self.app.windows.count == 0 }, "⌘W should close Settings alone. \(app.debugDescription)")
    }

    func testNewTerminalsStartTheShellSettingsNames() throws {
        try launch()
        defer { app.terminate() }
        XCTAssertEqual(shell(), "zsh", "The server starts zsh.")

        // Other… picks bash in the open panel, so a new tab starts it, and the terminal that was open keeps zsh.
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(shellPicker.waitForExistence(timeout: 10), app.debugDescription)
        shellPicker.click()
        shellPicker.menuItems["Other…"].click()
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Other… should open the open panel. \(app.debugDescription)")
        save("shell-panel", screen: true)
        // Go to Folder selects bash, and some releases of macOS choose it with the same Return.
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText("/bin/bash\n")
        let choose = panel.buttons["Choose"]
        XCTAssertTrue(wait { !panel.exists || choose.isEnabled }, "The panel should choose bash. \(app.debugDescription)")
        if panel.exists { choose.click() }
        XCTAssertTrue(wait { !panel.exists }, app.debugDescription)
        XCTAssertEqual(shellPicker.value as? String, "/bin/bash")
        save("shell-bash", screen: true)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { !self.shellPicker.exists }, "⌘W should close Settings.")
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(shell(), "bash", "A new terminal should start the shell Settings names.")
        save("shell-new-tab")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertEqual(shell(), "zsh", "An open terminal should keep its shell.")

        // Login Shell names none again, so a new terminal starts the server's.
        app.typeKey(",", modifierFlags: .command)
        XCTAssertTrue(shellPicker.waitForExistence(timeout: 10), app.debugDescription)
        shellPicker.click()
        shellPicker.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Login Shell'")).firstMatch.click()
        XCTAssertTrue(wait { (self.shellPicker.value as? String)?.hasPrefix("Login Shell") == true }, app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { !self.shellPicker.exists }, "⌘W should close Settings.")
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(shell(), "zsh", "With no shell named, a new terminal should start the server's.")
        app.typeKey("w", modifierFlags: .command)
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("w", modifierFlags: .command)
    }

    private func launch() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// The pop-up button that names the shell, showing the login shell or a path.
    private var shellPicker: XCUIElement {
        let shown = NSPredicate(format: "value BEGINSWITH 'Login Shell' OR value BEGINSWITH '/'")
        return app.popUpButtons.matching(shown).firstMatch
    }

    /// The shell the focused terminal runs, bash or zsh, from the variable each sets.
    private func shell() -> String {
        step += 1
        app.typeText("echo shell\(step)-${BASH_VERSION:+bash}${ZSH_VERSION:+zsh}\n")
        let pattern = try! Regex("shell\(step)-(bash|zsh)")
        var shell = ""
        XCTAssertTrue(wait(timeout: 20) {
            guard let match = self.text().firstMatch(of: pattern), let found = match.output[1].substring else { return false }
            shell = String(found)
            return true
        }, app.debugDescription)
        return shell
    }

    private func change(optionAsMeta: String, size: Int) {
        app.typeKey(",", modifierFlags: .command)
        // A grouped form labels a row beside its control, so the picker is the pop-up button offering these choices.
        let choices = ["Off", "Left Option Key", "Right Option Key", "Both Option Keys"]
        let picker = app.popUpButtons.matching(NSPredicate(format: "value IN %@", choices)).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        // Settings opens with nothing focused, the second time too, so a stray key changes nothing.
        let field = app.textFields["Size"]
        let shown = field.value as? String
        app.typeText("7")
        XCTAssertEqual(field.value as? String, shown, "Settings should open with nothing focused.")
        picker.click()
        picker.menuItems[optionAsMeta].click()
        XCTAssertEqual(picker.value as? String, optionAsMeta)
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText("\(size)\n")
        XCTAssertEqual(field.value as? String, "\(size)")
        save("settings-\(size)", screen: true)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { !picker.exists }, "⌘W should close Settings.")
    }

    /// Types `echo WORD-STEP two`, then ⌥B and x, and waits for the shell to print what it read.
    private func typeBackWord(_ word: String, expecting tail: String) {
        step += 1
        let output = "\(word)-\(step) \(tail)"
        app.typeText("echo \(word)-\(step) two")
        app.typeKey("b", modifierFlags: .option)
        app.typeText("x\n")
        XCTAssertTrue(wait(timeout: 20) { self.text().components(separatedBy: output).count > 2 },
                      "The shell should read \(output). \(app.debugDescription)")
    }

    /// The columns the terminal has, from its shell's COLUMNS variable.
    private func columns() -> Int {
        step += 1
        app.typeText("echo cols\(step)-$COLUMNS\n")
        let pattern = try! Regex("cols\(step)-([0-9]+)")
        var columns = 0
        XCTAssertTrue(wait(timeout: 20) {
            guard let match = self.text().firstMatch(of: pattern), let found = match.output[1].substring else { return false }
            columns = Int(found) ?? 0
            return true
        }, app.debugDescription)
        return columns
    }

    private func text() -> String {
        visibleTerminals().map { $0.value as? String ?? "" }.joined(separator: "\n")
    }

    private func visibleTerminals() -> [XCUIElement] {
        app.textViews.allElementsBoundByIndex.filter { $0.exists && $0.isHittable }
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
        attachment.name = "thrush-e2e__app-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
