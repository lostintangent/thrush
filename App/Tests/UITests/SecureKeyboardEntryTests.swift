import AppKit
import Carbon
import XCTest

/// Turns on Secure Keyboard Entry in the Thrush menu and follows it as the keys move: on while Thrush has them, off
/// while TextEdit does, on while the quick terminal's sheet has them with TextEdit still in front, off once the sheet
/// gives them back, still on when Thrush opens again, and off once it's turned off. The system says whether any app
/// holds secure input, so the test reads it from its own process.
final class SecureKeyboardEntryTests: AppTestCase {
    func testSecureKeyboardEntryFollowsTheKeys() throws {
        XCTAssertFalse(IsSecureEventInputEnabled(), "Another app holds secure input, so Thrush's can't be told apart.")
        try launch(["-quickTerminalHotkey", "50 ⌃`"])
        defer { app.terminate() }

        toggle()
        XCTAssertTrue(wait { IsSecureEventInputEnabled() }, "It should turn on while Thrush has the keys.")
        thrushMenu.click()
        XCTAssertTrue(app.menuItems["Secure Keyboard Entry"].waitForExistence(timeout: 5), app.debugDescription)
        save("menu", of: XCUIScreen.main)
        app.typeKey(.escape, modifierFlags: [])

        // TextEdit comes forward with a new document and takes the keys.
        let textEdit = XCUIApplication(bundleIdentifier: "com.apple.TextEdit")
        textEdit.launchArguments = ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO",
                                    "-ApplePersistenceIgnoreState", "YES"]
        textEdit.launch()
        defer { textEdit.terminate() }
        let document = textEdit.textViews.firstMatch
        XCTAssertTrue(document.waitForExistence(timeout: 20), textEdit.debugDescription)
        document.typeText("Front")
        XCTAssertTrue(wait { !IsSecureEventInputEnabled() }, "It should turn off while another app has the keys.")

        // The quick terminal's sheet takes the keys without bringing Thrush in front of TextEdit.
        textEdit.typeKey("`", modifierFlags: .control)
        let sheet = app.dialogs["Quick Terminal"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.TextEdit")
        XCTAssertTrue(wait { IsSecureEventInputEnabled() }, "It should turn on while the quick terminal has the keys.")
        save("quick-terminal", of: XCUIScreen.main)

        // The hotkey sends the sheet away, and TextEdit has the keys again.
        textEdit.typeKey("`", modifierFlags: .control)
        XCTAssertTrue(wait { !sheet.exists }, "The hotkey should send the sheet away. \(app.debugDescription)")
        XCTAssertTrue(wait { !IsSecureEventInputEnabled() }, "It should turn off once the quick terminal lets go.")

        // It's saved, so Thrush opens with it on.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(wait { IsSecureEventInputEnabled() }, "It should still be on after Thrush opens again.")

        toggle()
        XCTAssertTrue(wait { !IsSecureEventInputEnabled() }, "It should turn off with Thrush in front.")
    }

    private var thrushMenu: XCUIElement { app.menuBars.menuBarItems.element(boundBy: 1) }

    /// Chooses Secure Keyboard Entry in the Thrush menu.
    private func toggle() {
        thrushMenu.click()
        let item = app.menuItems["Secure Keyboard Entry"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.click()
    }
}
