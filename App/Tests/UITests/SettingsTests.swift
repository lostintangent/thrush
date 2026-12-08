import AppKit
import XCTest

/// Takes Thrush for Mac's Settings, the list under the gear, through Option as Meta and the font size with a terminal
/// open, which follows each change as it's made, and zooms one split from the keyboard. Then it quits and opens the app
/// again to find them all kept. It also names the shell new terminals start.
final class SettingsTests: AppTestCase {

    func testOpenTerminalsFollowSettings() throws {
        try launch()
        defer { app.terminate() }

        // With Option as Meta off, ⌥B types ∫ as in any Mac app.
        change(optionAsMeta: "Off", size: 13)
        XCTAssertTrue(wait { self.visibleTerminals().count == 1 }, app.debugDescription)
        typeBackWord("off", expecting: "two∫x")
        let columns = self.columns()

        // ⌘= and ⌘+ each zoom the split in a point, and ⌘− zooms it out, to 15 points.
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

        // With no window open, ⌘, opens one to show Settings in.
        app.typeKey("w", modifierFlags: [.command, .shift])
        XCTAssertTrue(wait { self.app.windows.count == 0 }, app.debugDescription)
        openSettings()
        XCTAssertEqual(app.windows.count, 1, "⌘, should open a window for Settings. \(app.debugDescription)")
        closeSettings()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    func testNewTerminalsStartTheShellSettingsNames() throws {
        try launch()
        defer { app.terminate() }
        XCTAssertEqual(self.shell(), "zsh", "The server starts zsh.")

        // Other… closes Settings and picks bash in the open panel, so a new tab starts it, and the terminal that was
        // open keeps zsh.
        openSettings()
        let shell = setting("Shell")
        shell.click()
        let other = setting("Other…")
        XCTAssertTrue(other.waitForExistence(timeout: 10), "Shell should open its choices. \(app.debugDescription)")
        other.click()
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Other… should open the open panel. \(app.debugDescription)")
        XCTAssertFalse(settingsList.exists, "Other… should close Settings.")
        save("shell-panel", of: XCUIScreen.main)
        // Go to Folder selects bash, and some releases of macOS choose it with the same Return.
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText("/bin/bash\n")
        let choose = panel.buttons["Choose"]
        XCTAssertTrue(wait { !panel.exists || choose.isEnabled }, "The panel should choose bash. \(app.debugDescription)")
        if panel.exists { choose.click() }
        XCTAssertTrue(wait { !panel.exists }, app.debugDescription)
        openSettings()
        XCTAssertEqual(shell.value as? String, "/bin/bash")
        save("shell-bash")
        closeSettings()
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(self.shell(), "bash", "A new terminal should start the shell Settings names.")
        save("shell-new-tab")
        app.typeKey("1", modifierFlags: .command)
        XCTAssertEqual(self.shell(), "zsh", "An open terminal should keep its shell.")

        // Login Shell names none again, so a new terminal starts the server's.
        openSettings()
        shell.click()
        let login = settingsList.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Login Shell'")).firstMatch
        XCTAssertTrue(login.waitForExistence(timeout: 10), app.debugDescription)
        login.click()
        XCTAssertTrue(wait { (shell.value as? String)?.hasPrefix("Login Shell") == true }, app.debugDescription)
        closeSettings()
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(self.shell(), "zsh", "With no shell named, a new terminal should start the server's.")
        app.typeKey("w", modifierFlags: .command)
        app.typeKey("2", modifierFlags: .command)
        app.typeKey("w", modifierFlags: .command)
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

    /// Chooses Option as Meta on its page, then steps Font Size with − and +, which step it while its row is selected.
    private func change(optionAsMeta: String, size: Int) {
        openSettings()
        let meta = setting("Option as Meta")
        meta.click()
        let choice = setting(optionAsMeta)
        XCTAssertTrue(choice.waitForExistence(timeout: 10),
                      "Option as Meta should open its choices. \(app.debugDescription)")
        choice.click()
        XCTAssertTrue(wait { meta.value as? String == optionAsMeta }, app.debugDescription)
        // Going back selects the row the page came from, and Font Size is the row above it.
        app.typeKey(.upArrow, modifierFlags: [])
        let fontSize = setting("Font Size")
        let shown = Int(fontSize.value as? String ?? "") ?? 13
        app.typeText(String(repeating: size > shown ? "+" : "-", count: abs(size - shown)))
        XCTAssertTrue(wait { fontSize.value as? String == "\(size)" }, app.debugDescription)
        save("settings-\(size)")
        closeSettings()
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
}
