import AppKit
import XCTest

/// Takes Thrush for Mac's quick terminal through a working session with TextEdit in front: Settings records ⌃` as its
/// hotkey, the hotkey brings the sheet over TextEdit without taking TextEdit's place, the sheet's terminal takes
/// typing, ⌘V and focus, and the hotkey sends it away with the keyboard back in TextEdit. The menu bar item brings it
/// back with its text, its bottom edge resizes it, a click in another window and ⌘W send it away, and `exit` leaves it
/// to start a new terminal. Last, the app quits and opens again to find the same terminal.
@MainActor final class QuickTerminalTests: XCTestCase {
    private var app: XCUIApplication!
    private var textEdit: XCUIApplication!

    func testTheQuickTerminalComesAndGoesOverAnotherApp() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        // Settings records the hotkey from the next key typed with a modifier.
        app.typeKey(",", modifierFlags: .command)
        let record = app.buttons["Record Hotkey"]
        XCTAssertTrue(record.waitForExistence(timeout: 10), app.debugDescription)
        record.click()
        XCTAssertTrue(app.buttons["Type a Hotkey"].waitForExistence(timeout: 5), app.debugDescription)
        app.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(app.buttons["⌃`"].waitForExistence(timeout: 5), app.debugDescription)
        save("settings")
        app.typeKey("w", modifierFlags: .command)

        // TextEdit comes forward with a new document.
        textEdit = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        textEdit.launchArguments = ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO",
                                    "-ApplePersistenceIgnoreState", "YES"]
        textEdit.launch()
        defer { textEdit.terminate() }
        let document = textEdit.textViews.firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 20), textEdit.debugDescription)
        document.typeText("Front")
        XCTAssertTrue(wait { self.frontmost == "com.apple.TextEdit" })

        // The hotkey brings the sheet under the menu bar, and TextEdit stays the app in front. The sheet is a panel,
        // which accessibility calls a dialog.
        textEdit.typeKey("`", modifierFlags: .control)
        let sheet = app.dialogs["Quick Terminal"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        let terminal = sheet.textViews.firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(frontmost, "com.apple.TextEdit", "The app in front should stay in front.")
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        XCTAssertTrue(wait {
            abs(sheet.frame.minY - menuBar - 6) <= 1 && abs(sheet.frame.minX - screen.visibleFrame.minX - 8) <= 1
        }, "The sheet should hang 6 pt under the menu bar and 8 pt inside the screen's side. \(sheet.frame)")
        XCTAssertEqual(sheet.frame.width, screen.visibleFrame.width - 16, accuracy: 1)
        XCTAssertEqual(sheet.frame.height, (screen.frame.height * 0.45).rounded(), accuracy: 1)
        save("summoned", screen: true)
        save(sheet, "summoned-sheet")

        // The sheet's terminal has the keyboard, so typing reaches it, a program that asks hears that it's focused, and
        // ⌘V pastes into it. TextEdit's document gets none of it. XCUITest brings forward whatever app it types into,
        // so from here on Thrush is in front, which it never is for a person.
        terminal.typeText("printf '\\e[?1004h'; cat -v\n")
        XCTAssertTrue(wait { self.text(terminal).contains("^[[I") }, "The program should hear focus. \(text(terminal))")
        terminal.typeKey("c", modifierFlags: .control)
        terminal.typeText("echo typed-$((6 * 7))\n")
        XCTAssertTrue(wait { self.text(terminal).contains("typed-42") }, text(terminal))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("echo pasted-$((5 * 5))", forType: .string)
        terminal.typeKey("v", modifierFlags: .command)
        terminal.typeText("\n")
        XCTAssertTrue(wait { self.text(terminal).contains("pasted-25") }, text(terminal))
        XCTAssertEqual(document.value as? String, "Front", "TextEdit's document shouldn't take the sheet's keys.")
        save("typed", screen: true)
        save(sheet, "typed-sheet")

        // The hotkey sends it away, and TextEdit has the keyboard back.
        terminal.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(wait { !sheet.exists }, "The hotkey should send the sheet away. \(app.debugDescription)")
        document.typeText(" back")
        XCTAssertTrue(wait { (document.value as? String)?.contains("Front back") == true },
                      "TextEdit should have the keyboard back. \(document.value ?? "")")

        // The menu bar item brings it back with its text, and a drag on its bottom edge makes it shorter.
        let item = app.statusItems["Quick Terminal"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wait { self.text(terminal).contains("typed-42") }, "The sheet should keep its terminal.")
        let height = sheet.frame.height
        let edge = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: -2))
        edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .slow,
                   thenHoldForDuration: 0.1)
        XCTAssertTrue(wait { abs(sheet.frame.height - (height - 150)) <= 3 },
                      "The bottom edge should follow the pointer. \(sheet.frame.height) from \(height)")
        let resized = sheet.frame
        save("resized", screen: true)

        // A click in another window sends it away.
        let window = textEdit.windows.firstMatch.frame
        XCTAssertGreaterThan(window.maxY, resized.maxY + 40, "TextEdit's window should reach below the sheet.")
        let below = (max(window.minY, resized.maxY) + window.maxY) / 2
        textEdit.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: window.width / 2, dy: below - window.minY)).click()
        XCTAssertTrue(wait { !sheet.exists }, "A click in another window should send the sheet away.")

        // A Control-click on the item offers Settings and Quit.
        item.rightClick()
        XCTAssertTrue(app.menuItems["Settings…"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.menuItems["Quit Thrush"].exists)
        save("item-menu", screen: true)
        app.typeKey(.escape, modifierFlags: [])

        // It comes back at the height it was given, the item sends it away, and so does ⌘W.
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wait { abs(sheet.frame.height - resized.height) <= 1 }, "The sheet should keep its height.")
        item.click()
        XCTAssertTrue(wait { !sheet.exists }, "The item should send the sheet away.")
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        terminal.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(wait { !sheet.exists }, "⌘W should send the sheet away.")
        XCTAssertTrue(document.exists, "⌘W in the sheet shouldn't close TextEdit's document.")

        // When its program ends the sheet leaves, and a new terminal starts while it's away, so the next summon finds
        // a shell that has run since.
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        terminal.typeText("exit\n")
        XCTAssertTrue(wait { !sheet.exists }, "The sheet should leave when its program ends.")
        Thread.sleep(forTimeInterval: 5)
        let summoned = Int(Date().timeIntervalSince1970)
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        // The shell says when it started, to the second, as the time now less the seconds it has run.
        terminal.typeText("echo fresh-$((3 * 3)) started-$(( $(date +%s) - SECONDS ))\n")
        XCTAssertTrue(wait { self.text(terminal).contains("fresh-9") }, text(terminal))
        let started = text(terminal).firstMatch(of: /started-(\d+)/).flatMap { Int($0.1) }
        XCTAssertLessThanOrEqual(try XCTUnwrap(started, text(terminal)), summoned - 2,
                                 "The next terminal should start as the last one ends, not on the next summon.")
        XCTAssertFalse(text(terminal).contains("typed-42"), "The next summon should start a new terminal.")

        // Its terminal outlives the app, as every Thrush terminal does.
        app.terminate()
        app.launch()
        XCTAssertTrue(item.waitForExistence(timeout: 20), app.debugDescription)
        item.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wait(timeout: 20) { self.text(terminal).contains("fresh-9") },
                      "The terminal should come back after the app opens again. \(text(terminal))")
        save("relaunched", screen: true)
    }

    private var frontmost: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    private func text(_ terminal: XCUIElement) -> String {
        terminal.exists ? terminal.value as? String ?? "" : ""
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    /// Keeps a capture of one window, such as the sheet, as the window server draws it.
    private func save(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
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
