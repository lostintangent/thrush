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
    let client = TerminalClient { _ in
        throw URLError(.cannotConnectToHost)
    }
    let metalView = TerminalMetalView(frame: .zero)
    let terminalView = TerminalView(client, isActive: false, theme: .dark)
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
    #expect(canvas.backingColor == fill)
    #expect(metalView.convert(metalView.bounds, to: nil) == safe)
    let input = try #require(metalView.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let firstCell = input.convert(metalView.cellRect(.init(row: 0, column: 0)), to: nil)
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

/// SwiftUI moves a split by moving the view that holds its canvas, so the canvas hears its safe area change as it
/// moves under the toolbar, and keeps the terminal inside it. A terminal that holds its size keeps its top-leading
/// corner there as its split grows, and a canvas that held through a move takes the new safe area as it shows.
@MainActor @Test func macTerminalFollowsTheSafeAreaAsItsSplitMoves() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 480, height: 360),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.toolbar = NSToolbar(identifier: "Shell")
    window.toolbarStyle = .unified
    let host = NSView()
    window.contentView = host
    let split = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 120))
    host.addSubview(split)
    let metalView = TerminalMetalView(frame: .zero)
    let canvas = CanvasView(metalView: metalView)
    canvas.frame = split.bounds
    canvas.autoresizingMask = [.width, .height]
    split.addSubview(canvas)
    window.orderFront(nil)
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    let top = window.contentLayoutRect.maxY
    func terminal() -> CGRect { metalView.convert(metalView.bounds, to: nil) }
    try #require(top < host.bounds.maxY && terminal() == split.frame)

    split.setFrameOrigin(CGPoint(x: 0, y: host.bounds.maxY - 120))
    host.layoutSubtreeIfNeeded()
    let safe = CGRect(x: 0, y: split.frame.minY, width: 480, height: top - split.frame.minY)
    #expect(terminal() == safe)

    canvas.holdsTerminalSize = true
    split.frame = CGRect(x: 0, y: host.bounds.maxY - 200, width: 400, height: 200)
    host.layoutSubtreeIfNeeded()
    #expect(terminal() == safe)
    canvas.holdsTerminalSize = false
    #expect(terminal() == CGRect(x: 0, y: split.frame.minY, width: 400, height: top - split.frame.minY))

    canvas.holdsTerminalSize = true
    split.setFrameOrigin(.zero)
    host.layoutSubtreeIfNeeded()
    canvas.holdsTerminalSize = false
    host.layoutSubtreeIfNeeded()
    let toolbarCover = try #require(canvas.subviews.last)
    #expect(terminal() == split.frame && toolbarCover.frame.height == 0)
}

/// Whether the toolbar's empty trailing half shows the color of the canvas beneath it, as the window draws offscreen.
@MainActor private func toolbarShowsTheCanvas(in window: NSWindow) throws -> Bool {
    let frame = try #require(window.contentView?.superview)
    frame.layoutSubtreeIfNeeded()
    let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: image)
    let scale = CGFloat(image.pixelsWide) / frame.bounds.width
    func color(atHeight y: CGFloat) throws -> NSColor {
        let pixel = image.colorAt(x: Int(frame.bounds.width * 0.75 * scale), y: Int((frame.bounds.maxY - y) * scale))
        return try #require(pixel?.usingColorSpace(.sRGB))
    }
    let toolbar = try color(atHeight: (frame.bounds.maxY + window.contentLayoutRect.maxY) / 2)
    let canvas = try color(atHeight: 8)
    return [\NSColor.redComponent, \.greenComponent, \.blueComponent].allSatisfy {
        abs(toolbar[keyPath: $0] - canvas[keyPath: $0]) < 0.02
    }
}

/// A full-size content window's title bar draws a background of its own over the content beneath it unless it appears
/// transparent, and macOS takes that background away only while a scroll view's top meets the title bar. A terminal
/// that shows there keeps its history scroll view in the window, so its canvas shows beneath the toolbar from the
/// start, before any scroll, and again at once as a terminal that held its size shows.
@MainActor @Test(arguments: [true, false]) func macCanvasShowsBeneathAnOpaqueTitleBarBeforeAnyScroll(swiftUI: Bool) throws {
    _ = NSApplication.shared
    var theme = TerminalTheme.dark
    theme.palette = .init(foreground: theme.palette.foreground, background: .init(red: 0xc8, green: 0x3c, blue: 0x28),
                          ansi: theme.palette.ansi)
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 670, height: 470),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.toolbarStyle = .unifiedCompact
    defer { window.close() }
    let metalView = TerminalMetalView(frame: .zero)
    if swiftUI {
        let client = TerminalClient { _ in throw URLError(.cannotConnectToHost) }
        let hosting = NSHostingView(rootView: NavigationStack {
            TerminalView(client, theme: theme)
                .environment(\.terminalProbe, .init(metalView: metalView, isVisible: true))
                .navigationTitle("Terminal")
                .toolbar { ToolbarSpacer(.flexible) }
        })
        hosting.sceneBridgingOptions = [.toolbars, .title]
        hosting.sizingOptions = []
        window.contentView = hosting
    } else {
        window.toolbar = NSToolbar(identifier: "Shell")
        metalView.theme = theme
        window.contentView = CanvasView(metalView: metalView)
    }
    window.contentView?.layoutSubtreeIfNeeded()
    let canvas = try #require(metalView.superview as? CanvasView)
    try #require(window.toolbar?.isVisible == true && canvas.convert(canvas.bounds, to: nil) == window.contentView?.frame)
    #expect(try toolbarShowsTheCanvas(in: window))

    canvas.holdsTerminalSize = true
    metalView.macInput.frameShown()
    #expect(try !toolbarShowsTheCanvas(in: window))
    canvas.holdsTerminalSize = false
    #expect(try toolbarShowsTheCanvas(in: window))
}

/// AppKit lays out every scroll view in a window as the window resizes, and each one's scroll edge effect in a pass of
/// its own, even one whose size holds. Under a transparent title bar, as in a window that draws its own, a terminal's
/// history joins the window only when a scroll needs it, and a hidden
/// terminal's leaves once the frame that hides it shows, so neither a resize nor the frames that show or hide a tab
/// lay it out, and the next scroll finds it where the person left it.
/// VoiceOver skips the hidden terminal, whose parent no longer lists it.
@MainActor @Test func aTerminalsHistoryJoinsTheWindowOnlyForAScroll() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 480, height: 360),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    let metalView = TerminalMetalView(frame: .zero)
    let canvas = CanvasView(metalView: metalView)
    window.contentView = canvas
    window.orderFront(nil)
    defer { window.close() }
    canvas.layoutSubtreeIfNeeded()
    let input = metalView.macInput
    func history() -> NSView? { input.subviews.first { $0 is NSScrollView } }
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0,
                                     wheel3: 0))
    canvas.holdsTerminalSize = true
    input.frameShown()
    #expect(history() == nil)
    #expect(!input.isAccessibilityElement())

    var frame = window.frame
    frame.size.width += 80
    window.setFrame(frame, display: false)
    canvas.holdsTerminalSize = false
    canvas.layoutSubtreeIfNeeded()
    input.frameShown()
    #expect(history() == nil)
    #expect(input.isAccessibilityElement())
    input.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    let shown = try #require(history() as? NSScrollView)
    #expect(input.subviews.first === shown && shown.frame == input.bounds)

    var terminal = Terminal(size: try #require(metalView.gridSize))
    _ = terminal.write((1...60).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    metalView.display(terminal)
    metalView.updateViewport { $0.scroll(by: -$0.latest / 2) }
    let place = metalView.viewport.position
    let origin = shown.contentView.bounds.origin
    try #require(place > 0 && !metalView.viewport.isAtLatest && origin.y > 0)
    canvas.holdsTerminalSize = true
    #expect(shown.window != nil)
    input.frameShown()
    #expect(shown.window == nil)
    canvas.holdsTerminalSize = false
    canvas.layoutSubtreeIfNeeded()
    input.frameShown()
    #expect(history() == nil)
    #expect(shown.contentView.bounds.origin == origin && metalView.viewport.position == place)
    input.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    #expect(history() === shown && shown.window === window)
}

/// A narrow terminal keeps to its split with find showing, so it never spills over the split beside it. Find's bar
/// takes width from the field first, then drops the arrows, then the close button, then the count, and the field keeps what's
/// left for the query. 160 pt is about the app's least split.
@MainActor @Test(arguments: [
    (280.0, ["next", "previous", "close"], true), (240, ["close"], true), (160, [], false), (140, [], false),
    (120, [], false),
])
func macViewKeepsToANarrowSplitWithFindShowing(width: CGFloat, buttons: [String], showsCount: Bool) throws {
    _ = NSApplication.shared
    let client = TerminalClient { _ in throw URLError(.cannotConnectToHost) }
    let metalView = TerminalMetalView(frame: .zero)
    let root = HStack(spacing: 0) {
        TerminalView(client, isActive: false, theme: .dark)
            .environment(\.terminalProbe, .init(metalView: metalView))
            .frame(width: width)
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
    #expect(canvas.convert(canvas.bounds, to: nil) == CGRect(x: 0, y: 0, width: width, height: hosting.bounds.height))
    #expect(input.convert(input.bounds, to: nil).width == width)
    #expect(bar.frame == CGRect(x: 16, y: 8, width: width - 32, height: bar.idealSize.height))

    var shown: [String] = []
    var end = bar.bounds.maxX
    for name in ["close", "previous", "next"] {
        let button = try #require(bar.descendants.first { $0.accessibilityIdentifier() == "terminal.find.\(name)" })
        guard !button.isHidden else { continue }
        shown.insert(name, at: 0)
        let frame = button.convert(button.bounds, to: bar)
        #expect(frame.maxX <= end)
        end = frame.minX
    }
    #expect(shown == buttons)
    let field = bar.field.convert(bar.field.bounds, to: bar)
    #expect(field.minX >= 0 && field.width >= min(120, bar.bounds.width - 12) && field.maxX <= end)

    // A long count never takes the query's room or draws over the magnifier, and VoiceOver reads it either way.
    bar.query = "make"
    bar.status = "12 of 345"
    let cell = try #require(bar.field.cell as? NSSearchFieldCell)
    let text = cell.searchTextRect(forBounds: bar.field.bounds)
    let count = bar.field.count
    #expect(count.isHidden == !showsCount)
    if showsCount {
        #expect(text.width >= 32 && count.frame.minX >= text.maxX)
        #expect(count.frame.maxX <= cell.cancelButtonRect(forBounds: bar.field.bounds).minX)
    } else {
        #expect(text.width > 0)
    }
    #expect(bar.field.accessibilityValueDescription() == "12 of 345")
}

extension NSView {
    fileprivate var descendants: [NSView] { subviews + subviews.flatMap(\.descendants) }
}
#endif
