#if os(macOS)
import AppKit
import SwiftUI
import Testing
import ThrushFixtures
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

    func key(_ code: UInt16, characters: String, ignoringModifiers: String? = nil,
             flags: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: characters,
                                                 charactersIgnoringModifiers: ignoringModifiers ?? characters,
                                                 isARepeat: false, keyCode: code))
        input.keyDown(with: event)
    }

    func mouse(_ type: NSEvent.EventType, row: Int, column: Int, clicks: Int = 1,
               flags: NSEvent.ModifierFlags = []) throws {
        let cell = view.cellRect(.init(row: row, column: column))
        let position = input.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil)
        let event = try #require(NSEvent.mouseEvent(with: type, location: position, modifierFlags: flags, timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   eventNumber: 0, clickCount: clicks, pressure: 1))
        switch type {
        case .leftMouseDown: input.mouseDown(with: event)
        case .leftMouseDragged: input.mouseDragged(with: event)
        case .leftMouseUp: input.mouseUp(with: event)
        case .mouseMoved: input.mouseMoved(with: event)
        default: Issue.record("Unhandled event")
        }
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

/// A panel that counts as the key window of an active app, which a test process's windows never are.
@MainActor private final class KeyPanel: NSPanel {
    override var isKeyWindow: Bool { true }
}

/// A terminal an app follows with SwiftUI's `FocusState`.
@MainActor private struct FocusedTerminal: View {
    let client: TerminalClient
    let metalView: TerminalMetalView
    let heard: (Bool) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        TerminalView(client)
            .environment(\.terminalProbe, .init(metalView: metalView, isVisible: true))
            .focused($focused)
            .onChange(of: focused) { heard(focused) }
    }
}

// A terminal that takes the keyboard as it joins a window draws its first frame focused, and SwiftUI hears it has the
// keyboard, so an app's `FocusState` reads true. A tab moved to a new window shows its screen in that first frame.
@MainActor @Test func appKitTerminalThatTakesTheKeyboardAsItJoinsAWindowDrawsFocusedAndTellsSwiftUI() async throws {
    _ = NSApplication.shared
    // Its renderer is ready as it lays out, as every view's after the first is, so it draws as it shows.
    _ = try await MetalContext.make()
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in pty })
    let rect = CGRect(x: 0, y: 0, width: 440, height: 240)
    let shown = TerminalMetalView(frame: .zero)
    let tab = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    tab.isReleasedWhenClosed = false
    tab.contentView = NSHostingView(rootView: TerminalView(client)
        .environment(\.terminalProbe, .init(metalView: shown, isVisible: true)))
    defer { tab.close() }
    try await waitFor("the shell") { shown.acceptsTerminalInput }
    await pty.emit("$ ")
    try await waitFor("the prompt") { shown.viewport.shown.contains { $0.text.hasPrefix("$") } }

    let moved = TerminalMetalView(frame: .zero)
    var firstFrameFocused: Bool?
    moved.onFrameSubmitted = { _, _, _ in
        if firstFrameFocused == nil { firstFrameFocused = moved.drawsFocused }
    }
    var heard = false
    let window = KeyPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                          defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: FocusedTerminal(client: client, metalView: moved) { heard = $0 })
    defer { window.close() }
    try await waitFor("the first frame") { firstFrameFocused != nil }
    #expect(firstFrameFocused == true)
    try await waitFor("SwiftUI hearing the terminal has the keyboard") { heard }
    await client.close()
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
    host.view.inputAvailability = .blocked
    host.view.dismissKeyboard()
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
    try host.key(123, characters: "\u{F702}", flags: .command)
    try host.key(124, characters: "\u{F703}", flags: .command)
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
    _ = terminal.write("\u{1b}[?1049h".utf8)
    host.view.display(terminal)
    try host.key(124, characters: "\u{F703}", flags: [.command, .shift])
    #expect(writes == ["\u{1b}[A", "\u{1b}OA", "\u{1}", "\u{5}", "\u{1b}[1;6C", "\u{14}", "\u{1b}[Z",
                       "\u{1b}OP", "\u{1b}[24;2~", "\u{1b}[2~", "\u{1b}[13;2u", "\u{1b}[13;2~",
                       "\u{1b}[200~one\rtwo\u{1b}[201~", "\u{1b}[1;2F"].map { Array($0.utf8) })
}

/// Only the Option keys the app makes Meta send Escape and the key, or a kitty report once the program asks for one.
/// Option on the other side, and on either while neither is Meta, goes to the text system to type.
@MainActor
@Test func appKitOptionIsMetaOnlyOnTheSidesTheAppChose() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    host.view.display(terminal)
    var writes = [String]()
    host.view.onInput = { writes.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)
    let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
    func optionB(_ flags: NSEvent.ModifierFlags) throws {
        try host.key(11, characters: "∫", ignoringModifiers: "b", flags: flags)
    }
    try optionB(left)
    host.view.optionAsMeta = .left
    try optionB(right)
    #expect(writes.allSatisfy { !$0.hasPrefix("\u{1b}") })
    writes = []
    try optionB(left)
    // A dead key on a Meta side is Meta, and Shift stays in the chord.
    try host.key(14, characters: "", ignoringModifiers: "e", flags: left)
    try host.key(11, characters: "ı", ignoringModifiers: "B", flags: left.union(.shift))
    host.view.optionAsMeta = .both
    try optionB(right)
    _ = terminal.write("\u{1b}[>1u".utf8)
    try optionB(left)
    #expect(writes == ["\u{1b}b", "\u{1b}e", "\u{1b}B", "\u{1b}b", "\u{1b}[98;3u"])
}

/// Dropped files type their paths as one paste, quoted only where a shell needs it, each followed by a space, and
/// dropped text pastes as it is.
@MainActor
@Test func appKitDropsPasteFilesQuotedPathsOrText() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    host.view.display(terminal)
    var writes = [String]()
    host.view.onInput = { writes.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }

    // A Finder reference to a file that's gone reads as a URL with no path.
    func gone() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString("file:///.file/id=1.99999999", forType: .fileURL)
        return item
    }
    board.writeObjects([gone()])
    #expect(!host.input.drop(from: board))

    board.clearContents()
    board.writeObjects(["/tmp/notes-2.txt", "/tmp/It's here", "/tmp/Café $HOME"].map { NSURL(fileURLWithPath: $0) } + [gone()])
    _ = terminal.write("\u{1b}[?2004h".utf8)
    #expect(host.input.drop(from: board))
    #expect(writes == ["\u{1b}[200~/tmp/notes-2.txt '/tmp/It'\\''s here' '/tmp/Café $HOME' \u{1b}[201~"])
    #expect(host.view.hasInputFocus)

    board.clearContents()
    board.setString("make\n", forType: .string)
    #expect(host.input.drop(from: board))
    #expect(writes.last == "\u{1b}[200~make\r\u{1b}[201~")

    host.view.inputAvailability = .blocked
    host.view.dismissKeyboard()
    #expect(!host.input.drop(from: board))
    #expect(writes.count == 2)
}

@MainActor
@Test func appKitSelectsWrappedWordsAndHandsReportedDragsToTheShell() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 8, rows: 4))
    _ = terminal.write("Read a wrapped word".utf8)
    host.view.display(terminal)
    try host.mouse(.leftMouseDown, row: 0, column: 7, clicks: 2)
    #expect(host.view.selectedText == "wrapped")
    // A drag runs between the edges nearest the pointer, and the middle of a cell is nearest the edge after it.
    try host.mouse(.leftMouseDown, row: 0, column: 4)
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

/// A click on the line typed at a prompt that marks its end walks the shell's cursor there, with arrows in the
/// program's cursor keys mode, and a drag across it selects instead.
@MainActor
@Test func appKitClickOnTheCommandLineWalksTheShellsCursor() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\u{1b}[?1h$ \u{1b}]133;B\u{7}echo hi".utf8)
    host.view.display(terminal)
    var sent = ""
    host.view.onInput = { sent += String(decoding: terminal.encode($0), as: UTF8.self) }
    try host.mouse(.leftMouseDown, row: 0, column: 3)
    try host.mouse(.leftMouseUp, row: 0, column: 3)
    #expect(sent == String(repeating: "\u{1b}OD", count: 6))

    sent = ""
    try host.mouse(.leftMouseDown, row: 0, column: 2)
    try host.mouse(.leftMouseDragged, row: 0, column: 5)
    try host.mouse(.leftMouseUp, row: 0, column: 5)
    #expect(sent.isEmpty && host.view.selectedText == "cho")
}

/// A click whose pointer wobbles within half a cell is still a click, so it reclaims a displaced terminal.
@MainActor
@Test func appKitClickThatWobblesReclaimsADisplacedTerminal() async throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("shared".utf8)
    host.view.display(terminal)
    var reclaimed = false
    host.view.inputAvailability = .displaced
    host.view.onReclaim = { reclaimed = true }
    try host.mouse(.leftMouseDown, row: 0, column: 2)
    try host.mouse(.leftMouseDragged, row: 0, column: 2)
    try host.mouse(.leftMouseUp, row: 0, column: 2)
    #expect(host.view.selectedText == nil)
    try await waitFor("the click reclaiming the terminal") { reclaimed }
}

/// A drag held above the rows scrolls history at each refresh, selecting the lines that move under the pointer, until
/// the oldest line shows.
@MainActor
@Test func appKitDragHeldAboveTheRowsScrollsHistoryAndSelectsIt() async throws {
    _ = NSApplication.shared
    let window = UncoveredWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 180), styleMask: .borderless,
                                 backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = TerminalMetalView(frame: window.contentLayoutRect)
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    fit(view, rows: 4)
    let input = try #require(view.subviews.compactMap { $0 as? MacTerminalInput }.first)
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: input.convert(point, to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: input.mouseDown(with: event)
        case .leftMouseDragged: input.mouseDragged(with: event)
        default: input.mouseUp(with: event)
        }
    }
    let cell = view.cellRect(.init(row: view.viewport.top + 2, column: 1))
    try mouse(.leftMouseDown, at: CGPoint(x: cell.midX, y: cell.midY))
    try mouse(.leftMouseDragged, at: CGPoint(x: cell.minX, y: -cell.height))
    try await waitFor("history scrolling to its oldest line under the held drag") { view.viewport.position == 0 }
    try mouse(.leftMouseUp, at: CGPoint(x: cell.minX, y: -cell.height))
    #expect(view.selectedText?.hasPrefix("ine 1\nLine 2\n") == true)
    #expect(view.selectedText?.hasSuffix("\nLine 38\nLi") == true)
}

@MainActor
@Test func appKitShiftPageAndLatestMoveTheReadingLine() throws {
    let host = try MacInputFixture()
    fit(host.view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...10).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    try host.key(116, characters: "\u{F72C}", flags: .shift)
    #expect(host.view.viewport.shown.first?.text == "Line 4")
    let latest = try #require(host.input.subviews.compactMap { $0 as? MacLatestControl }.first)
    latest.performClick(nil)
    waitUntil { !host.view.viewport.isScrolling }
    #expect(host.view.viewport.isAtLatest && latest.isHidden)
    #expect(host.view.viewport.shown.first?.text == "Line 7")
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

/// A new terminal adds its history scroll view only when a scroll of history needs it, so no tab's frame lays one out.
/// Before then a full-screen program still hears the wheel and the mouse, and VoiceOver reads the screen.
@MainActor
@Test func appKitNewTerminalScrollsReportsAndSpeaksBeforeItsHistoryScrollView() throws {
    let host = try MacInputFixture()
    func history() -> NSScrollView? { host.input.subviews.compactMap { $0 as? NSScrollView }.first }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\u{1b}[?1049hEditing".utf8)
    host.view.display(terminal)
    var sent: [String] = []
    host.view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                     wheel1: 1, wheel2: 0, wheel3: 0))
    host.input.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    host.view.display(terminal)
    try host.mouse(.leftMouseDown, row: 1, column: 2)
    try host.mouse(.leftMouseUp, row: 1, column: 2)
    #expect(sent == ["\u{1b}[A", "\u{1b}[<0;3;2M", "\u{1b}[<0;3;2m"])
    #expect(host.input.accessibilityRole() == .textArea)
    #expect((host.input.accessibilityValue() as? String)?.hasPrefix("Editing") == true)
    #expect(history() == nil)

    _ = terminal.write("\u{1b}[?1000l\u{1b}[?1049l".utf8)
    host.view.display(terminal)
    host.input.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    #expect(history() != nil && sent.count == 3)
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
    #expect(host.view.viewport.engagedLink?.pressed == true)
    try host.mouse(.leftMouseUp, row: 0, column: 5, flags: .command)
    #expect(opened == [try #require(URL(string: "https://example.com/docs"))])
    #expect(writes.isEmpty)
}

/// Over a view an app floats above the terminal, the pointer is that view's, the arrow for a plain one, rather than
/// the terminal's I-beam, link or tooltip showing through. Back on the terminal, its own cursor returns.
@MainActor
@Test func appKitPointerOverAViewOnTopIsThatViewsOwn() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\u{1b}]8;;https://example.com/docs\u{1b}\\the docs\u{1b}]8;;\u{1b}\\".utf8)
    host.view.display(terminal)
    let docs = host.view.cellRect(.init(row: 0, column: 4)).union(host.view.cellRect(.init(row: 0, column: 7)))
    host.view.addSubview(NSView(frame: host.input.convert(docs, to: host.view)))
    func cursor(at column: Int, flags: NSEvent.ModifierFlags = []) throws -> NSCursor {
        try host.mouse(.mouseMoved, row: 0, column: column, flags: flags)
        return NSCursor.current
    }
    func tip(_ column: Int) -> String {
        let cell = host.view.cellRect(.init(row: 0, column: column))
        return host.input.view(host.input, stringForToolTip: 0, point: CGPoint(x: cell.midX, y: cell.midY), userData: nil)
    }

    #expect(try cursor(at: 1) === NSCursor.iBeam)
    #expect(try cursor(at: 6) === NSCursor.arrow)
    #expect(try cursor(at: 1, flags: .command) === NSCursor.pointingHand)
    #expect(try cursor(at: 6, flags: .command) === NSCursor.arrow)
    #expect(host.view.viewport.engagedLink == nil)
    #expect(!tip(1).isEmpty && tip(6).isEmpty)
    _ = terminal.write("\u{1b}]22;col-resize\u{1b}\\".utf8)
    host.view.display(terminal)
    let resize = try cursor(at: 1)
    #expect(resize !== NSCursor.iBeam && resize !== NSCursor.arrow)
    #expect(try cursor(at: 6) === NSCursor.arrow)
}

/// The app's own items follow a separator below Select All, asked for each time the menu opens, and VoiceOver offers
/// them as custom actions.
@MainActor
@Test func appKitMenuEndsWithTheAppsOwnItems() throws {
    let host = try MacInputFixture()
    host.view.display(Terminal(size: .init(columns: 20, rows: 4)))
    var opens = 0
    host.view.menuItems = {
        opens += 1
        return [NSMenuItem(title: "Split Right", action: nil, keyEquivalent: ""),
                NSMenuItem(title: opens == 1 ? "Maximize Split" : "Restore Split", action: nil, keyEquivalent: "")]
    }
    func menu() throws -> NSMenu {
        let cell = host.view.cellRect(.init(row: 0, column: 2))
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown,
                                                   location: host.input.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil),
                                                   modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return try #require(host.input.menu(for: event))
    }
    #expect(try menu().items.map(\.title) == ["Copy", "Paste", "Select All", "", "Split Right", "Maximize Split"])
    #expect(try menu().items.last?.title == "Restore Split")
    // VoiceOver offers the same items as custom actions, and only those that act.
    var split = 0
    let action = NSMenuItem(title: "Split Right", action: #selector(Counter.count), keyEquivalent: "")
    let counter = Counter { split += 1 }
    action.target = counter
    host.view.menuItems = { [action, NSMenuItem(title: "Restore Split", action: nil, keyEquivalent: "")] }
    let actions = try #require(host.input.accessibilityCustomActions())
    #expect(actions.map(\.name) == ["Split Right"])
    #expect(actions[0].handler?() == true && split == 1)
}

/// A menu item's target that counts its presses.
private final class Counter: NSObject {
    let press: () -> Void
    init(_ press: @escaping () -> Void) { self.press = press }
    @objc func count() { press() }
}

/// A link's menu and tooltip name where it goes, and a file link only copies its path.
@MainActor
@Test func appKitLinksExplainThemselvesInMenusAndTooltips() throws {
    let host = try MacInputFixture()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("see \u{1b}]8;;https://example.com/docs\u{1b}\\the docs\u{1b}]8;;\u{1b}\\".utf8)
    _ = terminal.write(" or \u{1b}]8;;file://devbox/tmp/a%20b\u{1b}\\a b\u{1b}]8;;\u{1b}\\".utf8)
    host.view.display(terminal)
    var opened: [URL] = []
    host.view.openURL = { opened.append($0) }
    func point(_ column: Int) -> CGPoint {
        let cell = host.view.cellRect(.init(row: 0, column: column))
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
}

/// ⌘F opens find with the field holding the keyboard, typing finds the newest match, Return goes up to the next,
/// and Esc ends find with the match selected and the keyboard back in the terminal.
@MainActor
@Test func appKitFindGoesUpThroughHistoryAndEndsOnTheMatch() throws {
    let host = try MacInputFixture()
    host.input.findPasteboard = NSPasteboard.withUniqueName()
    fit(host.view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...10).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    host.view.display(terminal)
    // The bar is built the first time find shows it.
    #expect(!host.input.subviews.contains { $0 is MacFindBar })

    try host.key(3, characters: "f", flags: .command)
    let bar = try #require(host.input.subviews.compactMap { $0 as? MacFindBar }.first)
    let editor = try #require(host.window.firstResponder as? NSTextView)
    #expect(!bar.isHidden && bar.field.currentEditor() === editor)
    // The bar floats in the top trailing corner, clear of the scroller, and moves nothing until the person types.
    #expect(bar.frame.minY == 8 && host.input.bounds.maxX - bar.frame.maxX == 16)
    #expect(host.view.viewport.matches.isEmpty && bar.status.isEmpty)

    editor.insertText("line", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(bar.status == "1 of 10")
    editor.insertText(" 1", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(bar.status == "1 of 2" && host.view.viewport.isAtLatest)
    // The count's frame follows its text before the window next draws, so the field never clips it.
    #expect(bar.field.count.frame.width > bar.field.count.intrinsicContentSize.width)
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
    try host.mouse(.leftMouseDown, row: 1, column: 1, clicks: 2)
    try host.mouse(.leftMouseUp, row: 1, column: 1, clicks: 2)
    try host.key(14, characters: "e", flags: .command)
    #expect(host.input.findPasteboard.string(forType: .string) == "error")
    #expect(!host.input.subviews.contains { $0 is MacFindBar })
    try host.key(5, characters: "g", flags: .command)
    let bar = try #require(host.input.subviews.compactMap { $0 as? MacFindBar }.first)
    #expect(!bar.isHidden && host.view.hasInputFocus && bar.status == "1 of 3")

    func menu(_ action: NSTextFinder.Action) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
        item.tag = action.rawValue
        return item
    }
    try host.key(3, characters: "f", flags: .command)
    let editor = try #require(host.window.firstResponder as? NSTextView)
    #expect(host.input.validateMenuItem(menu(.previousMatch)) && !host.input.validateMenuItem(menu(.replace)))
    #expect(editor.tryToPerform(#selector(NSResponder.performTextFinderAction(_:)), with: menu(.previousMatch)))
    #expect(bar.status == "3 of 3" && host.window.firstResponder === editor)

    let matchCase = try #require(bar.field.searchMenuTemplate?.items.first)
    #expect(NSApp.sendAction(try #require(matchCase.action), to: matchCase.target, from: matchCase))
    #expect(bar.matchCase && bar.status == "1 of 1")
}
#endif
