import Testing
import ThrushCore
@testable import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor @Test func cursorSpinnerFollowsTheGridWithoutMovingText() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    view.fontSize = 20
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let size = try #require(view.gridSize)
    let first = try #require(view.cellFrameInWindow(row: 0, column: 0))
    // The spinner is the font's size, centered on its cell, though the cell is narrower.
    func covers(_ cell: CGRect, _ spinner: CGRect) -> Bool {
        abs(spinner.width - 20) < 0.01 && abs(spinner.height - 20) < 0.01
            && abs(cell.midX - spinner.midX) < 0.01 && abs(cell.midY - spinner.midY) < 0.01
    }
    let originalBounds = view.bounds
    view.reducesMotion = true
    view.setWaiting("Connecting")
    let spinner = try #require(view.subviews.compactMap { $0 as? CursorSpinner }.first)
    let opening = try #require(view.cursorSpinnerFrameInWindow)
    #expect(first.width < 20 && covers(first, opening))
    #if os(macOS)
    #expect(spinner.accessibilityRole() == .busyIndicator)
    #expect(spinner.accessibilityLabel() == "Connecting")
    #expect(!spinner.animates)
    #else
    #expect(spinner.isAccessibilityElement && spinner.accessibilityLabel == "Connecting")
    #expect(!spinner.isAnimating)
    #endif
    view.setWaiting("Reconnecting")
    view.setWaiting("Reconnecting")
    #expect(view.subviews.compactMap { $0 as? CursorSpinner }.first === spinner)
    #if os(macOS)
    #expect(spinner.accessibilityLabel() == "Reconnecting")
    #else
    #expect(spinner.accessibilityLabel == "Reconnecting")
    #endif
    var terminal = Terminal(size: size)
    _ = terminal.write("keep this selection\u{1b}[\(size.rows);\(size.columns)H".utf8)
    view.display(terminal)
    view.selectWord(row: 0, column: 0)
    let last = try #require(view.cellFrameInWindow(row: size.rows - 1, column: size.columns - 1))
    let moved = try #require(view.cursorSpinnerFrameInWindow)
    #expect(covers(last, moved) && moved != opening)
    #expect(view.cursorCellFrameInWindow == last)
    view.reducesMotion = false
    #if os(macOS)
    #expect(spinner.animates)
    #else
    #expect(spinner.isAnimating)
    #endif
    _ = terminal.write("\u{1b}[?25l".utf8)
    view.display(terminal)
    #expect(view.cursorSpinnerFrameInWindow == opening)
    view.setWaiting(nil)
    #expect(view.cursorSpinnerFrameInWindow == nil && spinner.superview == nil)
    #expect(view.gridSize == size && view.bounds == originalBounds)
    #expect(view.selectedText == "keep")
}

// The core's test of the spinner covers its color on the selection and on painted cells.
@MainActor @Test func cursorSpinnerUsesTheProgramsCursorColor() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.theme = .dark
    view.setWaiting("Reconnecting")
    let spinner = try #require(view.subviews.compactMap { $0 as? CursorSpinner }.first)
    func expectInk(_ r: UInt8, _ g: UInt8, _ b: UInt8) throws {
        #if os(macOS)
        let color = try #require(spinner.ink)
        #else
        let color = try #require(spinner.color?.cgColor)
        #endif
        let components = try #require(color.components)
        #expect(components.map { UInt8(($0 * 255).rounded()) } == [r, g, b, 255])
    }
    try expectInk(0xfd, 0x9a, 0x01)
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("\u{1b}]12;#93cba2\u{7}".utf8)
    view.display(terminal)
    try expectInk(0x93, 0xcb, 0xa2)
}

#if os(macOS)
@MainActor @Test func onlyAnUnmodifiedSingleGridClickReclaimsTheShell() async throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    let window = try #require(mountTestView(view) as? NSWindow)
    defer { withExtendedLifetime(window) {} }
    let input = try #require(view.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let size = try #require(view.gridSize)
    var terminal = Terminal(size: size)
    _ = terminal.write("one two\u{1b}[?1000h\u{1b}[?1006h".utf8)
    view.display(terminal)
    view.setInputAvailability(.holdingKeys, dismissKeyboard: false)
    var reclaims = 0
    var writes = 0
    view.onDisplacedTap = { reclaims += 1 }
    view.onInput = { _ in writes += 1 }

    func mouse(_ type: NSEvent.EventType, _ column: Int, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let cell = view.cellRect(row: 0, column: column)
        let point = input.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil)
        return try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: clicks, pressure: 1))
    }
    input.mouseDown(with: try mouse(.leftMouseDown, 0))
    input.mouseDragged(with: try mouse(.leftMouseDragged, 2))
    input.mouseUp(with: try mouse(.leftMouseUp, 2))
    #expect(view.selectedText == "one")

    input.mouseDown(with: try mouse(.leftMouseDown, 6, flags: .shift))
    input.mouseUp(with: try mouse(.leftMouseUp, 6, flags: .shift))
    #expect(view.selectedText == "one two")

    input.mouseDown(with: try mouse(.leftMouseDown, 1))
    input.mouseUp(with: try mouse(.leftMouseUp, 1))
    input.mouseDown(with: try mouse(.leftMouseDown, 1, clicks: 2))
    input.mouseUp(with: try mouse(.leftMouseUp, 1, clicks: 2))
    try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval + 0.05))
    #expect(view.selectedText == "one" && reclaims == 0)
    #expect(input.accessibilityCustomActions()?.map(\.name).contains("Reconnect") == true)

    input.mouseDown(with: try mouse(.leftMouseDown, 5))
    #expect(reclaims == 0)
    input.mouseUp(with: try mouse(.leftMouseUp, 5))
    let deadline = ContinuousClock.now + .seconds(3)
    while reclaims == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(reclaims == 1 && writes == 0)
    #expect(!view.tapDisplacedGrid())
}
#endif
#if os(iOS)
@MainActor @Test func accessibilityCanReclaimFromTheSameHistoryLineWithoutFocusingTheKeyboard() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("still here".utf8)
    view.display(terminal)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    func line() -> UIAccessibilityElement? {
        history.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
            .first { $0.accessibilityLabel == "still here" }
    }
    let original = try #require(line())
    view.setInputAvailability(.holdingKeys, dismissKeyboard: false)
    var reclaims = 0
    var writes = 0
    view.onDisplacedTap = { reclaims += 1 }
    view.onInput = { _ in writes += 1 }
    #expect(line() === original)
    let action = try #require(original.accessibilityCustomActions?.first { $0.name == "Reconnect" })
    #expect(action.actionHandler?(action) == true)
    #expect(reclaims == 1 && writes == 0 && !view.phoneInput.isFirstResponder)
    #expect(line() === original && original.accessibilityCustomActions?.contains { $0.name == "Reconnect" } == false)
}

@MainActor @Test func voiceOverKeepsItsLineWhileReconnecting() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("Test run passed.".utf8)
    view.display(terminal)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    func line() -> UIAccessibilityElement? {
        history.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
            .first { $0.accessibilityLabel == "Test run passed." }
    }
    let original = try #require(line())
    view.setInputAvailability(.holdingKeys, dismissKeyboard: false)
    view.setWaiting("Reconnecting")
    #expect(line() === original)
}
#endif

#if os(macOS)
// A window that closes hides its spinner, even when the app keeps the window to show again.
@MainActor @Test func cursorSpinnerHidesWhileItsWindowIsClosed() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 400))
    let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    view.setWaiting("Reconnecting")
    #expect(view.cursorSpinnerFrameInWindow != nil)
    window.close()
    #expect(view.cursorSpinnerFrameInWindow == nil)
    window.orderFront(nil)
    #expect(view.cursorSpinnerFrameInWindow != nil)
}
#endif
