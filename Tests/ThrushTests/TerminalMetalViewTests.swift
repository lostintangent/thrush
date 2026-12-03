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
    let rest = view.cellRect(row: 2, column: 3)
    view.updateViewport { _ = $0.scroll(by: 7 - $0.rowHeight) }
    #expect(view.viewport.part == 7)
    let moved = view.cellRect(row: 2, column: 3)
    #expect(moved == rest.offsetBy(dx: 0, dy: -7 / scale))
    #expect(view.cell(at: .init(x: moved.midX, y: moved.minY + 0.01))?.row == 2)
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

/// ThrushCore decides where a link goes, and a web or app link opens the URL its URI writes.
@Test func aLinkOpensTheURLItsURIWrites() {
    func url(_ uri: String) -> URL? { Terminal.Link(id: nil, uri: uri).openableURL }
    // Foundation reads the host a web link writes, so it opens where the menu and the tooltip say.
    for (uri, host) in [("https://Example.COM:8080/a?b#c", "Example.COM"), ("https://ex_ample.com./", "ex_ample.com."),
                        ("https://127.0.0.1/", "127.0.0.1"), ("http://[2001:0db8::1]:3000/", "2001:0db8::1")] {
        #expect(url(uri)?.host(percentEncoded: false) == host, "\(uri)")
    }
    #expect(url("ssh://devbox") == URL(string: "ssh://devbox"))
    #expect(url("mailto:bird@example.com") == URL(string: "mailto:bird@example.com"))
    let file = Terminal.Link(id: nil, uri: "file://devbox/tmp/a%20b")
    #expect(file.openableURL == nil && file.copyTitle == "Copy Path")
    for uri in ["https://münchen.de/x", "https://user@example.com", "javascript:alert(1)"] {
        #expect(url(uri) == nil, "\(uri)")
    }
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

    let runs = view.linkRuns()
    let docs = try #require(runs.first?.number)
    #expect(view.rect(of: runs[0]) == view.cellRect(row: 0, column: 3).union(view.cellRect(row: 0, column: 9)))

    func center(_ row: Int, _ column: Int) -> CGPoint {
        let cell = view.cellRect(row: row, column: column)
        return CGPoint(x: cell.midX, y: cell.midY)
    }
    #expect(view.link(at: center(0, 3))?.number == docs)
    let edge = view.cellRect(row: 0, column: 9)
    #expect(view.link(at: CGPoint(x: edge.maxX + 2, y: edge.midY)) == nil)

    // A menu beside the link clears both rows it wraps across, but not the repeat two rows down.
    let wrapped = view.rect(of: runs[0]).union(view.rect(of: runs[1]))
    #expect(view.linkRect(at: center(0, 9)) == wrapped && view.linkRect(at: center(1, 0)) == wrapped)
    #expect(view.linkRect(at: center(3, 0)) == view.rect(of: runs[4]))
    #expect(view.linkRect(at: center(0, 2)) == nil)
}

/// The view holds blinking text steady while the system reduces motion. It reads the setting as it starts and again
/// each time the system says it changed, and the core draws from that answer.
@Test func reduceMotionFollowsTheSystemsSetting() async {
    #if os(macOS)
    // The notification reaches every view in the process and resets any that another test holds in motion, so on the
    // Mac, which can run an exit test, it's posted in a process of its own.
    await #expect(processExitsWith: .success) { await viewFollowsTheSystemsReduceMotion() }
    #else
    await viewFollowsTheSystemsReduceMotion()
    #endif
}

@MainActor private func viewFollowsTheSystemsReduceMotion() {
    #if os(macOS)
    let system = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let changed = (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
    #else
    let system = UIAccessibility.isReduceMotionEnabled
    let changed = (NotificationCenter.default, UIAccessibility.reduceMotionStatusDidChangeNotification)
    #endif
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 720, height: 454))
    #expect(view.reducesMotion == system)
    view.reducesMotion = !system
    changed.0.post(name: changed.1, object: nil)
    #expect(view.reducesMotion == system)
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
    view.blinksCursor = true
    try await waitForFrame(of: view, "The first output")

    window.close()
    window.orderFront(nil)
    try await waitForFrame(of: view, "The blink")
    view.updateViewport { _ = $0.scroll(by: -3 * $0.rowHeight) }
    try await waitForFrame(of: view, "The scroll")
}

/// Each step of a fade draws in its tick, so the link keeps the fade's rate rather than output's.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aFadeKeepsItsRate() async throws {
    let (view, window) = try frontTestView()
    defer { window.close() }
    view.reducesMotion = false
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write("\u{1B}[5mfading\u{1B}[0m".utf8)
    view.display(terminal)
    let deadline = ContinuousClock.now + .seconds(5)
    while !view.framePacer.changing {
        try #require(ContinuousClock.now < deadline, "No fade began")
        try await Task.sleep(for: .milliseconds(5))
    }
    // Samples the link through the fade. A busy main thread can hold a frame back, and the frame it retries takes
    // a tick at output's rate, but the fade's own steps don't.
    let drawn = view.submissionCount
    var atOutputRate = 0
    for _ in 0..<40 {
        if view.framePacer.linkFollowsOutput == true { atOutputRate += 1 }
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(view.submissionCount > drawn)
    #expect(atOutputRate < 20)
}

/// A frame that finds no drawable draws once one is free, though nothing else asks for it.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aFrameWithoutADrawableDrawsLater() async throws {
    let (view, window) = try frontTestView()
    defer { window.close() }
    let grid = try #require(view.gridSize)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 2 { _ = terminal.write("row \(i)\r\n".utf8) }
    view.display(terminal)
    try await waitForFrame(of: view, "The first output")

    // A layer without a device has no drawable to give, as when Core Animation has none free.
    let layer = try #require(view.layer as? CAMetalLayer)
    let device = layer.device
    layer.device = nil
    let drawn = view.submissionCount
    view.updateViewport { _ = $0.scroll(by: -$0.rowHeight) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(view.submissionCount == drawn)
    layer.device = device
    try await waitForFrame(of: view, "The scroll without a drawable")
}

/// A frame that draws while another waits to retry shows both, so the next tick draws nothing more.
@MainActor @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aFrameThatDrawsEndsTheRetry() async throws {
    let (view, window) = try frontTestView()
    defer { window.close() }
    let grid = try #require(view.gridSize)
    var terminal = Terminal(size: grid)
    for i in 0..<grid.rows * 2 { _ = terminal.write("row \(i)\r\n".utf8) }
    view.display(terminal)
    try await waitForFrame(of: view, "The first output")
    try await Task.sleep(for: .milliseconds(100))

    let layer = try #require(view.layer as? CAMetalLayer)
    let device = layer.device
    layer.device = nil
    let drawn = view.submissionCount
    view.updateViewport { _ = $0.scroll(by: -$0.rowHeight) }
    view.draw(in: view)
    layer.device = device
    view.draw(in: view)
    #expect(view.submissionCount == drawn + 1)
    try await Task.sleep(for: .milliseconds(100))
    #expect(view.submissionCount == drawn + 1)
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

@MainActor private func waitForFrame(of view: TerminalMetalView, _ change: Comment) async throws {
    let drawn = view.submissionCount
    let deadline = ContinuousClock.now + .seconds(5)
    while view.submissionCount == drawn {
        try #require(ContinuousClock.now < deadline, "\(change) drew no frame")
        try await Task.sleep(for: .milliseconds(10))
    }
}
#endif
