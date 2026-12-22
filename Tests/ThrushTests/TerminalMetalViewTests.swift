import Foundation
import Testing
import ThrushCore
@testable import Thrush
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor @Test func hitTestingFollowsTheDrawnOffset() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 720, height: 454))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    #if os(macOS)
    view.layout()
    #else
    view.layoutSubviews()
    #endif
    let grid = try #require(view.gridSize)
    let scale = try #require(view.metrics?.scale)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 2 { _ = terminal.write("row \(i)\r\n".utf8) }
    view.display(terminal)
    let rest = view.cellRect(.init(row: view.viewport.top + 2, column: 3))
    view.updateViewport { _ = $0.scroll(by: 7 - $0.rowHeight) }
    #expect(view.viewport.part == 7)
    let row = view.viewport.top + 2, moved = view.cellRect(.init(row: row, column: 3))
    #expect(moved == rest.offsetBy(dx: 0, dy: -7 / scale))
    #expect(view.cell(at: .init(x: moved.midX, y: moved.minY + 0.01))?.row == row)
}

@MainActor @Test func eachGridSizeIsReportedOnce() {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 720, height: 454))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var sizes: [Terminal.Size] = []
    view.onGridSizeChange = { sizes.append($0) }
    #if os(macOS)
    view.layout()
    view.layout()
    #else
    view.layoutSubviews()
    view.layoutSubviews()
    #endif
    view.frame.size.width -= 32
    #if os(macOS)
    view.layout()
    view.layout()
    #else
    view.layoutSubviews()
    view.layoutSubviews()
    #endif
    #expect(sizes.count >= 1)
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 != $1 })
}

@MainActor @Test func aLinkIsHitInPointsAndItsMenuClearsEveryRowItWraps() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 360, height: 200))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    func open(_ uri: String, id: String = "") -> String { "\u{1b}]8;\(id.isEmpty ? "" : "id=\(id)");\(uri)\u{1b}\\" }
    let close = "\u{1b}]8;;\u{1b}\\"
    var terminal = Terminal(size: .init(columns: 10, rows: 4))
    _ = terminal.write("go \(open("https://example.com/docs", id: "docs"))Security guide\(close).\r\n".utf8)
    _ = terminal.write("\(open("https://a.example"))one\(close) \(open("https://a.example"))two\(close)\r\n".utf8)
    _ = terminal.write("\(open("https://example.com/docs", id: "docs"))more\(close)".utf8)
    view.display(terminal)

    let docs = try #require(view.visibleLinks().first?.number), runs = view.linkRuns(of: docs)
    #expect(view.rect(of: runs[0]) == view.cellRect(.init(row: 0, column: 3)).union(view.cellRect(.init(row: 0, column: 9))))

    func center(_ row: Int, _ column: Int) -> CGPoint {
        let cell = view.cellRect(.init(row: row, column: column))
        return CGPoint(x: cell.midX, y: cell.midY)
    }
    #expect(view.link(at: center(0, 3))?.number == docs)
    let edge = view.cellRect(.init(row: 0, column: 9))
    #expect(view.link(at: CGPoint(x: edge.maxX + 2, y: edge.midY)) == nil)

    // A menu beside the link clears both rows it wraps across, but not the repeat two rows down.
    let wrapped = view.rect(of: runs[0]).union(view.rect(of: runs[1]))
    #expect(view.linkRect(at: center(0, 9)) == wrapped && view.linkRect(at: center(1, 0)) == wrapped)
    #expect(view.linkRect(at: center(3, 0)) == view.rect(of: runs[2]))
    #expect(view.linkRect(at: center(0, 2)) == nil)
}

#if os(macOS)
/// SwiftUI reopens a `Window` scene in the same window it closed, with the view still in it. A scroll and a blink
/// each draw there as they did before the window closed.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aReopenedWindowDrawsScrollsAndBlinks() async throws {
    let (view, window) = try frontTestView()
    defer { window.close() }
    let grid = try #require(view.gridSize)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 3 { _ = terminal.write("row \(i)\r\n".utf8) }
    view.display(terminal)
    view.cursorBlinks = true
    try await waitForFrame(of: view, "The first output")

    window.close()
    window.orderFront(nil)
    try await waitForFrame(of: view, "The blink")
    view.updateViewport { _ = $0.scroll(by: -3 * $0.rowHeight) }
    try await waitForFrame(of: view, "The scroll")
}

/// A frame the program's answer misses draws the terminal resized to the canvas's grid, and the answer replaces it,
/// though a resize from the same lines numbers it the same.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aFrameTheAnswerMissesDrawsTheTerminalResizedAhead() async throws {
    let (view, window) = try frontTestView()
    defer { window.close() }
    view.onGridSizeChange = { _ in }
    let grid = try #require(view.gridSize)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 3 { _ = terminal.write("row \(i) of what the program wrote\r\n".utf8) }
    view.display(terminal)
    try await waitForFrame(of: view, "The first output")

    window.setContentSize(.init(width: 300, height: 300))
    view.layoutSubtreeIfNeeded()
    let next = try #require(view.gridSize)
    #expect(next.columns < grid.columns)
    try await waitForFrame(of: view, "The frame the answer missed")
    #expect(view.viewport.isResizedAhead && view.viewport.source?.size == next)

    terminal.resize(to: next)
    #expect(view.viewport.source?.generation == terminal.generation)
    view.display(terminal)
    #expect(!view.viewport.isResizedAhead)
}

/// A window's live resize grows each terminal's drawable a step at a time rather than at every new size, so most of its
/// frames reuse the layer's surfaces. As the resize ends, the drawable takes the view's size again.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aLiveResizeGrowsTheDrawableInStepsAndEndsAtTheViewsSize() async throws {
    _ = NSApplication.shared
    /// A window a test resizes as a person dragging its edge would.
    final class LiveResizingWindow: NSWindow {
        var resizing = false
        override var inLiveResize: Bool { resizing }
    }
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 480, height: 240))
    let window = LiveResizingWindow(contentRect: view.frame, styleMask: [.titled, .resizable], backing: .buffered,
                                    defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    view.layoutSubtreeIfNeeded()
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("Resized\r\n".utf8)
    view.display(terminal)
    try await waitForFrame(of: view, "The first output")
    let scale = window.backingScaleFactor
    func pixels(_ size: CGSize) -> CGSize { CGSize(width: size.width * scale, height: size.height * scale) }
    let start = pixels(view.bounds.size)
    var targets: [CGSize] = []
    view.onFrameSubmitted = { [unowned view] _, _, _ in
        let texture = view.currentDrawable?.texture
        targets.append(CGSize(width: texture?.width ?? 0, height: texture?.height ?? 0))
    }

    window.resizing = true
    for step in 1...12 {
        window.setContentSize(.init(width: 480 + 25 * step, height: 240))
        view.layoutSubtreeIfNeeded()
        try await waitForFrame(of: view, "step \(step)")
        let target = try #require(targets.last), shown = pixels(view.bounds.size)
        #expect(target.width >= shown.width && target.width.truncatingRemainder(dividingBy: 128) == 0)
        #expect(target.height == start.height)
    }
    #expect(Set(targets.map(\.width)).count <= Int((300 * scale / 128).rounded(.up)) + 1)

    window.resizing = false
    view.viewDidEndLiveResize()
    try await waitForFrame(of: view, "the resize's end")
    #expect(targets.last == pixels(view.bounds.size))
}

@MainActor private func frontTestView() throws -> (TerminalMetalView, NSWindow) {
    _ = NSApplication.shared
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 480, height: 240))
    let window = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    view.layoutSubtreeIfNeeded()
    return (view, window)
}

#endif

#if os(iOS)
/// A change that isn't output, such as a selection, draws in Core Animation's next display pass, with nothing else
/// asking the view to draw.
@MainActor @Test func aSelectionDrawsInTheNextDisplayPass() async throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 370))
    let window = testWindow(view.frame)
    window.addSubview(view)
    window.isHidden = false
    defer { window.isHidden = true }
    view.layoutSubviews()
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("~/thrush % ls".utf8)
    view.display(terminal)
    try await waitForFrame(of: view, "the first output")
    try await waitFor("the first frame to finish") { view.inFlight == 0 }
    view.selection = Selection(anchor: .init(row: 0, column: 2), head: .init(row: 0, column: 7))
    try await waitForFrame(of: view, "the selection")
}
#endif

/// A new view draws no frame until its client hands it a screen, since its layer shows the cleared frame's background
/// without one, a theme's that changes meanwhile included. The spinner shows over the cursor's cell meanwhile.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aViewWithNoScreenDrawsNoFrameUntilItsFirstScreen() async throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 480, height: 240))
    // Its renderer is ready as it lays out, as every view's after the first is.
    _ = try await ShaderPipelines.shared.pipeline(for: try #require(view.device))
    #if os(macOS)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.orderFront(nil)
    defer { window.close() }
    view.layoutSubtreeIfNeeded()
    #else
    let window = testWindow(view.frame)
    window.addSubview(view)
    window.isHidden = false
    defer { window.isHidden = true }
    view.layoutSubviews()
    #endif
    view.setWaiting("Connecting")
    view.theme = .light
    try await Task.sleep(for: .milliseconds(200))
    #expect(view.submissionCount == 0)
    #expect(view.metalLayer.backgroundColor == TerminalTheme.light.palette.background.cgColor)
    #expect(view.cursorSpinnerFrameInWindow != nil)

    view.setWaiting(nil)
    view.display(Terminal(size: try #require(view.gridSize)))
    try await waitForFrame(of: view, "the first screen")
}

@MainActor private func waitForFrame(of view: TerminalMetalView, _ change: String) async throws {
    let drawn = view.submissionCount
    try await waitFor("a frame of \(change)") { view.submissionCount > drawn }
}
