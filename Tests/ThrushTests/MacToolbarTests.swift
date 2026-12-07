#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import Thrush

enum MacWindowLayout: CaseIterable {
    case window, toolbar, toolbarIgnoringSafeArea, paddedToolbar
}

@MainActor @Test(arguments: MacWindowLayout.allCases)
func macViewFitsTheWindowContentLayout(host layout: MacWindowLayout) throws {
    _ = NSApplication.shared
    let session = TerminalSession { _ in
        throw URLError(.cannotConnectToHost)
    }
    let metalView = TerminalMetalView(frame: .zero)
    let terminalView = TerminalView(session, isActive: false, theme: .dark)
        .environment(\.terminalProbe, .init(metalView: metalView))
    var style: NSWindow.StyleMask = [.titled, .closable, .resizable]
    if layout != .window { style.insert(.fullSizeContentView) }
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 720, height: 480),
                          styleMask: style, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    if layout != .window {
        window.toolbar = NSToolbar(identifier: "Shell")
        window.toolbarStyle = .unified
    }
    let root = switch layout {
    case .window, .toolbar: AnyView(terminalView)
    case .toolbarIgnoringSafeArea: AnyView(terminalView.ignoresSafeArea())
    case .paddedToolbar: AnyView(terminalView.padding(24))
    }
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    window.contentView = hosting
    window.titlebarAppearsTransparent = true
    window.orderFront(nil)
    defer { window.close() }
    let host = try #require(window.contentView)
    host.layoutSubtreeIfNeeded()

    let canvas = try #require(metalView.superview as? CanvasView)
    let canvasFrame = canvas.convert(canvas.bounds, to: nil)
    let bounds = host.convert(host.bounds, to: nil)
    // A view meeting the toolbar's edge paints beneath it. A padded view stays inside the safe area.
    let safe = layout == .paddedToolbar ? window.contentLayoutRect.insetBy(dx: 24, dy: 24) : window.contentLayoutRect
    switch layout {
    case .window:
        #expect(canvasFrame == safe && canvasFrame == bounds)
    case .toolbar, .toolbarIgnoringSafeArea:
        #expect(window.toolbar?.isVisible == true)
        #expect(canvasFrame.maxY > safe.maxY && canvasFrame == bounds)
    case .paddedToolbar:
        #expect(canvasFrame == safe)
    }
    let shade = TerminalTheme.dark.palette.background
    let fill = CGColor(srgbRed: CGFloat(shade.red) / 255, green: CGFloat(shade.green) / 255,
                       blue: CGFloat(shade.blue) / 255, alpha: 1)
    #expect(canvas.layer?.backgroundColor == fill)
    #expect(metalView.convert(metalView.bounds, to: nil) == safe)
    let input = try #require(metalView.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let firstCell = input.convert(metalView.cellRect(row: 0, column: 0), to: nil)
    #expect(!firstCell.isEmpty && safe.contains(firstCell))
}

/// A SwiftUI window can lay a reopened terminal out under its toolbar before the safe area settles. AppKit insets a
/// scroll view there, but the history takes no inset, so the terminal stays at the latest.
@MainActor @Test func macToolbarLeavesTheHistoryAtTheLatest() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 480, height: 360),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.toolbar = NSToolbar(identifier: "Shell")
    window.toolbarStyle = .unified
    let host = NSView()
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    let safe = host.convert(window.contentLayoutRect, from: nil)
    try #require(safe.height < host.bounds.height)
    let view = TerminalMetalView(frame: safe)
    host.addSubview(view)
    host.layoutSubtreeIfNeeded()
    var terminal = Terminal(size: try #require(view.gridSize))
    _ = terminal.write((1...60).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    try #require(view.viewport.historyCount > 0 && view.viewport.isAtLatest)

    for frame in [host.bounds, safe] {
        view.frame = frame
        host.layoutSubtreeIfNeeded()
        #expect(view.viewport.isAtLatest, "\(frame)")
    }
    #expect(!view.subviews.lazy.flatMap(\.subviews).contains { $0 is MacLatestControl && !$0.isHidden })
}

/// A terminal in a 200 pt split keeps to its split with find showing, so it never spills over the split beside it.
/// Find's bar takes its width from the field and keeps its buttons whole.
@MainActor @Test func macViewKeepsToANarrowSplitWithFindShowing() throws {
    _ = NSApplication.shared
    let session = TerminalSession { _ in throw URLError(.cannotConnectToHost) }
    let metalView = TerminalMetalView(frame: .zero)
    let root = HStack(spacing: 0) {
        TerminalView(session, isActive: false, theme: .dark)
            .environment(\.terminalProbe, .init(metalView: metalView))
            .frame(width: 200)
        Color.clear
    }
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 600, height: 300),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.close() }
    hosting.layoutSubtreeIfNeeded()
    var terminal = Terminal(size: try #require(metalView.gridSize))
    _ = terminal.write("Line".utf8)
    metalView.display(terminal)

    let input = try #require(metalView.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let find = NSMenuItem(title: "", action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: "")
    find.tag = NSTextFinder.Action.showFindInterface.rawValue
    input.performTextFinderAction(find)
    hosting.layoutSubtreeIfNeeded()
    let bar = try #require(input.subviews.compactMap { $0 as? MacFindBar }.first)
    let canvas = try #require(metalView.superview)
    #expect(!bar.isHidden)
    #expect(canvas.convert(canvas.bounds, to: nil) == CGRect(x: 0, y: 0, width: 200, height: hosting.bounds.height))
    #expect(input.convert(input.bounds, to: nil).width == 200)
    #expect(bar.frame == CGRect(x: 16, y: 8, width: 168, height: bar.idealSize.height))
    let done = try #require(bar.descendants.compactMap { $0 as? NSButton }.first { $0.title == "Done" })
    let field = bar.field.convert(bar.field.bounds, to: bar), button = done.convert(done.bounds, to: bar)
    #expect(field.minX >= 0 && field.width > 0 && field.width < 180 && field.maxX < button.minX)
    #expect(button.maxX <= bar.bounds.maxX)
}

extension NSView {
    fileprivate var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}
#endif
