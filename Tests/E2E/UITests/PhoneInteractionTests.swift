import Foundation
import XCTest

/// Drives the installed end-to-end test app through its UIKit accessibility tree and real screen coordinates.
/// The runner saves the app's framebuffer at each reviewed state and the intervals of motion.
@MainActor
final class PhoneInteractionTests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "app.thrush.e2e")
    private var launched: (test: String, time: Date)?
    private static let wrappedText = "1024  compile units/café/界/e\u{301}/long-dependency/with/nested-source-folders/unit-1024.h"

    func testDarkInteractions() throws { try capture(appearance: "dark") }
    func testLightInteractions() throws { try capture(appearance: "light") }

    private func capture(appearance: String) throws {
        continueAfterFailure = false
        let previousAppearance = XCUIDevice.shared.appearance
        XCUIDevice.shared.appearance = appearance == "dark" ? .dark : .light
        defer { XCUIDevice.shared.appearance = previousAppearance }
        try launch(test: "shell")
        try waitForOrientation(landscape: false)
        let built = app.staticTexts["Build complete."]
        XCTAssertTrue(built.waitForExistence(timeout: 12), app.debugDescription)
        try assertKeyboard()
        try screenshot("shell-\(appearance)-portrait")
        try captureControl(appearance: appearance)
        let top = try captureHigherPrompt(appearance: appearance)
        try captureProgram(appearance: appearance, top: top)

        // The log fills the screen down to its prompt, so the keyboard sends its last rows to history.
        try launch(test: "log")
        let wrapped = app.staticTexts[Self.wrappedText]
        XCTAssertTrue(wrapped.waitForExistence(timeout: 30), app.debugDescription)
        try captureKeyboard(appearance: appearance, top: top, keeping: wrapped)
        try captureTranscript(appearance: appearance, wrapped: wrapped)
        try captureLastLine(appearance: appearance)
        try captureTurn(appearance: appearance)

        // The simulated Duo's resizable scene doesn't turn with the device, so the shell opens turned instead.
        try launch(test: "shell", landscape: true)
        try waitForOrientation(landscape: true)
        XCTAssertTrue(built.waitForExistence(timeout: 12), "Landscape should keep the build completion line above the prompt.")
        try assertKeyboard()
        try screenshot("shell-\(appearance)-landscape")
        try captureLandscapeControl(appearance: appearance)
    }

    /// Taps the modifier key to arm Control, chooses Shift from the chooser it raises, then holds the key
    /// and slides to Option.
    private func captureControl(appearance: String) throws {
        let modifier = app.buttons["terminal.modifier"]
        let choices = ["control", "option", "shift"].map { app.buttons["terminal.modifier.\($0)"] }
        let start = Date.now.timeIntervalSince1970
        modifier.tap()
        XCTAssertEqual(modifier.value as? String, "Armed")
        XCTAssertTrue(choices[2].waitForExistence(timeout: 3), app.debugDescription)
        // The chooser floats above the row with its Ctrl over the key, and every choice takes a 44-point tap.
        XCTAssertEqual(choices[0].frame.midX, modifier.frame.midX, accuracy: 1)
        for choice in choices {
            XCTAssertGreaterThanOrEqual(choice.frame.width, 44, choice.identifier)
            XCTAssertGreaterThanOrEqual(choice.frame.height, 44, choice.identifier)
            XCTAssertLessThanOrEqual(choice.frame.maxY, modifier.frame.minY - 7, choice.identifier)
        }
        try screenshot("control-\(appearance)-armed")
        // Choosing from the chooser proves its taps land though it floats above the keyboard's own window.
        choices[2].tap()
        XCTAssertEqual(modifier.label, "Shift")
        try screenshot("control-\(appearance)-shift")
        modifier.tap()
        let lowered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: choices[2])
        XCTAssertEqual(XCTWaiter.wait(for: [lowered], timeout: 3), .completed)
        XCTAssertEqual(modifier.value as? String, "Off")

        // Option's center sits 64 points right of Ctrl's and 32 points above the row.
        let key = modifier.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        key.press(forDuration: 0.6, thenDragTo: key.withOffset(CGVector(dx: 64, dy: -(modifier.frame.height / 2 + 32))))
        XCTAssertEqual(modifier.label, "Option")
        XCTAssertEqual(modifier.value as? String, "Armed")
        try screenshot("control-\(appearance)-option")
        modifier.tap()
        XCTAssertEqual(modifier.value as? String, "Off")
        try finishClip("control-\(appearance)", since: start)
    }

    /// In landscape the chooser slims with the row, and its choices take taps beyond their 36-point capsule.
    private func captureLandscapeControl(appearance: String) throws {
        let modifier = app.buttons["terminal.modifier"]
        let choices = ["control", "option", "shift"].map { app.buttons["terminal.modifier.\($0)"] }
        modifier.tap()
        XCTAssertTrue(choices[2].waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(choices[0].frame.midX, modifier.frame.midX, accuracy: 1)
        for choice in choices {
            XCTAssertGreaterThanOrEqual(choice.frame.width, 44, choice.identifier)
            XCTAssertLessThanOrEqual(choice.frame.maxY, modifier.frame.minY - 7, choice.identifier)
        }
        choices[2].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -3)).tap()
        XCTAssertEqual(modifier.label, "Shift")
        try screenshot("control-\(appearance)-landscape")
        modifier.tap()
        XCTAssertEqual(modifier.value as? String, "Off")
    }

    /// The log is taller than the canvas, so with the keyboard up its prompt ends just above the key row. Hiding the
    /// keyboard with the key row's button brings back the rows the rise sent to history, above the same lines, with
    /// the prompt at the canvas's bottom and no Latest. Tapping the transcript raises the keyboard over the same lines
    /// again. The runner checks that each change sent one resize with the same columns.
    private func captureKeyboard(appearance: String, top: CGFloat, keeping line: XCUIElement) throws {
        try assertKeyboard()
        // Let the launch's keyboard come to rest before the clip begins.
        waitForKeyboardToRest()
        let keyboard = app.keyboards.firstMatch
        let latest = app.buttons["terminal.latest"]
        let start = Date.now.timeIntervalSince1970
        for character in "inset" { keyboard.keys[String(character)].tap() }
        let prompt = app.staticTexts["thrush$ inset"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 6), app.debugDescription)
        settle { isJustAboveKeys(prompt) }
        try assertJustAboveKeys(prompt, "Typing should keep the prompt just above the key row.")
        let shown = try lines(from: top)

        app.buttons["Hide Keyboard"].tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 6), .completed)
        // The screen settles back to the canvas's bottom, bringing back the rows above the prompt.
        settle { line.exists && !latest.exists && isAtBottom(prompt) && ((try? lines(from: top))?.count ?? 0) > shown.count }
        XCTAssertTrue(line.exists, "Hiding the keyboard should keep the wrapped line in view.")
        XCTAssertFalse(latest.exists, "Hiding the keyboard should leave the view at the latest.")
        try assertAtBottom(prompt)
        let all = try lines(from: top)
        XCTAssertGreaterThan(all.count, shown.count, "Hiding the keyboard should bring back the rows above the prompt.")
        XCTAssertEqual(all.suffix(shown.count).map { $0.label }, shown.map { $0.label },
                       "Hiding the keyboard should keep the lines it showed above the keyboard.")
        try screenshot("keyboard-\(appearance)-hidden")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        try assertKeyboard()
        settle {
            line.exists && !latest.exists && isJustAboveKeys(prompt)
                && (try? lines(from: top))?.map({ $0.label }) == shown.map({ $0.label })
        }
        XCTAssertTrue(line.exists, "Showing the keyboard should keep the wrapped line in view.")
        XCTAssertFalse(latest.exists, "Showing the keyboard should leave the view at the latest.")
        try assertJustAboveKeys(prompt, "Showing the keyboard should lift the prompt just above the key row.")
        XCTAssertEqual(try lines(from: top).map { $0.label }, shown.map { $0.label },
                       "Showing the keyboard should show the same lines above it.")
        try screenshot("keyboard-\(appearance)-shown")
        try finishClip("keyboard-\(appearance)", since: start)
    }

    /// A prompt near the top, which the keyboard doesn't cover, stays where it is as the keyboard hides and shows
    /// again. Returns the top of the grid's first row.
    private func captureHigherPrompt(appearance: String) throws -> CGFloat {
        try launch(test: "prompt")
        try assertKeyboard()
        waitForKeyboardToRest()
        let keyboard = app.keyboards.firstMatch
        let latest = app.buttons["terminal.latest"]
        let start = Date.now.timeIntervalSince1970
        for character in "short" { keyboard.keys[String(character)].tap() }
        let prompt = app.staticTexts["thrush$ short"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 6), app.debugDescription)
        try assertAboveKeys(prompt, "Typing should keep the prompt above the key row.")
        let top = prompt.frame.minY

        app.buttons["Hide Keyboard"].tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 6), .completed)
        XCTAssertTrue(holds { abs(prompt.frame.minY - top) <= 0.5 && !latest.exists },
                      "Hiding the keyboard should leave the prompt in place and the view at the latest throughout.")
        XCTAssertEqual(prompt.frame.minY, top, accuracy: 0.5, "Hiding the keyboard should leave the prompt in place.")
        XCTAssertFalse(latest.exists, "Hiding the keyboard should leave the view at the latest.")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        try assertKeyboard()
        XCTAssertTrue(holds { abs(prompt.frame.minY - top) <= 0.5 && !latest.exists },
                      "Showing the keyboard should leave the prompt in place and the view at the latest throughout.")
        XCTAssertEqual(prompt.frame.minY, top, accuracy: 0.5, "Showing the keyboard should leave the prompt in place.")
        XCTAssertFalse(latest.exists, "Showing the keyboard should leave the view at the latest.")
        try finishClip("prompt-\(appearance)", since: start)
        return top
    }

    /// A full-screen program lays its page out for the rows above the keyboard, so its first row shows at the grid's
    /// top and its footer ends just above the key row. It lays the page out again as the keyboard hides, shows, and
    /// changes height for the emoji keyboard and back, while its first row stays at the grid's top.
    private func captureProgram(appearance: String, top: CGFloat) throws {
        let keyboard = app.keyboards.firstMatch
        let latest = app.buttons["terminal.latest"]
        keyboard.buttons["Return"].tap()
        for character in "agent" { keyboard.keys[String(character)].tap() }
        keyboard.buttons["Return"].tap()
        let footer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '⌃C quit'")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 6), app.debugDescription)
        // The program lays its page out again after each change, once the shell hears the new size.
        func pageFits(keyboard: Bool = true) -> Bool {
            guard let first = (try? lines(from: top))?.first else { return false }
            return first.label == "• The page fits above the keyboard." && abs(first.frame.minY - top) <= 0.5
                && !latest.exists && (keyboard ? isJustAboveKeys(footer) : isAtBottom(footer))
        }
        func assertPage(_ change: String, keyboard: Bool = true) throws {
            settle { pageFits(keyboard: keyboard) }
            let first = try XCTUnwrap(try lines(from: top).first, app.debugDescription)
            XCTAssertEqual(first.label, "• The page fits above the keyboard.", change)
            XCTAssertEqual(first.frame.minY, top, accuracy: 0.5, change)
            XCTAssertFalse(latest.exists, change)
            if keyboard {
                try assertJustAboveKeys(footer, change)
            } else {
                try assertAtBottom(footer)
            }
        }
        try assertPage("The program's page should fit above the keyboard.")
        try screenshot("agent-\(appearance)-keyboard")

        let start = Date.now.timeIntervalSince1970
        app.buttons["Hide Keyboard"].tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 6), .completed)
        try assertPage("Hiding the keyboard should fill the canvas with the program's page.", keyboard: false)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        try assertKeyboard()
        try assertPage("Showing the keyboard should fit the program's page above it again.")

        let height = keyboard.frame.height
        app.buttons["Emoji"].tap()
        let letters = app.buttons["letters"]
        XCTAssertTrue(letters.waitForExistence(timeout: 6), app.debugDescription)
        settle { keyboard.frame.height > height && pageFits() }
        XCTAssertGreaterThan(keyboard.frame.height, height, "The emoji keyboard should be taller.")
        try assertPage("A taller keyboard should fit the program's page above it.")
        letters.tap()
        XCTAssertTrue(keyboard.keys["a"].waitForExistence(timeout: 6), app.debugDescription)
        try assertPage("A shorter keyboard should fit the program's page above it.")
        try finishClip("agent-\(appearance)", since: start)
    }

    /// A turn with the keyboard up, there and back, keeps the log's prompt just above the key row and the view at the
    /// latest. The runner checks that each turn sent one resize with new columns.
    private func captureTurn(appearance: String) throws {
        try launch(test: "log")
        try assertKeyboard()
        Thread.sleep(forTimeInterval: 0.75)
        let keyboard = app.keyboards.firstMatch
        let latest = app.buttons["terminal.latest"]
        for character in "turn" { keyboard.keys[String(character)].tap() }
        let prompt = app.staticTexts["thrush$ turn"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 6), app.debugDescription)
        let start = Date.now.timeIntervalSince1970
        for landscape in [true, false] {
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                                 CFNotificationName("app.thrush.e2e.turn" as CFString), nil, nil, true)
            try waitForOrientation(landscape: landscape)
            try assertKeyboard()
            // Let the turn's hold release on the new grid's first frame.
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertFalse(latest.exists, "A turn with the keyboard up should leave the view at the latest.")
            try assertJustAboveKeys(prompt, "A turn with the keyboard up should keep the prompt just above the key row.")
            if landscape { try screenshot("keyboard-\(appearance)-turned") }
        }
        try finishClip("turn-\(appearance)", since: start)
    }

    private func assertAboveKeys(_ element: XCUIElement, _ message: String) throws {
        let keys = app.buttons["Esc"]
        XCTAssertTrue(keys.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertLessThanOrEqual(element.frame.maxY, keys.frame.minY + 0.5, message)
        XCTAssertGreaterThan(element.frame.minY, app.frame.minY, message)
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

    /// Within a row of the grid's 8-point bottom padding, so no band opens below the last row.
    private func assertAtBottom(_ frame: CGRect, in container: CGRect, label: String) {
        XCTAssertGreaterThanOrEqual(container.maxY - frame.maxY, 7.5, label)
        XCTAssertLessThan(container.maxY - frame.maxY, 8 + frame.height, label)
    }

    private func assertAtBottom(_ element: XCUIElement) throws {
        assertAtBottom(element.frame, in: app.frame, label: element.label)
    }

    private func isJustAboveKeys(_ element: XCUIElement) -> Bool {
        let keys = app.buttons["Esc"]
        guard keys.exists, element.exists else { return false }
        let gap = keys.frame.minY - element.frame.maxY
        return gap >= 7.5 && gap < 8 + element.frame.height
    }

    private func isAtBottom(_ frame: CGRect, in container: CGRect) -> Bool {
        let gap = container.maxY - frame.maxY
        return gap >= 7.5 && gap < 8 + frame.height
    }

    private func isAtBottom(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        return isAtBottom(element.frame, in: app.frame)
    }

    /// Waits until a state the next checks read has held for half a second, or 30 s pass. After a keyboard change
    /// the shell hears the new size and the program lays its page out again, which a loaded hosted Mac can take
    /// seconds to show, so a check waits for the state rather than a fixed time. The checks that follow report
    /// what's wrong when it never arrives.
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

    /// Whether a state that should stay as it is holds at every look for 0.75 s.
    private func holds(_ condition: () -> Bool) -> Bool {
        let end = Date.now.addingTimeInterval(0.75)
        repeat {
            guard condition() else { return false }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date.now < end
        return condition()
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

    private func staticTexts(in element: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
        (element.elementType == .staticText ? [element] : []) + element.children.flatMap(staticTexts(in:))
    }

    /// The terminal's lines in view from the grid's top down, in one pass over the accessibility tree. Lines span the
    /// grid's columns, wider than any other text, and rows carried above the grid's top are out of view.
    private func lines(from top: CGFloat) throws -> [(label: String, frame: CGRect)] {
        let all = staticTexts(in: try app.snapshot())
        let columns = all.map(\.frame.width).max() ?? 0
        return all.filter { $0.frame.width > columns - 1 && $0.frame.minY >= top - 0.5 }
            .sorted { $0.frame.minY < $1.frame.minY }
            .map { ($0.label, $0.frame) }
    }

    private func captureTranscript(appearance: String, wrapped: XCUIElement) throws {
        let transcript = app.coordinate(withNormalizedOffset: .zero)
        let wordPoint = transcript.withOffset(CGVector(dx: wrapped.frame.minX + 8,
                                                       dy: wrapped.frame.minY + 8))
        let select = Date.now.timeIntervalSince1970
        // Outlast transient hosted-simulator stalls over UIKit's 0.5 s long-press timer.
        wordPoint.press(forDuration: 1.0)
        let selected = app.staticTexts["Selected text"]
        XCTAssertTrue(selected.waitForExistence(timeout: 6))
        XCTAssertEqual(selected.value as? String, "1024")
        let selectLine = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Select Line'")).firstMatch
        XCTAssertTrue(selectLine.waitForExistence(timeout: 6), app.debugDescription)
        try screenshot("word-\(appearance)-menu")
        selectLine.tap()
        let full = NSPredicate(format: "value == %@", Self.wrappedText)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: full, object: selected)], timeout: 5), .completed)
        try screenshot("line-\(appearance)-selected")
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy'")).firstMatch
        if !copy.exists || !copy.isHittable {
            // UIKit can dismiss the edit menu after an action. Tap inside the
            // highlighted line, clear of its handles, to reopen the menu.
            transcript.withOffset(CGVector(dx: wrapped.frame.midX, dy: wrapped.frame.minY + 8)).tap()
        }
        XCTAssertTrue(copy.waitForExistence(timeout: 6))
        copy.tap()
        try finishClip("select-\(appearance)", since: select)

        let upper = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.19))
        let lower = transcript.withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.42))
        let history = Date.now.timeIntervalSince1970
        upper.press(forDuration: 0.08, thenDragTo: lower)
        let latest = app.buttons["terminal.latest"]
        XCTAssertTrue(latest.waitForExistence(timeout: 6))
        XCTAssertGreaterThanOrEqual(latest.frame.height, 44)
        try screenshot("history-\(appearance)-latest")
        latest.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: latest)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed)
        let live = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1030  compile'")).firstMatch
        XCTAssertTrue(live.exists)
        try finishClip("history-\(appearance)", since: history)
    }

    /// With the keyboard down, the last row runs on under the home indicator, and a long press there still selects.
    private func captureLastLine(appearance: String) throws {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            app.buttons["Hide Keyboard"].tap()
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
            XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 6), .completed)
        }
        // Terminal lines span the grid's columns, wider than any other text, even where the status bar insets the
        // grid from the window. The log fills the grid down to its prompt.
        func lastLine() throws -> (label: String, frame: CGRect, container: CGRect)? {
            let root = try app.snapshot()
            let texts = staticTexts(in: root)
            let columns = texts.map(\.frame.width).max() ?? 0
            guard let line = texts.filter({ $0.frame.width > columns - 1 })
                .max(by: { $0.frame.maxY < $1.frame.maxY }) else { return nil }
            return (line.label, line.frame, root.frame)
        }
        settle { (try? lastLine()).map { isAtBottom($0.frame, in: $0.container) } ?? false }
        let last = try XCTUnwrap(try lastLine(), app.debugDescription)
        // Below the home indicator's safe area.
        assertAtBottom(last.frame, in: last.container, label: last.label)
        let label = last.label
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: last.frame.minX + 8, dy: last.frame.midY)).press(forDuration: 1.0)
        let selected = app.staticTexts["Selected text"]
        let word = NSPredicate { element, _ in
            guard let value = (element as? XCUIElement)?.value as? String else { return false }
            return !value.isEmpty && label.contains(value)
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: word, object: selected)], timeout: 6),
                       .completed, "\(selected.value ?? "nothing") isn't from the last line, \(label)")
        try screenshot("line-\(appearance)-last")
    }

    private func launch(test: String, landscape: Bool = false) throws {
        let address = try XCTUnwrap(ProcessInfo.processInfo.environment["THRUSH_CAPTURE_ENDPOINT"])
        app.launchArguments = ["--endpoint", address, "--test", test, "--keyboard", "--capture-state"]
        if landscape {
            app.launchArguments.append("--capture-landscape")
        }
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
