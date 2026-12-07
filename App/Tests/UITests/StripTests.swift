import AppKit
import XCTest

/// Takes Thrush for Mac's strip through a progress ring, New Tab's click, hold and secondary click, a tab that closes
/// as its terminal's program ends, the location field over other tabs, opening a folder and running commands, a tab
/// torn off into a window of its own and dropped back, tabs and splits dropped on edges and off every window, and a tab
/// renamed in place.
final class StripTests: AppTestCase {

    func testNewTabAndTheLocationField() throws {
        try launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let first = run("echo one")
        let newTab = window.buttons["New Tab"]
        XCTAssertTrue(newTab.waitForExistence(timeout: 10), app.debugDescription)

        // A ring holds still while a program's progress is a percentage, and turns once it can't say, unless the Mac
        // reduces motion.
        app.typeText("printf '\\e]9;4;1;50\\e\\\\'\n")
        terminal(first)?.hover()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(Set((0..<3).map { _ in strip(left: newTab) }).count, 1, "A ring at 50% should hold still.")
        app.typeText("printf '\\e]9;4;3\\e\\\\'\n")
        Thread.sleep(forTimeInterval: 1)
        let frames = Set((0..<4).map { _ in strip(left: newTab) }).count
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertEqual(frames, 1, "With Reduce Motion an indeterminate ring should hold still.")
        } else {
            XCTAssertGreaterThan(frames, 1, "A ring that turns indeterminate should start turning.")
        }
        save("ring")
        app.typeText("printf '\\e]9;4;0\\e\\\\'\n")

        // New Tab's tooltip, whose words only its screenshot shows, says it holds more, and holding it shows the menu.
        newTab.hover()
        let tip = app.helpTags.firstMatch
        XCTAssertTrue(tip.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(tip.frame.minY, newTab.frame.maxY, accuracy: 8, "The tooltip should be New Tab's.")
        save("tooltip", of: XCUIScreen.main)
        // A person holds it until the menu shows, slides down to New Web Tab, its second item, and lets go. The field
        // opens on a blank page in a tab of its own.
        let center = newTab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.click(forDuration: 1, thenDragTo: center.withOffset(CGVector(dx: 30, dy: 62)), withVelocity: 150,
                     thenHoldForDuration: 0.5)
        let field = window.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("work")
        XCTAssertEqual(field.value as? String, "work", "The location field should take the keyboard.")
        save("field")

        // A click on New Tab opens a terminal in a tab of its own, which closes the first tab's field.
        newTab.click()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Choosing another tab should close the location field.")
        let second = run("echo two", notIn: [first])
        save("new-tab")

        // A secondary click shows the same menu.
        newTab.rightClick()
        let item = try XCTUnwrap(shown("New Terminal Tab"), app.debugDescription)
        save("menu", of: XCUIScreen.main)
        item.click()
        let third = run("echo three", notIn: [first, second])

        // A secondary click on a tab shows the tab's menu.
        let strip = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        strip.withOffset(CGVector(dx: 160, dy: 26)).rightClick()
        XCTAssertNotNil(shown("Split Right"), app.debugDescription)
        save("tab-menu", of: XCUIScreen.main)
        app.typeKey(.escape, modifierFlags: [])

        // A program that ends, however it ends, closes its terminal, and here its tab, and the keyboard goes on to the
        // tab that takes its place.
        app.typeText("exit 3\n")
        XCTAssertTrue(wait(timeout: 20) { self.terminal(third) == nil },
                      "A terminal should close once its program ends. \(app.debugDescription)")
        run("echo after", notIn: [third])

        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("/tmp")
        XCTAssertEqual(field.value as? String, "/tmp", "⌘L's field should take the keyboard.")
        // The tabs narrow to make room for the field, which covers none of them.
        save("field-beside-tabs")
        // What's typed right after Return reaches the tab it opens, before the tab has even drawn.
        step += 1
        let fourth = "four-\(step)"
        app.typeText("\necho \(fourth); pwd\n")
        XCTAssertTrue(wait(timeout: 20) { self.terminal(fourth) != nil },
                      "Keys typed right after Return should reach the new tab. \(app.debugDescription)")
        let lines = { (self.terminal(fourth)?.value as? String ?? "").split(separator: "\n") }
        XCTAssertTrue(wait { lines().contains { $0.trimmingCharacters(in: .whitespaces).hasSuffix("/tmp") } },
                      "The field should open its folder in a new tab.")
        // A command runs once at the first prompt of a new terminal in the focused split's folder, and ⌥Return runs
        // one in a split.
        step += 1
        let ran = "ran-\(step)"
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("echo \(ran)-$((6*7)); pwd\n")
        XCTAssertTrue(wait(timeout: 20) { self.terminal(ran) != nil },
                      "The field should run a command in a new tab. \(app.debugDescription)")
        let ranText = { self.terminal(ran)?.value as? String ?? "" }
        let ranInTmp = {
            ranText().split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces).hasSuffix("/tmp") }
        }
        XCTAssertTrue(wait { ranText().contains("\(ran)-42") && ranInTmp() },
                      "The command should run in the focused split's folder. \(ranText())")
        XCTAssertEqual(ranText().components(separatedBy: "\(ran)-$((6*7))").count, 2, "The command should run once.")
        XCTAssertFalse(ranText().contains(fourth), "The command should run in a terminal of its own.")
        save("command")
        step += 1
        let split = "split-\(step)"
        app.typeKey("l", modifierFlags: .command)
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("echo \(split)-$((6*7))")
        app.typeKey(.return, modifierFlags: .option)
        XCTAssertTrue(wait(timeout: 20) { (self.terminal(split)?.value as? String ?? "").contains("\(split)-42") },
                      "⌥Return should run a command in a new split. \(app.debugDescription)")
        XCTAssertNotNil(terminal(ran), "The split should open beside the terminal it split.")
        save("command-split")
        // An address typed right after ⌘T and ⌘L stays in the field, though the new tab's terminal was about to take
        // the keyboard.
        app.typeKey("t", modifierFlags: .command)
        app.typeKey("l", modifierFlags: .command)
        app.typeText("example.com")
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(field.value as? String, "example.com", "The address should stay in the location field.")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Esc should close the location field.")

        // New Tab's menu, here from a Control-click, lists the folder the field opened under the system's Recents
        // header.
        XCUIElement.perform(withKeyModifiers: .control) { newTab.click() }
        XCTAssertNotNil(shown("Recents"), app.debugDescription)
        save("menu-recents", of: XCUIScreen.main)
        app.typeKey(.escape, modifierFlags: [])

        // The first tab pulled down out of the strip and dropped off every window opens in a window of its own there.
        // The drags go by the screen's points, since a window's own coordinates follow whichever window is in front.
        let screen = app.menuBars.firstMatch.coordinate(withNormalizedOffset: .zero)
        let at = { (x: CGFloat, y: CGFloat) in screen.withOffset(CGVector(dx: x, dy: y)) }
        let shows = { (frame: CGRect) in
            self.terminal(first).map { frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? false
        }
        let home = window.frame
        let below = try XCTUnwrap(NSScreen.main).frame.height - home.maxY
        let off = below > 40 ? home.maxY + min(below / 2, 80) : home.minY - min(home.minY / 2 + 12, 80)
        at(home.minX + 160, home.minY + 26).click(forDuration: 0.3, thenDragTo: at(home.minX + 160, off),
                                                  withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait { self.app.windows.count == 2 }, "The tab should open a window. \(app.debugDescription)")
        let torn = try XCTUnwrap(app.windows.allElementsBoundByIndex.map(\.frame).first { $0 != home })
        XCTAssertTrue(wait { shows(torn) }, "The new window should show the torn off tab. \(app.debugDescription)")
        save("tear-off", of: XCUIScreen.main)

        // Dropped in the first window's strip, before its first tab, it comes back selected, and its window closes.
        at(torn.minX + 160, torn.minY + 26).click(forDuration: 0.3, thenDragTo: at(home.minX + 120, home.minY + 26),
                                                  withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait { self.app.windows.count == 1 }, "The emptied window should close. \(app.debugDescription)")
        XCTAssertTrue(wait { shows(home) }, "The tab should come back selected. \(app.debugDescription)")
        save("drop-back")

        // Pulled down onto the trailing edge of the tab ⌘4 shows, it joins that tab as a split there.
        let frame = { (marker: String) in self.terminal(marker)?.frame ?? .zero }
        app.typeKey("4", modifierFlags: .command)
        XCTAssertTrue(wait { self.terminal(split) != nil }, app.debugDescription)
        at(home.minX + 160, home.minY + 26).click(forDuration: 0.3, thenDragTo: at(home.maxX - 30, home.midY),
                                                  withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait { frame(first).minX >= max(frame(ran).maxX, frame(split).maxX) && frame(first).width > 0 },
                      "The tab should join the other on its trailing edge. \(app.debugDescription)")
        save("tab-on-edge")

        // Carried by its handle off every window, the split opens in a window of its own there.
        let joined = frame(first)
        at(joined.midX, joined.minY + 5).click(forDuration: 0.3, thenDragTo: at(joined.midX, off),
                                               withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait { self.app.windows.count == 2 }, "The split should open a window. \(app.debugDescription)")
        let own = try XCTUnwrap(app.windows.allElementsBoundByIndex.map(\.frame).first { $0 != home })
        XCTAssertTrue(wait { shows(own) }, "The new window should show the split. \(app.debugDescription)")
        save("split-off", of: XCUIScreen.main)

        // Its tab, dropped on the leading edge of the first window's tab beside it, joins that tab, and its emptied
        // window closes.
        let leading = own.midX > home.midX
        at(own.minX + 160, own.minY + 26).click(forDuration: 0.3,
                                                thenDragTo: at(leading ? home.minX + 30 : home.maxX - 30,
                                                               home.minY + 150),
                                                withVelocity: 600, thenHoldForDuration: 0.3)
        XCTAssertTrue(wait { self.app.windows.count == 1 }, "The emptied window should close. \(app.debugDescription)")
        XCTAssertTrue(wait {
            leading ? frame(first).maxX <= frame(ran).minX && frame(first).width > 0
                : frame(first).minX >= frame(split).maxX
        }, "The tab should join the first window's on its \(leading ? "leading" : "trailing") edge.")
        save("tab-on-other-window")
    }

    /// A double-click on the selected tab's title turns it into a field with the title selected, so typing replaces
    /// it and Return keeps it. Rename Tab in the tab's menu opens the same field, where Escape puts the title back. The
    /// title outlives a relaunch, and clearing it brings back the automatic one.
    func testRenamingATab() throws {
        try launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        let automatic = window.title
        XCTAssertFalse(automatic.isEmpty, app.debugDescription)
        let tab = window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 170, dy: 26))
        let field = window.textFields["Tab Title"]
        let keyboard = app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch

        tab.doubleClick()
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(field.value as? String, automatic, "The field should start with the tab's title.")
        save("rename-selected")
        app.typeText("API server")
        save("rename-typed")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Return should keep the title. \(app.debugDescription)")
        XCTAssertTrue(wait { window.title == "API server" }, "The window should take the tab's title: \(window.title)")
        XCTAssertTrue(wait { keyboard.exists }, "The terminal should get the keyboard back. \(app.debugDescription)")
        save("renamed")

        tab.rightClick()
        try XCTUnwrap(shown("Rename Tab"), app.debugDescription).click()
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeText("other")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), "Escape should close the field.")
        XCTAssertEqual(window.title, "API server", "Escape should put the title back.")

        app.terminate()
        app.launch()
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(wait { window.title == "API server" }, "The title should outlive a relaunch: \(window.title)")

        tab.doubleClick()
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey(.delete, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(wait { window.title == automatic }, "Clearing the title should bring back \(automatic).")
    }

    /// The strip's pixels before New Tab, which change only when something in it moves.
    private func strip(left newTab: XCUIElement) -> Data {
        let window = app.windows.firstMatch
        let image = window.screenshot().image
        var rect = CGRect(origin: .zero, size: image.size)
        guard let full = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return Data() }
        let scale = CGFloat(full.width) / window.frame.width
        let crop = CGRect(x: 0, y: 0, width: (newTab.frame.minX - window.frame.minX) * scale, height: 52 * scale)
        guard let pixels = full.cropping(to: crop.integral) else { return Data() }
        return NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) ?? Data()
    }
}
