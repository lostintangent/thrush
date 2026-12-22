import Testing
import ThrushCore
import ThrushFixtures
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
    // A hosted Mac can run with Reduce Motion on, which holds the spinner still.
    view.reducesMotion = false
    view.setWaiting("Connecting")
    let spinner = try #require(view.subviews.compactMap { $0 as? CursorSpinner }.first)
    let opening = try #require(view.cursorSpinnerFrameInWindow)
    #expect(first.width < 20 && covers(first, opening))
    #if os(macOS)
    #expect(spinner.animates)
    #else
    #expect(spinner.isAnimating)
    #endif
    view.setWaiting("Reconnecting")
    view.setWaiting("Reconnecting")
    #expect(view.subviews.compactMap { $0 as? CursorSpinner }.first === spinner)
    var terminal = Terminal(size: size)
    terminal.write("keep this selection\(esc)[\(size.rows);\(size.columns)H")
    view.display(terminal)
    view.selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 3))
    let last = try #require(view.cellFrameInWindow(row: size.rows - 1, column: size.columns - 1))
    let moved = try #require(view.cursorSpinnerFrameInWindow)
    #expect(covers(last, moved) && moved != opening)
    #expect(view.cursorCellFrameInWindow == last)
    terminal.write("\(esc)[?25l")
    view.display(terminal)
    #expect(view.cursorSpinnerFrameInWindow == opening)
    view.setWaiting(nil)
    #expect(view.cursorSpinnerFrameInWindow == nil && spinner.superview == nil)
    #expect(view.gridSize == size && view.bounds == originalBounds)
    #expect(view.selectedText == "keep")
}
