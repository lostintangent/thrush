import Testing
import ThrushCore
@testable import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
@Test func heldInputKeepsTheConfirmedCursorAndSuspendsMouseReporting() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var shell = Terminal(size: .init(columns: 28, rows: 4))
    _ = shell.write("\u{1b}[?1000h% git".utf8)
    view.display(shell)
    #expect(view.viewport.reportsPointer)
    let cursor = view.cursorRect
    var writes: [[UInt8]] = []
    view.onInput = { writes.append(shell.encode($0)) }

    view.setInputAvailability(.holdingKeys, dismissKeyboard: false)
    view.sendInput(.text(" status"))
    #expect(writes == [Array(" status".utf8)])
    #expect(view.cursorRect == cursor)
    #expect(view.snapshot?.cursorVisible == true)
    #expect(!view.viewport.reportsPointer)

    _ = shell.write("\u{1b}[?25l".utf8)
    view.replaceDisplayedSnapshot(shell.snapshot(), receivedAt: nil)
    view.setInputAvailability(.live, dismissKeyboard: false)
    #expect(view.snapshot?.cursorVisible == false)
    #expect(view.viewport.reportsPointer)
}

@MainActor
@Test func replacingDisplayedReplayPreservesCompositionFocusAndSingleCommit() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let grid = Terminal.Size(columns: 28, rows: 4)
    var before = Terminal(size: grid)
    _ = before.write("old prompt$ ".utf8)
    var restored = Terminal(size: grid)
    _ = restored.write("replayed line\r\nnew$ ".utf8)
    view.display(before)
    var writes: [[UInt8]] = []
    view.onInput = { writes.append(restored.encode($0)) }

    #if os(macOS)
    let input = try #require(view.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let nativeWindow = try #require(window as? NSWindow)
    view.layoutSubtreeIfNeeded()
    try #require(view.focusInput())
    let marked = NSRange(location: 1, length: 1)
    let unspecified = NSRange(location: NSNotFound, length: 0)
    input.setMarkedText("つば", selectedRange: marked, replacementRange: unspecified)
    #expect(nativeWindow.firstResponder === input)
    view.replaceDisplayedSnapshot(restored.snapshot(), receivedAt: nil)
    #expect(nativeWindow.firstResponder === input)
    #expect(input.markedRange() == NSRange(location: 0, length: 2))
    #expect(input.selectedRange() == marked)
    #expect(input.attributedSubstring(forProposedRange: input.markedRange(), actualRange: nil)?.string == "つば")
    #expect(writes.isEmpty)
    input.insertText("翼", replacementRange: unspecified)
    input.unmarkText()
    #else
    let nativeWindow = try #require(window as? UIWindow)
    nativeWindow.makeKeyAndVisible()
    view.layoutIfNeeded()
    try #require(view.focusInput())
    let input = view.phoneInput
    let marked = NSRange(location: 1, length: 1)
    input.setMarkedText("つば", selectedRange: marked)
    #expect(input.isFirstResponder)
    view.replaceDisplayedSnapshot(restored.snapshot(), receivedAt: nil)
    #expect(input.isFirstResponder)
    let markedRange = try #require(input.markedTextRange)
    #expect(input.text(in: markedRange) == "つば")
    #expect(input.selectedRange == marked)
    #expect(writes.isEmpty)
    input.insertText("翼")
    input.unmarkText()
    #endif
    #expect(writes == [Array("翼".utf8)])
}
