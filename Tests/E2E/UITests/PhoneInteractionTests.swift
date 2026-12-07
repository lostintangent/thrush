import Foundation
import XCTest

/// Drives the installed end-to-end test app through its UIKit accessibility tree and real screen coordinates, along
/// the paths a person takes with the keyboard up: typing at a prompt above the key row, a turn, a Ctrl chord from the
/// key row, selecting and copying a word, finding a word, and scrolling back through history. The runner saves the app's
/// framebuffer at each reviewed state and the intervals of motion.
@MainActor
final class PhoneInteractionTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")
    private var launched = false

    func testDarkInteractions() throws {
        continueAfterFailure = true
        XCUIDevice.shared.appearance = .dark
        try launch(test: "log")
        try assertKeyboard()
        waitForKeyboardToRest()
        Thread.sleep(forTimeInterval: 1)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { origin.withOffset(CGVector(dx: x, dy: y)) }
        let selected = app.staticTexts["Selected text"]
        func note(_ name: String) throws {
            try screenshot(name)
            let value = selected.exists ? (selected.value as? String ?? "") : "<none>"
            let text = "latest shown: \(app.buttons["terminal.latest"].exists)\napp: \(app.frame)\n"
                + "keyboard: \(app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame : .zero)\n"
                + "selected head frame: \(selected.exists ? selected.frame : .zero)\n\(value)"
            save(Data(text.utf8), name: name + "-text", type: "public.plain-text")
        }
        func rows(below top: CGFloat = 60) -> [XCUIElement] {
            let keys = app.keyboards.firstMatch
            let bottom = keys.exists ? keys.frame.minY - 50 : app.frame.height - 40
            return app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' compile '")).allElementsBoundByIndex
                .filter { $0.frame.minY > top && $0.frame.maxY < bottom }
        }
        try note("edge-0-start")

        // Portrait with the keyboard up, a long press drags past the rows' top and holds there.
        var row = try XCTUnwrap(rows().last, app.debugDescription)
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0, thenDragTo: at(row.frame.minX + 72, 2),
                                                      withVelocity: .default, thenHoldForDuration: 3.0)
        try note("edge-1-top-portrait")

        // A long press near the top drags onto the keyboard and holds, scrolling back toward the latest.
        row = try XCTUnwrap(rows().first, app.debugDescription)
        let keys = app.keyboards.firstMatch.frame
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0, thenDragTo: at(row.frame.minX + 72, keys.midY),
                                                      withVelocity: .default, thenHoldForDuration: 0.5)
        try note("edge-2-keyboard-portrait")

        // A word's end handle drags past the top and holds there.
        row = try XCTUnwrap(rows().last, app.debugDescription)
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0)
        Thread.sleep(forTimeInterval: 1)
        try note("edge-3a-word")
        let end = selected.frame
        at(end.maxX, end.maxY + 6).press(forDuration: 0.15, thenDragTo: at(end.maxX, 2), withVelocity: .default,
                                         thenHoldForDuration: 1.5)
        try note("edge-3b-handle-top")

        // With the keyboard down, a long press drags past the rows' bottom and holds.
        app.buttons["Hide Keyboard"].tap()
        Thread.sleep(forTimeInterval: 2)
        row = try XCTUnwrap(rows().first, app.debugDescription)
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0, thenDragTo: at(row.frame.minX + 72, app.frame.height - 3),
                                                      withVelocity: .default, thenHoldForDuration: 0.5)
        try note("edge-4-bottom-nokeyboard")

        // Turned to landscape, a long press drags past the top and holds.
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("app.thrush.e2e.turn" as CFString), nil, nil, true)
        try waitForOrientation(landscape: true)
        Thread.sleep(forTimeInterval: 2)
        try note("edge-5a-landscape")
        row = try XCTUnwrap(rows(below: 30).dropFirst(2).first, app.debugDescription)
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0, thenDragTo: at(row.frame.minX + 72, 1),
                                                      withVelocity: .default, thenHoldForDuration: 1.5)
        try note("edge-5b-top-landscape")
        row = try XCTUnwrap(rows(below: 30).first, app.debugDescription)
        at(row.frame.minX + 72, row.frame.midY).press(forDuration: 1.0, thenDragTo: at(row.frame.minX + 72, app.frame.height - 2),
                                                      withVelocity: .default, thenHoldForDuration: 0.5)
        try note("edge-5c-bottom-landscape")
    }

    /// Typing at the log's prompt keeps it just above the key row.
    private func typeAtPrompt() throws -> XCUIElement {
        let keyboard = app.keyboards.firstMatch
        for character in "inset" { keyboard.keys[String(character)].tap() }
        let prompt = app.staticTexts["thrush$ inset"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 6), app.debugDescription)
        settle { isJustAboveKeys(prompt) }
        try assertJustAboveKeys(prompt, "Typing should keep the prompt just above the key row.")
        XCTAssertFalse(app.buttons["terminal.latest"].exists, "Typing should leave the view at the latest.")
        try screenshot("typing-dark")
        return prompt
    }

    /// A turn with the keyboard up, there and back, keeps the prompt just above the key row and the view at the latest.
    private func turn(keeping prompt: XCUIElement) throws {
        let latest = app.buttons["terminal.latest"]
        for landscape in [true, false] {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                                 CFNotificationName("app.thrush.e2e.turn" as CFString), nil, nil, true)
            try waitForOrientation(landscape: landscape)
            try assertKeyboard()
            // Let the turn's hold release on the new grid's first frame.
            Thread.sleep(forTimeInterval: 1.5)
            settle { isJustAboveKeys(prompt) }
            XCTAssertFalse(latest.exists, "A turn with the keyboard up should leave the view at the latest.")
            try assertJustAboveKeys(prompt, "A turn with the keyboard up should keep the prompt just above the key row.")
            if landscape { try screenshot("turned-dark") }
        }
    }

    /// Tapping the key row's modifier key arms Control for the next key, so the keyboard's C sends Ctrl-C, which the
    /// shell echoes before a new prompt. The key disarms once it's used. Returns the line the chord ended.
    private func control() throws -> XCUIElement {
        let keyboard = app.keyboards.firstMatch
        let modifier = app.buttons["terminal.modifier"]
        modifier.tap()
        XCTAssertEqual(modifier.value as? String, "Armed")
        XCTAssertEqual(modifier.label, "Control")
        try screenshot("control-dark-armed")
        keyboard.keys["c"].tap()
        let interrupted = app.staticTexts["thrush$ inset^C"]
        XCTAssertTrue(interrupted.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(modifier.value as? String, "Off", "The modifier should disarm once a key uses it.")
        return interrupted
    }

    /// A long press on a line selects a word from it and shows the edit menu, whose Copy copies it.
    private func select(in line: XCUIElement) throws {
        // Outlast transient hosted-simulator stalls over UIKit's 0.5 s long-press timer.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: line.frame.minX + 8, dy: line.frame.midY)).press(forDuration: 1.0)
        let selected = app.staticTexts["Selected text"]
        let label = line.label
        let word = NSPredicate { element, _ in
            guard let value = (element as? XCUIElement)?.value as? String else { return false }
            return !value.isEmpty && label.contains(value)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: word, object: selected)], timeout: 6),
                       .completed, "\(selected.value ?? "nothing") isn't a word from \(label)")
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 6), app.debugDescription)
        try screenshot("word-dark-menu")
        copy.tap()
    }

    /// A long press on "compile" in a log line two rows up shows the edit menu, whose Find Selection, behind its
    /// chevron, opens the find navigator above the keyboard on the newest match. Its up arrow goes up to the next, and
    /// Done ends find with that match selected and gives the terminal back the keyboard the navigator's field had.
    private func find(above line: XCUIElement) throws {
        let rows = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '  compile '")).allElementsBoundByIndex
        let row = try XCTUnwrap(rows.last { $0.frame.maxY <= line.frame.minY - line.frame.height }, app.debugDescription)
        // "compile" takes the row's 7th to 13th cells.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: row.frame.minX + 72, dy: row.frame.midY)).press(forDuration: 1.0)
        let selected = app.staticTexts["Selected text"]
        let compile = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'compile'"), object: selected)
        XCTAssertEqual(XCTWaiter.wait(for: [compile], timeout: 6), .completed, "\(selected.value ?? "nothing") isn't compile")
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 6), app.debugDescription)
        // The edit menu's row shows Copy and Select Line, and its chevron opens every action in a list.
        let findSelection = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Find Selection'"))
            .firstMatch
        if !findSelection.exists { app.buttons["Next Page"].tap() }
        XCTAssertTrue(findSelection.waitForExistence(timeout: 6), app.debugDescription)
        findSelection.tap()
        // UIKit reads the count as "1 of 1,002".
        let count = app.staticTexts["find.resultLabel"]
        XCTAssertTrue(count.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(count.label.hasPrefix("1 of "), "Find should start on the newest match, on the last log line.")
        let total = String(count.label.dropFirst("1 of ".count))
        XCTAssertGreaterThan(Int(total.filter(\.isNumber)) ?? 0, 2, "Every log line holds compile.")
        XCTAssertFalse(app.buttons["Esc"].exists, "The navigator should take the key row's place.")
        try screenshot("find-dark-navigator")
        app.buttons["find.previousButton"].tap()
        let next = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "2 of \(total)"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 6), .completed, "The up arrow should go up to the next match.")
        app.buttons["find.doneButton"].tap()
        XCTAssertTrue(count.waitForNonExistence(timeout: 10), "Done should close the navigator.")
        XCTAssertEqual(selected.value as? String, "compile", "Ending find should select the current match.")
        XCTAssertTrue(app.buttons["Esc"].waitForExistence(timeout: 10),
                      "The terminal should take back the keyboard the navigator's field had.")
        try assertKeyboard()
    }

    /// A drag down scrolls back through history and shows Latest, whose tap returns to the latest line.
    private func scrollHistory(back line: XCUIElement) throws {
        let transcript = app.coordinate(withNormalizedOffset: .zero)
        let upper = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.19))
        let lower = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.42))
        upper.press(forDuration: 0.08, thenDragTo: lower)
        let latest = app.buttons["terminal.latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(latest.frame.height, 44)
        try screenshot("history-dark-latest")
        latest.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: latest)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        XCTAssertTrue(line.exists, "Latest should return to the latest lines.")
    }

    /// The grid's last row ends within a row of its 8-point bottom padding above the key row, whose capsule tops the
    /// canvas's inset.
    private func assertJustAboveKeys(_ element: XCUIElement, _ message: String) throws {
        let keys = app.buttons["Esc"]
        XCTAssertTrue(keys.waitForExistence(timeout: 6), app.debugDescription)
        let gap = keys.frame.minY - element.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 7.5, "\(message) \(element.label) ends \(gap) points above the key row.")
        XCTAssertLessThan(gap, 8 + element.frame.height, "\(message) \(element.label) ends \(gap) points above the key row.")
    }

    private func isJustAboveKeys(_ element: XCUIElement) -> Bool {
        let keys = app.buttons["Esc"]
        guard keys.exists, element.exists else { return false }
        let gap = keys.frame.minY - element.frame.maxY
        return gap >= 7.5 && gap < 8 + element.frame.height
    }

    /// Waits until a state the next checks read has held for half a second, or 30 s pass. After a keyboard change or
    /// a turn the shell hears the new size, which a loaded hosted Mac can take seconds to show, so a check waits for
    /// the state rather than a fixed time. The checks that follow report what's wrong when it never arrives.
    private func settle(timeout: TimeInterval = 30, until condition: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(timeout)
        var since: Date?
        while Date.now < deadline {
            if condition() {
                since = since ?? .now
                if Date.now.timeIntervalSince(since!) >= 0.5 { return }
            } else {
                since = nil
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    /// Waits until the keyboard and the key row stay where they are, so taps land on keys that have stopped moving.
    private func waitForKeyboardToRest() {
        let keyboard = app.keyboards.firstMatch
        let keys = app.buttons["Esc"]
        var last: [CGRect] = []
        settle {
            let now = [keyboard.frame, keys.frame]
            defer { last = now }
            return now == last
        }
    }

    private func launch(test: String) throws {
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_CAPTURE_ENDPOINT"])
        app.launchArguments = ["--endpoint", address, "--test", test, "--keyboard", "--capture-state"]
        app.launch()
        launched = true
    }

    private func waitForOrientation(landscape: Bool) throws {
        let displayed = NSPredicate { [app] _, _ in (app.frame.width > app.frame.height) == landscape }
        let ready = XCTNSPredicateExpectation(predicate: displayed, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed)
    }

    private func assertKeyboard() throws {
        let keyboard = app.keyboards.firstMatch
        // The system's keyboard process draws the keyboard. On a loaded hosted Mac it has taken 95 s to attach to a
        // new launch, showing only the app's own key row until then, so a launch's keyboard waits longer.
        XCTAssertTrue(keyboard.waitForExistence(timeout: launched ? 150 : 12), app.debugDescription)
        launched = false
        let keys = ["Esc", "Control", "Tab", "Left arrow", "Up arrow", "Down arrow", "Right arrow", "Hide Keyboard"]
        for name in keys {
            let key = app.buttons[name]
            XCTAssertTrue(key.exists, name)
            XCTAssertGreaterThanOrEqual(key.frame.width, 44, name)
            // Landscape's 36-point capsule floats 8 points above the keyboard, and its keys take
            // taps down to the keyboard's edge, so every target stays 44 points tall.
            XCTAssertGreaterThanOrEqual(key.frame.height, 36, name)
            XCTAssertGreaterThanOrEqual(keyboard.frame.minY - key.frame.minY, 44, name)
        }
    }

    private func screenshot(_ name: String) throws {
        save(XCUIScreen.main.screenshot().pngRepresentation, name: name, type: "public.png")
    }

    private func save(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = "thrush-e2e__" + name + "__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
