import Foundation
import XCTest

/// Drives the installed end-to-end test app through its UIKit accessibility tree and real screen coordinates, along
/// the paths a person takes with the keyboard up: typing at a prompt above the key row, a turn, a Ctrl chord from the
/// key row, selecting and copying a word, finding a word, and scrolling back through history. The runner saves the app's
/// framebuffer at each reviewed state and the intervals of motion.
@MainActor
final class PhoneInteractionTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")
    private var launched: (test: String, time: Date)?

    func testDarkInteractions() throws {
        continueAfterFailure = false
        let previousAppearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = previousAppearance }
        // The log fills the screen down to its prompt, so the keyboard sends its last rows to history.
        try launch(test: "log")
        try assertKeyboard()
        waitForKeyboardToRest()
        let prompt = try typeAtPrompt()
        try turn(keeping: prompt)
        let chord = try control()
        try select(in: chord)
        try find(above: chord)
        try scrollHistory(back: chord)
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
        let start = Date.now.timeIntervalSince1970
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
        try finishClip("turn-dark", since: start)
    }

    /// Tapping the key row's modifier key arms Control for the next key, so the keyboard's C sends Ctrl-C, which the
    /// shell echoes before a new prompt. The key disarms once it's used. Returns the line the chord ended.
    private func control() throws -> XCUIElement {
        let keyboard = app.keyboards.firstMatch
        let modifier = app.buttons["terminal.modifier"]
        let start = Date.now.timeIntervalSince1970
        modifier.tap()
        XCTAssertEqual(modifier.value as? String, "Armed")
        XCTAssertEqual(modifier.label, "Control")
        try screenshot("control-dark-armed")
        keyboard.keys["c"].tap()
        let interrupted = app.staticTexts["thrush$ inset^C"]
        XCTAssertTrue(interrupted.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertEqual(modifier.value as? String, "Off", "The modifier should disarm once a key uses it.")
        try finishClip("control-dark", since: start)
        return interrupted
    }

    /// A long press on a line selects a word from it and shows the edit menu, whose Copy copies it.
    private func select(in line: XCUIElement) throws {
        let start = Date.now.timeIntervalSince1970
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
        try finishClip("select-dark", since: start)
    }

    /// A long press on "compile" in a log line two rows up shows the edit menu, whose Find Selection, on its second
    /// page, opens the find navigator above the keyboard on the newest match. Its up arrow goes up to the next, and
    /// Done ends find with that match selected and gives the terminal back the keyboard the navigator's field had.
    private func find(above line: XCUIElement) throws {
        let rows = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '  compile '")).allElementsBoundByIndex
        let row = try XCTUnwrap(rows.last { $0.frame.maxY <= line.frame.minY - line.frame.height }, app.debugDescription)
        let start = Date.now.timeIntervalSince1970
        // "compile" takes the row's 7th to 13th cells.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: row.frame.minX + 72, dy: row.frame.midY)).press(forDuration: 1.0)
        let selected = app.staticTexts["Selected text"]
        let compile = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'compile'"), object: selected)
        XCTAssertEqual(XCTWaiter.wait(for: [compile], timeout: 6), .completed, "\(selected.value ?? "nothing") isn't compile")
        XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 6), app.debugDescription)
        // The edit menu shows a page of actions at a time, and Find Selection follows Copy and Select Line.
        let findSelection = app.menuItems["Find Selection"]
        let nextPage = app.buttons["Next Page"]
        for _ in 0..<3 where !findSelection.exists && nextPage.exists {
            nextPage.tap()
            _ = findSelection.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(findSelection.exists, app.debugDescription)
        findSelection.tap()
        let count = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ of [0-9]+'")).firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 10), app.debugDescription)
        let total = try XCTUnwrap(count.label.split(separator: " ").last.flatMap { Int($0) })
        XCTAssertEqual(count.label, "1 of \(total)", "Find should start on the newest match, on the last log line.")
        XCTAssertGreaterThan(total, 2, "Every log line holds compile.")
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
        try finishClip("find-dark", since: start)
    }

    /// A drag down scrolls back through history and shows Latest, whose tap returns to the latest line.
    private func scrollHistory(back line: XCUIElement) throws {
        let transcript = app.coordinate(withNormalizedOffset: .zero)
        let upper = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.19))
        let lower = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.42))
        let start = Date.now.timeIntervalSince1970
        upper.press(forDuration: 0.08, thenDragTo: lower)
        let latest = app.buttons["terminal.latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(latest.frame.height, 44)
        try screenshot("history-dark-latest")
        latest.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: latest)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        XCTAssertTrue(line.exists, "Latest should return to the latest lines.")
        try finishClip("history-dark", since: start)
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
        launchApp()
        launched = (test, .now)
    }

    /// The simulator can fail to start or stop the app before any of Thrush runs. A launch it fails that way gets one
    /// more try, which this logs on a line the runner names in checks.json. Any other launch failure fails the test.
    private static let simulatorLaunchFailures = ["does not have a process ID", "Failed to terminate"]
    private var launchFailure: String?
    private var retryingLaunch = false

    override func record(_ issue: XCTIssue) {
        // A launch the simulator fails can record more issues on its way out, which belong to the same failure.
        if retryingLaunch, launchFailure != nil
            || Self.simulatorLaunchFailures.contains(where: issue.compactDescription.contains) {
            launchFailure = launchFailure ?? issue.compactDescription
            return
        }
        super.record(issue)
    }

    private func launchApp() {
        launchFailure = nil
        retryingLaunch = true
        app.launch()
        retryingLaunch = false
        if let launchFailure {
            print("Retrying after the simulator failed: launch: \(launchFailure)")
            app.launch()
        }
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
        XCTAssertTrue(keyboard.waitForExistence(timeout: launched == nil ? 12 : 150), app.debugDescription)
        if let launched {
            print(String(format: "The %@ launch's keyboard appeared after %.1f s.", launched.test,
                         Date.now.timeIntervalSince(launched.time)))
            self.launched = nil
        }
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

    private func finishClip(_ name: String, since start: TimeInterval) throws {
        let data = try JSONEncoder().encode([start, Date.now.timeIntervalSince1970])
        save(data, name: name, type: "public.json")
    }

    private func save(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = "thrush-e2e__" + name + "__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
