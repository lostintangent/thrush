#if os(macOS)
import AppKit
import Testing
import ThrushCore
@testable import Thrush

@MainActor
private struct MacInputFixture {
    let view: TerminalMetalView
    let window: NSWindow
    let input: MacTerminalInput

    init() throws {
        _ = NSApplication.shared
        view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        input = try #require(view.subviews.compactMap { $0 as? MacTerminalInput }.first)
        try #require(view.focusInput())
    }

    func key(_ code: UInt16, characters: String, flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: code))
        input.keyDown(with: event)
    }

    func mouse(_ type: NSEvent.EventType, row: Int, column: Int, clicks: Int = 1,
               flags: NSEvent.ModifierFlags = []) throws {
        let cell = view.cellRect(row: row, column: column)
        let position = input.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: type, location: position, modifierFlags: flags, timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 0, clickCount: clicks, pressure: 1))
        switch type {
        case .leftMouseDown: input.mouseDown(with: event)
        case .leftMouseDragged: input.mouseDragged(with: event)
        case .leftMouseUp: input.mouseUp(with: event)
        default: Issue.record("Unhandled event")
        }
    }

    /// A trackpad event that travels `points`, in a phase of its gesture or of the gesture's momentum.
    func swipe(_ points: Int32, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                         wheel1: points, wheel2: 0, wheel3: 0))
        // Core Graphics numbers a gesture's phases its own way, and its momentum phases in order rather than as flags.
        let phases: [(NSEvent.Phase, Int64)] = [(.began, 1), (.changed, 2), (.ended, 4), (.cancelled, 8), (.mayBegin, 128)]
        let order: [NSEvent.Phase] = [.began, .changed, .ended]
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phases.first { $0.0 == phase }?.1 ?? 0)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase,
                                   value: Int64((order.firstIndex(of: momentum) ?? -1) + 1))
        input.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
    }

    /// Runs the main run loop for `seconds`, so animations and timers in that time finish.
    func wait(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds))
    }
}

// A terminal whose window opens or becomes key with no view holding the keyboard takes it, so the person can type
// and a program that tracks focus hears it. A field the app focused keeps it, and so does the first of two terminals.
@MainActor
@Test func appKitTerminalTakesTheKeyboardOnlyWhileNoViewHoldsIt() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 180), styleMask: .titled,
                          backing: .buffered, defer: false)
    let content = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 180))
    window.contentView = content
    let first = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
    let second = TerminalMetalView(frame: CGRect(x: 320, y: 0, width: 320, height: 180))
    content.addSubview(first)
    content.addSubview(second)
    #expect(first.hasInputFocus && !second.hasInputFocus)

    // A test process can't make its window key, so the check posts what AppKit does.
    func becomeKey() { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
    let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
    content.addSubview(field)
    window.makeFirstResponder(field)
    becomeKey()
    #expect(!first.hasInputFocus && !second.hasInputFocus)

    field.removeFromSuperview()
    second.removeFromSuperview()
    window.makeFirstResponder(nil)
    becomeKey()
    #expect(first.hasInputFocus)
}

@MainActor
@Test func appKitKeepsCompositionLocalAndCommitsExactlyOnce() throws {
    let host = try MacInputFixture()
    let terminal = Terminal(size: .init(columns: 20, rows: 4))
    host.view.display(terminal)
    var writes = [[UInt8]]()
    host.view.onInput = { writes.append(terminal.encode($0)) }
    let unspecified = NSRange(location: NSNotFound, length: 0)
    host.input.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: unspecified)
    host.input.setMarkedText("日本", selectedRange: NSRange(location: 1, length: 1), replacementRange: unspecified)
    #expect(host.input.markedRange() == NSRange(location: 0, length: 2))
    #expect(host.input.selectedRange() == NSRange(location: 1, length: 1))
    #expect(host.input.attributedSubstring(forProposedRange: NSRange(location: 0, length: 2),
                                           actualRange: nil)?.string == "日本")
    #expect(writes.isEmpty)
    let candidate = host.input.firstRect(forCharacterRange: host.input.selectedRange(), actualRange: nil)
    #expect(candidate.height > 0)
    host.input.insertText("日本語", replacementRange: unspecified)
    host.input.unmarkText()
    #expect(writes == [Array("日本語".utf8)])
    #expect(!host.input.hasMarkedText())

    host.input.setMarkedText("🐦", selectedRange: NSRange(location: 2, length: 0), replacementRange: unspecified)
    host.view.cancelPendingInput()
    host.input.unmarkText()
    #expect(writes.count == 1)
}

@MainActor
@Test func appKitFrozenViewAllowsCopyAndDropsPendingComposition() throws {
    let host = try MacInputFixture()
    var shell = Terminal(size: .init(columns: 20, rows: 4))
    _ = shell.write("final output".utf8)
    host.view.display(shell)
    var writes: [Terminal.Input] = []
    host.view.onInput = { writes.append($0) }
    let unspecified = NSRange(location: NSNotFound, length: 0)
    let insertion = NSRange(location: 1, length: 0)
    host.input.setMarkedText("日", selectedRange: insertion, replacementRange: unspecified)
    host.view.setInputAvailability(.blocked, dismissKeyboard: true)
    host.input.setMarkedText("翼", selectedRange: insertion, replacementRange: unspecified)
    host.input.insertText("鳥", replacementRange: unspecified)
    host.input.unmarkText()
    try host.key(36, characters: "\r")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("explicit paste", forType: .string)
    host.input.paste(from: board)
    #expect(!host.input.hasMarkedText())
    #expect(writes.isEmpty)

    host.input.setAccessibilitySelectedTextRange(.init(location: 0, length: 12))
    host.input.copySelection(to: board)
    #expect(board.string(forType: .string) == "final output")
}

@MainActor
@Test func appKitKeysAndPasteUseCurrentTerminalModes() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    host.view.display(terminal)
    var writes = [[UInt8]]()
    host.view.onInput = { writes.append(terminal.encode($0)) }
    try host.key(126, characters: "\u{F700}")
    _ = terminal.write("\u{1b}[?1h\u{1b}[?2004h".utf8)
    try host.key(126, characters: "\u{F700}")
    try host.key(124, characters: "\u{F703}", flags: [.control, .shift])
    try host.key(17, characters: "t", flags: [.control])
    try host.key(48, characters: "\t", flags: [.shift])
    try host.key(122, characters: "\u{F704}")
    try host.key(111, characters: "\u{F70F}", flags: [.shift])
    try host.key(114, characters: "\u{F746}")
    _ = terminal.write("\u{1b}[>1u".utf8)
    try host.key(36, characters: "\r", flags: [.shift])
    try host.key(99, characters: "\u{F706}", flags: [.shift])
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("one\ntwo", forType: .string)
    host.input.paste(from: board)
    #expect(writes == ["\u{1b}[A", "\u{1b}OA", "\u{1b}[1;6C", "\u{14}", "\u{1b}[Z",
                       "\u{1b}OP", "\u{1b}[24;2~", "\u{1b}[2~", "\u{1b}[13;2u", "\u{1b}[13;2~",
                       "\u{1b}[200~one\rtwo\u{1b}[201~"].map { Array($0.utf8) })
}

@MainActor
@Test func appKitVoiceOverAndCopyUseTheDisplayedCells() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 6, rows: 4))
    _ = terminal.write("A翼🐦Zspill\r\nKnown".utf8)
    host.view.display(terminal)
    let known = host.input.accessibilityRange(forLine: 2)
    #expect(host.input.accessibilityString(for: known) == "Known\n")
    #expect(host.input.accessibilityLine(for: known.location) == 2)
    #expect(host.input.accessibilityValue() as? String == "A翼🐦Zspill\nKnown\n")
    let desired = NSRange(location: 1, length: 9)
    host.input.setAccessibilitySelectedTextRange(desired)
    #expect(host.input.accessibilitySelectedText() == "翼🐦Zspill")
    #expect(host.input.accessibilitySelectedTextRange() == desired)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    host.input.copySelection(to: board)
    #expect(board.string(forType: .string) == "翼🐦Zspill")

    // An inclusive selection of the emoji continuation still selects both UTF-16 code units.
    host.view.selection = .init(anchorRow: 0, anchorColumn: 4, headRow: 0, headColumn: 4)
    #expect(host.input.accessibilitySelectedTextRange() == NSRange(location: 2, length: 2))
}

@MainActor
@Test func appKitVoiceOverReadsConcealedTextAsBlankAndCopyKeepsIt() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 12, rows: 2))
    _ = terminal.write("pw \u{1B}[8ms🐦cret\u{1B}[28m!".utf8)
    host.view.display(terminal)
    let blank = String(repeating: " ", count: "s🐦cret".utf16.count)
    host.view.selection = .init(anchorRow: 0, anchorColumn: 3, headRow: 0, headColumn: 9)
    #expect(host.input.accessibilitySelectedText() == blank)
    #expect(host.input.accessibilitySelectedTextRange() == NSRange(location: 3, length: blank.utf16.count))
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    host.input.copySelection(to: board)
    #expect(board.string(forType: .string) == "s🐦cret")
}

@MainActor
@Test func appKitKeepsACollapsedAccessibilityCaretIndependentOfTheShell() throws {
    let host = try MacInputFixture()
    var shell = Terminal(size: .init(columns: 30, rows: 4))
    _ = shell.write("top\r\nRead 🐦 here\r\nPrompt % ".utf8)
    host.view.display(shell)
    var writes: [Terminal.Input] = []
    host.view.onInput = { writes.append($0) }

    host.input.setAccessibilitySelectedTextRange(.init(location: 10, length: 0))
    #expect(host.input.accessibilitySelectedTextRange() == NSRange(location: 9, length: 0))
    let caret = NSRange(location: 11, length: 0) // Just after the two-unit bird.
    host.input.setAccessibilitySelectedTextRange(caret)
    #expect(host.input.accessibilitySelectedTextRange() == caret)
    #expect(host.input.accessibilityInsertionPointLineNumber() == 1)
    #expect(host.input.accessibilitySelectedText() == "")
    #expect(host.view.selection == nil)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.setString("keep", forType: .string)
    host.input.copySelection(to: board)
    #expect(board.string(forType: .string) == "keep")

    _ = shell.write("\u{1B}[1;1Hlonger title\u{1B}[3;10Hnew output".utf8)
    host.view.display(shell)
    let updated = NSRange(location: caret.location + 9, length: 0)
    #expect(host.input.accessibilitySelectedTextRange() == updated)
    #expect(host.input.accessibilityInsertionPointLineNumber() == 1)

    let end = NSRange(location: host.input.accessibilityNumberOfCharacters(), length: 0)
    host.input.setAccessibilitySelectedTextRange(end)
    #expect(host.input.accessibilitySelectedTextRange() == end)
    #expect(host.input.accessibilityInsertionPointLineNumber() == 3)

    host.input.setAccessibilitySelectedTextRange(updated)
    host.view.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    #expect(host.input.accessibilitySelectedTextRange() == updated)

    let word = NSRange(location: updated.location + 1, length: 4)
    host.input.setAccessibilitySelectedTextRange(word)
    #expect(host.input.accessibilitySelectedTextRange() == word)
    #expect(host.input.accessibilitySelectedText() == "here")
    host.input.copySelection(to: board)
    #expect(board.string(forType: .string) == "here")

    host.input.setAccessibilitySelectedTextRange(updated)
    _ = shell.write("\u{1B}[2;1H\u{1B}[2Kremoved\u{1B}[3;1H".utf8)
    host.view.display(shell)
    #expect(host.input.accessibilitySelectedTextRange().location == host.input.accessibilityRange(forLine: 2).location)
    host.input.setAccessibilitySelectedTextRange(.init(location: 1, length: 0))
    host.view.reset()
    host.view.display(shell)
    #expect(host.input.accessibilityInsertionPointLineNumber() == 2)
    #expect(writes.isEmpty)
}

@MainActor
@Test func appKitSelectsWrappedWordsAndHandsReportedDragsToTheShell() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 8, rows: 4))
    _ = terminal.write("Read a wrapped word".utf8)
    host.view.display(terminal)
    try host.mouse(.leftMouseDown, row: 0, column: 7, clicks: 2)
    #expect(host.view.selectedText == "wrapped")
    try host.mouse(.leftMouseDown, row: 0, column: 5)
    try host.mouse(.leftMouseDragged, row: 1, column: 3)
    try host.mouse(.leftMouseUp, row: 1, column: 3)
    #expect(host.view.selectedText == "a wrapp")

    _ = terminal.write("\u{1b}[?1002h\u{1b}[?1006h".utf8)
    host.view.display(terminal)
    var writes = [[UInt8]]()
    host.view.onInput = { writes.append(terminal.encode($0)) }
    try host.mouse(.leftMouseDown, row: 1, column: 2)
    try host.mouse(.leftMouseDragged, row: 1, column: 3)
    try host.mouse(.leftMouseUp, row: 1, column: 3, flags: .shift)
    #expect(writes == ["\u{1b}[<0;3;2M", "\u{1b}[<32;4;2M", "\u{1b}[<4;4;2m"].map { Array($0.utf8) })
}

@MainActor
@Test func appKitShiftPageAndLatestMoveTheReadingLine() throws {
    let host = try MacInputFixture()
    fit(host.view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...10).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    try host.key(116, characters: "\u{F72C}", flags: .shift)
    #expect(host.input.accessibilityString(for: host.input.accessibilityRange(forLine: 0)) == "Line 4\n")
    let action = try #require(host.input.accessibilityCustomActions()?.first)
    #expect(action.handler?() == true)
    waitUntil { !host.view.viewport.isScrolling }
    #expect(host.view.viewport.isAtLatest)
    host.view.setHistoryOffset(2)
    let latest = try #require(host.input.subviews.compactMap { $0 as? MacLatestControl }.first)
    host.input.layoutSubtreeIfNeeded()
    // The glass stays in a window that isn't key, as the toolbar's buttons do.
    #expect(latest.borderShape == .capsule && latest.bezelStyle == .glass && latest.controlSize == .extraLarge
        && latest.isBordered != NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    // AppKit sizes the glass from its label, 16 pt from the trailing and bottom edges.
    let glass = latest.frame.size
    let bordered = NSButton(title: latest.title, image: try #require(latest.image), target: nil, action: nil)
    bordered.bezelStyle = .glass
    bordered.controlSize = .extraLarge
    #expect(glass == bordered.intrinsicContentSize)
    #expect(host.input.bounds.maxX - latest.frame.maxX == 16 && host.input.bounds.maxY - latest.frame.maxY == 16)
    // The opaque backing keeps the glass's size.
    latest.isBordered.toggle()
    host.input.layoutSubtreeIfNeeded()
    #expect(latest.frame.size == glass)
    latest.isBordered.toggle()
    latest.performClick(nil)
    waitUntil { !host.view.viewport.isScrolling }
    #expect(host.view.viewport.isAtLatest && latest.isHidden)
    #expect(host.input.accessibilityString(for: host.input.accessibilityRange(forLine: 0)) == "Line 7\n")
}

/// Wheels and trackpads scroll a program that takes scrolling, and Shift keeps them local.
@MainActor
@Test func appKitScrollingReachesFullScreenProgramsAsWheelReportsOrArrows() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    host.view.display(terminal)
    var sent: [String] = []
    host.view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    func scroll(_ lines: Int32, flags: CGEventFlags = []) throws {
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: lines, wheel2: 0, wheel3: 0))
        wheel.flags = flags
        host.input.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    }
    _ = terminal.write("\u{1b}[?1049h".utf8)
    host.view.display(terminal)
    try scroll(1)
    try scroll(-1, flags: .maskControl)
    try scroll(1, flags: .maskShift)
    #expect(sent == ["\u{1b}[A", "\u{1b}[B"])
}

/// A gesture picks with its first travel, so one whose began event doesn't move still reaches the program.
@MainActor
@Test func appKitGesturePicksWithItsFirstTravel() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\u{1b}[?1049h".utf8)
    host.view.display(terminal)
    var sent: [String] = []
    host.view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let row = Int32(host.view.cellRect(row: 0, column: 0).height.rounded(.up))
    try host.swipe(0, phase: .began)
    try host.swipe(2 * row, phase: .changed)
    try host.swipe(0, phase: .ended)
    #expect(sent == ["\u{1b}[A", "\u{1b}[A"], "\(sent)")
}

/// Momentum belongs to its gesture and keeps its pick. A flick's glide goes on through history, and the glide of a
/// gesture that went to the program goes there too, even once the program stops taking scrolling.
@MainActor
@Test func appKitMomentumKeepsItsGesturesPick() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let row = Int32(host.view.cellRect(row: 0, column: 0).height.rounded(.up))
    let history = try #require(host.input.subviews.first { $0 is NSScrollView })
    try host.swipe(4, phase: .began)
    try host.swipe(row, phase: .changed)
    // On screen, the scroll view's live scroll runs on through the gesture's momentum. Offscreen it ends early.
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: history)
    try host.swipe(row, momentum: .began)
    #expect(host.view.viewport.isScrolling && !host.view.viewport.passes)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: history)
    waitUntil { !host.view.viewport.isScrolling }

    host.view.setHistoryOffset(0)
    var sent: [String] = []
    host.view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    host.view.display(terminal)
    try host.swipe(row, phase: .began)
    try host.swipe(0, phase: .ended)
    #expect(sent.count == 1 && sent.first?.hasPrefix("\u{1b}[<64;") == true)
    _ = terminal.write("\u{1b}[?1000;1006l".utf8)
    host.view.display(terminal)
    try host.swipe(row, momentum: .began)
    #expect(host.view.viewport.passes)
    for _ in 0..<4 { try host.swipe(row, momentum: .changed) }
    try host.swipe(0, momentum: .ended)
    #expect(host.view.viewport.isAtLatest && !host.view.viewport.isScrolling && sent.count == 1)
}

/// Fingers touching the trackpad present one unchanged frame, so the scroll that follows shows on time, and a
/// finger resting there draws nothing more. A scroll that moves before that frame draws takes its place.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func appKitTouchOnTheTrackpadPresentsOneFrame() async throws {
    let host = try MacInputFixture()
    // Only a window on screen draws.
    host.window.orderFront(nil)
    defer { host.window.orderOut(nil) }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    try await waitFor("the terminal's first frame") { host.view.submissionCount > 0 }
    try await Task.sleep(for: .milliseconds(200))
    let drawn = host.view.submissionCount
    try host.swipe(0, phase: .mayBegin)
    try await waitFor("the touch's frame") { host.view.submissionCount > drawn }
    try await Task.sleep(for: .milliseconds(200))
    #expect(host.view.submissionCount == drawn + 1)
    try host.swipe(0, phase: .cancelled)
    try await Task.sleep(for: .milliseconds(200))
    #expect(host.view.submissionCount == drawn + 1)

    try host.swipe(0, phase: .mayBegin)
    host.view.updateViewport { _ = $0.scroll(by: -$0.rowHeight) }
    try await waitFor("the scroll's frame") { host.view.submissionCount > drawn + 1 }
    try await Task.sleep(for: .milliseconds(200))
    #expect(host.view.submissionCount == drawn + 2)
}

/// Output that drops the oldest history under a scroll keeps the reader's line, and the scroll's next travel goes
/// on from it.
@MainActor
@Test func appKitScrollKeepsItsLineWhenHistoryDropsItsOldest() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...1050).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let history = try #require(host.input.subviews.first { $0 is NSScrollView } as? NSScrollView)
    host.view.setHistoryOffset(10)
    let line = try #require(host.view.snapshot?.rows.first?.text)
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: history)
    _ = terminal.write((1...5).map { "\r\nMore \($0)" }.joined().utf8)
    host.view.display(terminal)
    #expect(host.view.snapshot?.rows.first?.text == line)
    let clip = history.contentView
    clip.setBoundsOrigin(NSPoint(x: 0, y: clip.bounds.minY + 1))
    #expect(host.view.viewport.isScrolling && host.view.snapshot?.rows.first?.text == line)
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: history)
}

/// Closing a window ends the scroll in it, even when the app keeps the window to show again as a SwiftUI `Window`
/// scene does. AppKit sends no live scroll's end once the window closes, so output after it shows again stays at
/// the latest.
@MainActor
@Test func appKitClosingTheWindowEndsItsScroll() throws {
    let host = try MacInputFixture()
    host.window.isReleasedWhenClosed = false
    host.window.orderFront(nil)
    defer { host.window.close() }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let history = try #require(host.input.subviews.first { $0 is NSScrollView })
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: history)
    try #require(host.view.viewport.isScrolling && host.view.viewport.isAtLatest)
    host.window.close()
    #expect(!host.view.viewport.isScrolling)
    host.window.orderFront(nil)
    _ = terminal.write((1...30).map { "\r\nMore \($0)" }.joined().utf8)
    host.view.display(terminal)
    #expect(host.view.viewport.isAtLatest && !host.view.viewport.isScrolling)
}

/// A closed window's clip view can still move, as when AppKit lays out a window the app keeps to show again. The
/// terminal keeps its place, so one at the latest is still there, and its next scroll starts there, when the window
/// shows again.
@MainActor
@Test func appKitAClosedWindowKeepsTheTerminalAtTheLatest() throws {
    let host = try MacInputFixture()
    host.window.isReleasedWhenClosed = false
    host.window.orderFront(nil)
    defer { host.window.close() }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let history = try #require(host.input.subviews.first { $0 is NSScrollView } as? NSScrollView)
    try #require(host.view.viewport.isAtLatest && host.view.viewport.position > 0)
    host.window.close()
    history.contentView.scroll(to: .zero)
    #expect(host.view.viewport.isAtLatest)
    host.window.orderFront(nil)
    let scale = host.view.metrics?.scale ?? 1
    let row = CGFloat(host.view.viewport.rowHeight) / scale
    history.contentView.scroll(to: NSPoint(x: 0, y: history.contentView.bounds.minY - row))
    #expect(host.view.viewport.position == host.view.viewport.latest - host.view.viewport.rowHeight)
}

/// A live scroll that ends within half a row of the latest glides there, and output during the glide doesn't leave
/// it short of the new latest.
@MainActor
@Test func appKitLiveScrollThatSnapsToLatestStaysThroughOutput() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    host.view.reducesMotion = false
    let history = try #require(host.input.subviews.first { $0 is NSScrollView } as? NSScrollView)
    let scale = try #require(host.view.metrics?.scale)
    let viewport = host.view.viewport
    NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: history)
    history.contentView.setBoundsOrigin(NSPoint(x: 0, y: CGFloat(viewport.latest - viewport.rowHeight / 4) / scale))
    NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: history)
    try #require(host.view.viewport.isScrolling)
    _ = terminal.write((1...3).map { "\r\nMore \($0)" }.joined().utf8)
    host.view.display(terminal)
    waitUntil { !host.view.viewport.isScrolling }
    let latest = try #require(host.input.subviews.compactMap { $0 as? MacLatestControl }.first)
    #expect(host.view.viewport.isAtLatest && latest.isHidden)
    #expect(Int((history.contentView.bounds.minY * scale).rounded()) == host.view.viewport.position)
}

/// A resize that grows and shrinks back before the next layout leaves the clip view at the position, so the
/// scroller and the next scroll start from the reader's place.
@MainActor
@Test func appKitResizeWithinOneTurnKeepsTheHistoryInStep() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let history = try #require(host.input.subviews.first { $0 is NSScrollView } as? NSScrollView)
    let scale = try #require(host.view.metrics?.scale)
    let size = host.view.frame.size
    host.view.setFrameSize(CGSize(width: size.width, height: 2 * size.height))
    host.view.setFrameSize(size)
    host.view.layoutSubtreeIfNeeded()
    #expect(Int((history.contentView.bounds.minY * scale).rounded()) == host.view.viewport.position)
}

/// A page is a scroll of its own, so it stops Latest's glide and stays where it went.
@MainActor
@Test func appKitPageDuringLatestsGlideStays() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    host.view.setHistoryOffset(10)
    // Latest glides only with motion, and a hosted Mac can ship with Reduce Motion on.
    host.view.reducesMotion = false
    let latest = try #require(host.input.subviews.compactMap { $0 as? MacLatestControl }.first)
    latest.performClick(nil)
    try host.key(116, characters: "\u{F72C}", flags: .shift)
    let paged = host.view.viewport.offset
    host.wait(0.3)
    #expect(paged >= 13 && host.view.viewport.offset == paged && !host.view.viewport.isScrolling)
}

/// While a shorter grid waits for its answer, the Mac keeps the screen's top rows in view, so a scroll that stays
/// between them and the latest moves no row. It still shows Latest, and typing back at the latest hides it.
@MainActor
@Test func appKitShorterGridsWaitShowsLatestForAScrollWithinIt() throws {
    let host = try MacInputFixture()
    fit(host.view, rows: 6)
    var terminal = Terminal(size: .init(columns: 20, rows: 6))
    _ = terminal.write("one\r\n\n\n\n\n$ ".utf8)
    host.view.display(terminal)
    host.view.onInput = { _ = terminal.encode($0) }
    fit(host.view, rows: 3)
    let viewport = host.view.viewport
    try #require(viewport.latest >= 2 * viewport.rowHeight)
    let history = try #require(host.input.subviews.first { $0 is NSScrollView } as? NSScrollView)
    let latest = try #require(host.input.subviews.compactMap { $0 as? MacLatestControl }.first)
    let scale = try #require(host.view.metrics?.scale)
    history.contentView.setBoundsOrigin(NSPoint(x: 0, y: CGFloat(viewport.latest - viewport.rowHeight) / scale))
    #expect(!host.view.viewport.isAtLatest && !latest.isHidden)
    try host.key(0, characters: "a")
    #expect(host.view.viewport.isAtLatest && latest.isHidden)
    #expect(Int((history.contentView.bounds.minY * scale).rounded()) == host.view.viewport.position)
}

/// A ⌘-click opens a web link without reaching a program that tracks the mouse.
@MainActor
@Test func appKitCommandClickOpensWebLinks() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("see \u{1b}]8;;https://example.com/docs\u{1b}\\the docs\u{1b}]8;;\u{1b}\\\u{1b}[?1000;1006h".utf8)
    host.view.display(terminal)
    var opened: [URL] = []
    host.view.openURL = { opened.append($0) }
    var writes = [[UInt8]]()
    host.view.onInput = { writes.append(terminal.encode($0)) }
    try host.mouse(.leftMouseDown, row: 0, column: 5, flags: .command)
    #expect(host.view.engagedLink?.pressed == true)
    try host.mouse(.leftMouseUp, row: 0, column: 5, flags: .command)
    #expect(opened == [try #require(URL(string: "https://example.com/docs"))])
    #expect(writes.isEmpty)
}

/// The pointing hand a ⌘-click shows goes back to the I-beam when a reset or a detach lets go of the link.
@MainActor
@Test func appKitPointerLetsGoOfTheHandWithTheLink() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    let link = "see \u{1b}]8;;https://example.com/docs\u{1b}\\the docs\u{1b}]8;;\u{1b}\\"
    _ = terminal.write(link.utf8)
    host.view.display(terminal)
    try host.mouse(.leftMouseDown, row: 0, column: 5, flags: .command)
    #expect(NSCursor.current === NSCursor.pointingHand)
    _ = terminal.write("\u{1b}c".utf8)
    host.view.display(terminal)
    #expect(host.view.engagedLink == nil && NSCursor.current === NSCursor.iBeam)
    try host.mouse(.leftMouseUp, row: 0, column: 5, flags: .command)

    _ = terminal.write(link.utf8)
    host.view.display(terminal)
    try host.mouse(.leftMouseDown, row: 0, column: 5, flags: .command)
    #expect(NSCursor.current === NSCursor.pointingHand)
    host.view.cancelPendingInput()
    #expect(NSCursor.current === NSCursor.iBeam)
}

/// A link's menu, tooltip and rotor name where it goes, and a file link only copies its path.
@MainActor
@Test func appKitLinksExplainThemselvesInMenusTooltipsAndTheRotor() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("see \u{1b}]8;;https://example.com/docs\u{1b}\\the docs\u{1b}]8;;\u{1b}\\".utf8)
    _ = terminal.write(" or \u{1b}]8;;file://devbox/tmp/a%20b\u{1b}\\a b\u{1b}]8;;\u{1b}\\".utf8)
    host.view.display(terminal)
    var opened: [URL] = []
    host.view.openURL = { opened.append($0) }
    func point(_ column: Int) -> CGPoint {
        let cell = host.view.cellRect(row: 0, column: column)
        return CGPoint(x: cell.midX, y: cell.midY)
    }
    func menu(_ column: Int) throws -> NSMenu {
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: host.input.convert(point(column), to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return try #require(host.input.menu(for: event))
    }

    let web = try menu(5)
    #expect(web.items.map(\.title) == ["Open Link", "Copy Link", "", "Copy", "Paste", "Select All"])
    #expect(web.items[1].representedObject as? String == "https://example.com/docs")
    web.performActionForItem(at: 0)
    #expect(opened == [try #require(URL(string: "https://example.com/docs"))])
    let file = try menu(16)
    #expect(file.items.map(\.title) == ["Copy Path", "", "Copy", "Paste", "Select All"])
    #expect(file.items[0].representedObject as? String == "/tmp/a b")
    #expect(try menu(2).items.map(\.title) == ["Copy", "Paste", "Select All"])

    func tip(_ column: Int) -> String { host.input.view(host.input, stringForToolTip: 0, point: point(column), userData: nil) }
    #expect(tip(5) == "https://example.com/docs\n⌘-click to open")
    #expect(tip(16) == "/tmp/a b")
    #expect(tip(2) == "")

    let rotor = try #require(host.input.accessibilityCustomRotors().first)
    #expect(rotor.type == .link)
    func search(_ direction: NSAccessibilityCustomRotor.SearchDirection, from item: NSAccessibilityCustomRotor.ItemResult?,
                filter: String = "") -> NSAccessibilityCustomRotor.ItemResult? {
        let parameters = NSAccessibilityCustomRotor.SearchParameters()
        parameters.searchDirection = direction
        parameters.currentItem = item
        parameters.filterString = filter
        return host.input.rotor(rotor, resultFor: parameters)
    }
    let first = search(.next, from: nil)
    #expect(first?.customLabel == "the docs")
    #expect(search(.next, from: first)?.customLabel == "a b")
    #expect(search(.previous, from: first) == nil)
    #expect(search(.previous, from: nil)?.customLabel == "a b")
    #expect(search(.next, from: nil, filter: "DOCS")?.customLabel == "the docs")
    let element = try #require(first?.targetElement as? NSAccessibilityElement)
    #expect(element.accessibilityRole() == .link)
    #expect(element.accessibilityURL() == URL(string: "https://example.com/docs"))
    #expect(element.accessibilityPerformPress())
    #expect(opened.count == 2)
    #expect(host.input.accessibilityChildren()?.contains { ($0 as AnyObject) === element } == true)
}

/// ⌘F opens find with the field holding the keyboard, typing finds the newest match, Return goes up to older ones,
/// and Esc ends find with the match selected and the keyboard back in the terminal.
@MainActor
@Test func appKitFindGoesUpThroughHistoryAndEndsOnTheMatch() throws {
    let host = try MacInputFixture()
    host.input.findPasteboard = NSPasteboard.withUniqueName()
    fit(host.view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...10).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    let bar = try #require(host.input.subviews.compactMap { $0 as? MacFindBar }.first)
    #expect(bar.isHidden)

    try host.key(3, characters: "f", flags: .command)
    let editor = try #require(host.window.firstResponder as? FindFieldEditor)
    #expect(!bar.isHidden && bar.field.currentEditor() === editor)
    // The bar floats in the top trailing corner, clear of the scroller, and moves nothing until the person types.
    #expect(bar.frame.minY == 8 && host.input.bounds.maxX - bar.frame.maxX == 16)
    #expect(host.view.viewport.matches.isEmpty && bar.status.isEmpty)

    editor.insertText("line", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(bar.status == "1 of 10")
    editor.insertText(" 1", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(bar.status == "1 of 2" && host.view.viewport.isAtLatest)
    // The count's frame follows its text before the window next draws, so the field never clips it.
    #expect(bar.field.count.frame.width == bar.field.count.intrinsicContentSize.width)
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(bar.status == "2 of 2" && !host.view.viewport.isAtLatest)
    #expect(host.input.accessibilityString(for: host.input.accessibilityRange(forLine: 0)) == "Line 1\n")
    #expect(host.input.findPasteboard.string(forType: .string) == "line 1")

    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(bar.isHidden && host.view.hasInputFocus)
    #expect(host.view.selectedText == "Line 1" && host.view.viewport.matches.isEmpty)
    #expect(host.input.accessibilityString(for: host.input.accessibilityRange(forLine: 0)) == "Line 1\n")
}

/// ⌘E puts the selection on the find pasteboard and ⌘G finds it with the bar closed, leaving the keyboard with the
/// terminal. The Find menu's items reach the terminal through the field, and Match Case narrows the matches.
@MainActor
@Test func appKitFindSharesTheQueryAndAnswersTheFindMenu() throws {
    let host = try MacInputFixture()
    host.input.findPasteboard = NSPasteboard.withUniqueName()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("Error\r\nerror\r\nERROR".utf8)
    host.view.display(terminal)
    let bar = try #require(host.input.subviews.compactMap { $0 as? MacFindBar }.first)
    try host.mouse(.leftMouseDown, row: 1, column: 1, clicks: 2)
    try host.mouse(.leftMouseUp, row: 1, column: 1, clicks: 2)
    try host.key(14, characters: "e", flags: .command)
    #expect(host.input.findPasteboard.string(forType: .string) == "error" && bar.isHidden)
    try host.key(5, characters: "g", flags: .command)
    #expect(!bar.isHidden && host.view.hasInputFocus && bar.status == "1 of 3")

    func menu(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }
    try host.key(3, characters: "f", flags: .command)
    let editor = try #require(host.window.firstResponder as? FindFieldEditor)
    #expect(host.input.validateMenuItem(menu(.previousMatch)) && !host.input.validateMenuItem(menu(.replace)))
    #expect(editor.tryToPerform(#selector(NSResponder.performTextFinderAction(_:)), with: menu(.previousMatch)))
    #expect(bar.status == "3 of 3" && host.window.firstResponder === editor)

    let matchCase = try #require(bar.field.searchMenuTemplate?.items.first)
    #expect(NSApp.sendAction(try #require(matchCase.action), to: matchCase.target, from: matchCase))
    #expect(bar.matchesCase && bar.status == "1 of 1")
}
#endif
