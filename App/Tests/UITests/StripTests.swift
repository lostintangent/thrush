import AppKit
import XCTest

/// Takes Thrush for Mac's strip through a progress ring, New Tab's click, hold and secondary click, a tab that closes
/// as its terminal's program ends, and the location field over other tabs, opening a folder and running commands.
@MainActor final class StripTests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    func testNewTabAndTheLocationField() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let first = run("echo one")
        let newTab = window.menuButtons["New Tab"]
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
        save("tooltip", screen: true)
        // A person holds it until the menu shows, slides down to Open Location, its second item, and lets go.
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
        save("menu", screen: true)
        item.click()
        let third = run("echo three", notIn: [first, second])

        // A secondary click on a tab shows the tab's menu.
        let strip = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        strip.withOffset(CGVector(dx: 160, dy: 26)).rightClick()
        XCTAssertNotNil(shown("Split Right"), app.debugDescription)
        save("tab-menu", screen: true)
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
        // The field covers the last tab and New Tab, which fade out while it's open.
        save("field-over-tabs")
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

        // New Tab's menu lists the folder the field opened under the system's Recents header.
        newTab.rightClick()
        XCTAssertNotNil(shown("Recents"), app.debugDescription)
        save("menu-recents", screen: true)
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Types a command and waits for its output in a terminal, returning the marker that finds that terminal again.
    @discardableResult
    private func run(_ command: String, notIn others: [String] = []) -> String {
        step += 1
        let output = "\(command.split(separator: " ").last!)-\(step)"
        // As a person would, it waits for a terminal that isn't one of the others to take the keyboard.
        let focused = app.textViews.matching(NSPredicate(format: "hasKeyboardFocus == true")).firstMatch
        XCTAssertTrue(wait(timeout: 10) {
            focused.exists && others.allSatisfy { !(focused.value as? String ?? "").contains($0) }
        }, "A new terminal should take the keyboard. \(app.debugDescription)")
        app.typeText("\(command)-\(step)\n")
        let found = wait(timeout: 20) {
            let value = self.terminal(output)?.value as? String ?? ""
            return !value.isEmpty && others.allSatisfy { !value.contains($0) }
        }
        XCTAssertTrue(found, "\(command) should run in a new terminal. \(app.debugDescription)")
        return output
    }

    /// The visible terminal whose text holds the marker twice, once typed and once printed.
    private func terminal(_ marker: String) -> XCUIElement? {
        app.textViews.allElementsBoundByIndex.first {
            $0.exists && $0.isHittable && ($0.value as? String ?? "").components(separatedBy: marker).count > 2
        }
    }

    /// A menu item on screen, rather than its namesake in the menu bar.
    private func shown(_ title: String) -> XCUIElement? {
        let items = app.menuItems.matching(NSPredicate(format: "title == %@", title))
        _ = wait { items.allElementsBoundByIndex.contains { $0.isHittable } }
        return items.allElementsBoundByIndex.first { $0.isHittable }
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
