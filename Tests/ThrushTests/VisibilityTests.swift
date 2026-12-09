#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
import ThrushFixtures
import ThrushCore
@testable import Thrush

@MainActor private struct VisibilityHost: View {
    let client: TerminalClient
    let metalView: TerminalMetalView
    var shown = true
    var selected = true
    /// Whether the window shows the view, or nil to ask the window.
    var visible: Bool? = true

    private var terminalView: some View {
        TerminalView(client, isActive: selected)
            .environment(\.terminalProbe, .init(metalView: metalView, isVisible: visible))
    }

    var body: some View {
        if shown {
            terminalView
        } else {
            Color.clear
        }
    }
}

/// A client whose shell is the loopback peer's.
@MainActor private func peerClient(_ peer: ShellTestPeer, _ urlSession: URLSession) async throws -> TerminalClient {
    try await waitFor("the loopback peer") { peer.port != nil }
    let port = try #require(peer.port)
    let address = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
    return TerminalClient { _ in urlSession.webSocketTask(with: address) }
}

// A tab that starts hidden attaches at its first grid, keeps its terminal current and draws nothing, and the
// client marks what it missed. It shows the newest screen as it shows, and only removing it lets the shell go.
@MainActor @Test func aHiddenViewKeepsItsShellUntilSwiftUIRemovesIt() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = try await peerClient(peer, urlSession)
    // A client still open when the test's URL session is invalidated would make its next socket there.
    defer { await client.close() }
    let metalView = TerminalMetalView(frame: .zero)
    // Its renderer is ready as it lays out, as every view's after the first is, as when 20 tabs are restored.
    _ = try await ShaderPipelines.shared.pipeline(for: try #require(metalView.device))
    let host = NSHostingView(rootView: VisibilityHost(client: client, metalView: metalView, selected: false))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    func update(shown: Bool = true, selected: Bool = true, visible: Bool = true) {
        host.rootView = VisibilityHost(client: client, metalView: metalView, shown: shown, selected: selected,
                                       visible: visible)
        host.layoutSubtreeIfNeeded()
    }

    try await waitFor("the hidden tab's shell") { await client.actor.status == .connected && peer.opens == 1 }
    try peer.send("written while hidden", opcode: .binary)
    try await waitFor("the unseen output") { client.hasUnseenOutput }
    #expect(await client.actor.snapshot().rows.first?.text == "written while hidden")
    #expect(metalView.submissionCount == 0)

    update()
    #expect(!client.hasUnseenOutput)
    #expect(metalView.viewport.shownRows.first?.text == "written while hidden")
    try await waitFor("the shown tab's first frame") { metalView.submissionCount > 0 }

    // A tab hidden after it showed lets go of its copy, so the shell's writes don't keep its old rows alive.
    update(selected: false)
    try peer.send("\r\nwritten after hiding", opcode: .binary)
    try await waitFor("the unseen output") { client.hasUnseenOutput }
    #expect(metalView.viewport.source == nil)
    // An app that clears the mark, as one that mutes the tab does, hears the program's next write.
    client.hasUnseenOutput = false
    try await Task.sleep(for: .milliseconds(200))
    #expect(!client.hasUnseenOutput)
    try peer.send("\r\nwritten after clearing", opcode: .binary)
    try await waitFor("the unseen output") { client.hasUnseenOutput }
    update()
    #expect(metalView.viewport.shownRows.contains { $0.text == "written after hiding" })

    update(selected: false)
    update(visible: false)
    try peer.send("\r\nwritten before removal", opcode: .binary)
    try await waitFor("the unseen output") { client.hasUnseenOutput }
    try await Task.sleep(for: .milliseconds(350))
    #expect(await client.actor.status == .connected)
    #expect(peer.opens == 1 && peer.closes == 0)

    // Removing the view drops the output it held, so the native view keeps no copy of it to show.
    update(shown: false)
    try await waitFor("the removed view's detach") { await client.actor.status == .idle && peer.closes == 1 }
    let remounted = mountTestView(metalView)
    defer { withExtendedLifetime(remounted) {} }
    metalView.setDrawingVisible(true)
    #expect(metalView.viewport.source == nil)
}

/// A closed window the app keeps to show again, as a SwiftUI `Window` scene does, keeps its shell and draws nothing.
/// Showing it again draws what the shell wrote meanwhile, whether it comes to the front without the keyboard or
/// opens behind another window.
@MainActor @Test func aClosedWindowKeepsItsShellAndDrawsNothing() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = try await peerClient(peer, urlSession)
    defer { await client.close() }
    let metalView = TerminalMetalView(frame: .zero)
    let window = UncoveredWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                                 styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: TerminalView(client)
        .environment(\.terminalProbe, .init(metalView: metalView)))
    window.orderFront(nil)
    defer { window.close() }
    try await waitFor("the window's shell") { await client.actor.status == .connected }

    for (index, open) in [{ window.orderFront(nil) }, { window.order(.below, relativeTo: 0) }].enumerated() {
        window.close()
        let drawn = metalView.submissionCount
        try peer.send("written while closed \(index)", opcode: .binary)
        try await waitFor("the unseen output") { client.hasUnseenOutput }
        #expect(metalView.submissionCount == drawn)
        open()
        try await waitFor("the reopened window's frame") {
            !client.hasUnseenOutput && metalView.submissionCount > drawn
                && metalView.viewport.shownRows.contains { $0.text.hasSuffix("written while closed \(index)") }
        }
    }
    #expect(!window.isKeyWindow)
    #expect(peer.opens == 1 && peer.closes == 0)
}

/// A hidden tab keeps its terminal's size as its window resizes, so the resize lays out only the terminals a person
/// sees. As it shows, its first frame draws at the window's new size.
@MainActor @Test func aHiddenTabKeepsItsSizeUntilItShows() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = try await peerClient(peer, urlSession)
    defer { await client.close() }
    let metalView = TerminalMetalView(frame: .zero)
    let host = NSHostingView(rootView: VisibilityHost(client: client, metalView: metalView))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    func update(selected: Bool) {
        host.rootView = VisibilityHost(client: client, metalView: metalView, selected: selected)
        host.layoutSubtreeIfNeeded()
    }
    var widths: [Int] = []
    metalView.onFrameSubmitted = { [unowned metalView] _, _, _ in
        widths.append(metalView.currentDrawable?.texture.width ?? 0)
    }
    try await waitFor("the tab's first frame") { await client.actor.status == .connected && !widths.isEmpty }
    let grid = try #require(metalView.gridSize)

    update(selected: false)
    window.setContentSize(NSSize(width: 640, height: 240))
    host.layoutSubtreeIfNeeded()
    #expect(metalView.bounds.width == 440 && metalView.gridSize == grid)

    let drawn = widths.count
    update(selected: true)
    try await waitFor("the shown tab's frame") { widths.count > drawn }
    #expect(widths[drawn] == Int(640 * window.backingScaleFactor))
    #expect(try #require(metalView.gridSize).columns > grid.columns)
}

/// A tab that hides gives up every surface its layer drew into, the one with its last frame included, so hidden tabs
/// keep no frames. A tab hides as SwiftUI hides it, with a hidden view around it. As it shows, it draws its newest
/// screen at its full size in one frame, in the transaction that shows it, rather than showing nothing until the next
/// frame, and the frame shows the keyboard the app gave it in that turn.
@MainActor @Test func aHiddenTabGivesUpItsSurfacesAndDrawsAsItShows() async throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 370))
    let window = UncoveredWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let tab = NSView(frame: view.frame)
    tab.addSubview(view)
    window.contentView = tab
    window.orderFront(nil)
    defer { window.close() }
    // Each frame's target, which lives as long as the layer keeps its surface.
    final class Target {
        weak var texture: (any MTLTexture)?
        var width = 0
        var presentsWithTransaction = false
        var focused = false
    }
    var targets: [Target] = []
    view.onFrameSubmitted = { [unowned view] _, _, _ in
        let target = Target()
        target.texture = view.currentDrawable?.texture
        target.width = target.texture?.width ?? 0
        target.presentsWithTransaction = view.metalLayer.presentsWithTransaction
        target.focused = view.drawsFocused
        targets.append(target)
    }
    var terminal = Terminal(size: .init(columns: 40, rows: 10))
    for step in 1...3 {
        _ = terminal.write("Step \(step)\r\n".utf8)
        view.display(terminal)
        try await waitFor("frame \(step)") { targets.count >= step && view.inFlight == 0 }
    }
    #expect(targets.contains { $0.texture != nil })

    tab.isHidden = true
    view.drawsFocused = false
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    try await waitFor("the hidden tab's surfaces to go") { targets.allSatisfy { $0.texture == nil } }

    // The keyboard the app gives the tab in the turn that shows it shows in that one frame, as the tab lays out.
    _ = terminal.write("Written while hidden\r\n".utf8)
    view.display(terminal)
    tab.isHidden = false
    let drawn = targets.count
    view.setDrawingVisible(true)
    view.drawsFocused = true
    window.layoutIfNeeded()
    let shown = try #require(targets.last)
    #expect(targets.count == drawn + 1 && shown.presentsWithTransaction && shown.focused)
    #expect(shown.width == Int(view.bounds.width * window.backingScaleFactor))
    #expect(view.viewport.shownRows.contains { $0.text == "Written while hidden" })

    // Shown again at once, as ⌘1 ⌘2 ⌘1 does, before its clear pixel presents, it draws the same way. Hidden once
    // more, it still gives up every surface.
    try await waitFor("the shown frame to finish") { view.inFlight == 0 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(targets.count == drawn + 1)
    tab.isHidden = true
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    let hidden = targets.count
    tab.isHidden = false
    view.setDrawingVisible(true)
    window.layoutIfNeeded()
    let reshown = try #require(targets.last)
    #expect(targets.count == hidden + 1 && reshown.presentsWithTransaction && reshown.width == shown.width)
    tab.isHidden = true
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    try await waitFor("the surfaces to go again") { targets.allSatisfy { $0.texture == nil } }

    // A frame the display link draws before the tab lays out, as output arriving as it shows can, takes the clear
    // pixel's place as well, so the tab hidden again still gives up every surface.
    tab.isHidden = false
    view.setDrawingVisible(true)
    view.redraw()
    window.layoutIfNeeded()
    try await waitFor("the frame drawn ahead of layout to finish") { view.inFlight == 0 }
    tab.isHidden = true
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    try await waitFor("the surfaces to go once more") { targets.allSatisfy { $0.texture == nil } }

    // Shown in a key window AppKit hasn't reported uncovered yet, it draws the one frame that shows it and keeps it.
    tab.isHidden = false
    let unreported = targets.count
    view.drawFirstFrame()
    #expect(targets.count == unreported + 1 && targets.last?.presentsWithTransaction == true && !view.active)
    try await Task.sleep(for: .milliseconds(500))
    #expect(targets.count == unreported + 1 && targets.last?.texture != nil)
}

/// A panel that takes the keyboard without bringing its app forward, as the quick terminal's sheet does. AppKit reports
/// it uncovered only while it's `reported`.
@MainActor private final class Sheet: NSPanel {
    var reported = false {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var canBecomeKey: Bool { true }
    override var occlusionState: OcclusionState { reported && isVisible ? .visible : [] }
}

/// A window ordered out, as the quick terminal's sheet is once it slides away, gives up the surfaces its terminal drew
/// into, as a hidden tab does, while a covered one keeps them. Ordered in with the keyboard again, it draws the newest
/// screen, with the output that came while it was away, in the transaction that orders it in, and keeps that frame
/// until AppKit reports it uncovered.
@MainActor @Test func anOrderedOutWindowGivesUpItsSurfacesAndDrawsAsItOrdersIn() async throws {
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in pty })
    defer { await client.close() }
    let view = TerminalMetalView(frame: .zero)
    let sheet = Sheet(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240), styleMask: .nonactivatingPanel,
                      backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    sheet.contentView = NSHostingView(rootView: VisibilityHost(client: client, metalView: view, visible: nil))
    sheet.makeKeyAndOrderFront(nil)
    sheet.reported = true
    defer { sheet.close() }
    try #require(sheet.isKeyWindow)
    final class Target {
        weak var texture: (any MTLTexture)?
        var text = ""
        var presentsWithTransaction = false
    }
    var targets: [Target] = []
    view.onFrameSubmitted = { [unowned view] _, _, _ in
        let target = Target()
        target.texture = view.currentDrawable?.texture
        target.text = view.viewport.shownRows.map(\.text).joined(separator: "\n")
        target.presentsWithTransaction = view.metalLayer.presentsWithTransaction
        targets.append(target)
    }
    // Three frames, so the layer has made each surface it keeps for drawing.
    for line in 1...3 {
        await pty.emit(line == 1 ? "line 1" : "\r\nline \(line)")
        try await waitFor("line \(line)'s frame") {
            targets.last?.text.contains("line \(line)") == true && view.inFlight == 0
        }
    }
    let surfaces = targets.compactMap(\.texture).reduce(into: [ObjectIdentifier]()) {
        if !$0.contains(ObjectIdentifier($1)) { $0.append(ObjectIdentifier($1)) }
    }
    try #require(surfaces.count > 1)

    sheet.reported = false
    #expect(!view.active)
    try await Task.sleep(for: .milliseconds(200))
    #expect(targets.compactMap(\.texture).count == targets.count)
    sheet.reported = true
    #expect(view.active)

    // The window server keeps the frame it showed last until the window orders in again, so that surface stays.
    let lastFrame = try #require(targets.last?.texture)
    sheet.orderOut(nil)
    #expect(!view.active)
    try await waitFor("the ordered out window's surfaces to go") {
        targets.allSatisfy { $0.texture == nil || $0.texture === lastFrame }
    }

    await pty.emit("\r\nwritten while away")
    try await waitFor("the output while away") { await client.actor.text(inRow: 3).hasPrefix("written while away") }
    let drawn = targets.count
    sheet.reported = false
    sheet.makeKeyAndOrderFront(nil)
    let shown = try #require(targets.last)
    #expect(targets.count == drawn + 1 && shown.presentsWithTransaction && !view.active)
    #expect(shown.text.contains("written while away"))
    try await Task.sleep(for: .milliseconds(300))
    #expect(targets.count == drawn + 1 && shown.texture != nil)
    sheet.reported = true
    #expect(view.active)
}

/// The key window, as a window an active app orders front is. AppKit reports it uncovered only once it's `reported`,
/// as it does a few frames after a window opens, and never for one that opens under another.
@MainActor private final class KeyWindow: NSWindow {
    private var reported = false
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var occlusionState: OcclusionState { reported ? .visible : [] }

    func reportUncovered() {
        reported = true
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
}

/// How a tab moves to another window: to one that already shows, as a drop on its strip does, or to one that opens,
/// as a tear off does. SwiftUI may remove the view in the old window before or after the new one attaches.
struct WindowMove: Sendable, CustomTestStringConvertible {
    var opens: Bool
    var leavesFirst: Bool
    var width: CGFloat
    var testDescription: String {
        "\(opens ? "tear off" : "drop"), \(leavesFirst ? "old" : "new") view first, \(Int(width)) wide"
    }
}

/// A tab that moves to another window draws the screen its client kept in the transaction that shows it, at the new
/// window's grid, and keeps its shell. A window that opens draws that one frame before AppKit reports it uncovered, and
/// no other until it does.
@MainActor @Test(.serialized, arguments: [
    WindowMove(opens: false, leavesFirst: true, width: 440), WindowMove(opens: false, leavesFirst: false, width: 640),
    WindowMove(opens: true, leavesFirst: false, width: 440), WindowMove(opens: true, leavesFirst: true, width: 640),
])
func aTabMovedToAnotherWindowDrawsAsItShows(_ move: WindowMove) async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = try await peerClient(peer, urlSession)
    defer { await client.close() }
    let old = TerminalMetalView(frame: .zero), new = TerminalMetalView(frame: .zero)
    let oldHost = NSHostingView(rootView: VisibilityHost(client: client, metalView: old, visible: nil))
    let newHost = NSHostingView(rootView: VisibilityHost(client: client, metalView: new, shown: false, visible: nil))
    oldHost.sizingOptions = []
    newHost.sizingOptions = []
    let oldWindow = UncoveredWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                                    styleMask: .borderless, backing: .buffered, defer: false)
    oldWindow.isReleasedWhenClosed = false
    oldWindow.contentView = oldHost
    oldWindow.orderFront(nil)
    defer { oldWindow.close() }
    let newWindow = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: move.width, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
    newWindow.isReleasedWhenClosed = false
    defer { newWindow.close() }
    if !move.opens {
        newWindow.contentView = newHost
        newWindow.reportUncovered()
        newWindow.orderFront(nil)
    }
    try await waitFor("the old window's shell") { await client.actor.status == .connected && peer.opens == 1 }
    try peer.send("prompt $ ", opcode: .binary)
    try await waitFor("the prompt") { old.viewport.shownRows.first?.text.hasPrefix("prompt") == true }

    struct Frame {
        let text: String
        let size: Terminal.Size?
        let presentsWithTransaction: Bool
    }
    var frames: [Frame] = []
    new.onFrameSubmitted = { [unowned new] _, size, _ in
        frames.append(Frame(text: new.viewport.shownRows.map(\.text).joined(separator: "\n"), size: size,
                            presentsWithTransaction: new.metalLayer.presentsWithTransaction))
    }
    func leave() {
        oldHost.rootView = VisibilityHost(client: client, metalView: old, shown: false, visible: nil)
        oldHost.layoutSubtreeIfNeeded()
    }
    func arrive() {
        newHost.rootView = VisibilityHost(client: client, metalView: new, visible: nil)
        if move.opens {
            newWindow.contentView = newHost
            newWindow.makeKeyAndOrderFront(nil)
        }
        newHost.layoutSubtreeIfNeeded()
    }
    if move.leavesFirst {
        leave()
        arrive()
    } else {
        arrive()
        leave()
    }
    let first = try #require(frames.first, "No frame in the transaction that shows the tab")
    #expect(frames.count == 1 && first.presentsWithTransaction)
    #expect(first.text.hasPrefix("prompt $"))
    #expect(first.size != nil && first.size == new.gridSize)

    try peer.send("\r\nafter the move", opcode: .binary)
    if move.opens {
        // Until AppKit reports the window uncovered, the shell's output draws nothing.
        try await waitFor("the shell's output") { await client.actor.text(inRow: 1).hasPrefix("after the move") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(frames.count == 1 && !new.active)
        newWindow.reportUncovered()
    }
    try await waitFor("the moved tab's output") { frames.last?.text.contains("after the move") == true }
    #expect(peer.opens == 1 && peer.closes == 0)
}

/// A terminal laid out in a window made with no size, which is on no screen, draws at the screen's scale once the window
/// has a size and shows, rather than presenting frames its layer scales to nothing.
@MainActor @Test func aTerminalLaidOutBeforeItsWindowHasAScreenDrawsAtTheScreensScale() async throws {
    let window = UncoveredWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = TerminalMetalView(frame: .zero)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    window.setFrame(.init(x: 0, y: 0, width: 402, height: 370), display: false)
    window.orderFront(nil)
    defer { window.close() }
    var widths: [Int] = []
    view.onFrameSubmitted = { [unowned view] _, _, _ in widths.append(view.currentDrawable?.texture.width ?? 0) }
    var terminal = Terminal(size: .init(columns: 40, rows: 10))
    _ = terminal.write("Shown\r\n".utf8)
    view.display(terminal)
    try await waitFor("a frame") { !widths.isEmpty }
    #expect(widths.last == Int(402 * window.backingScaleFactor))
    #expect(view.layer?.contentsScale == window.backingScaleFactor)
}
#endif

#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
#endif

@MainActor @Test func hiddenDrawingCoalescesOutputAndRetainsTheNativeReader() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 370))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 40, rows: 10))
    _ = terminal.write("Build running\r\n".utf8)
    view.display(terminal)
    let initial = try #require(view.viewport.source?.generation)
    let submissions = view.submissionCount
    view.setDrawingVisible(false)
    for line in 1...60 {
        _ = terminal.write("Completed step \(line)\r\n".utf8)
        view.display(terminal)
    }
    #expect(view.viewport.source?.generation == initial)
    #expect(view.submissionCount == submissions)
    view.setDrawingVisible(true)
    #expect(view.viewport.source?.generation == terminal.generation)
    #expect(view.viewport.shownRows.contains { $0.text == "Completed step 60" })
}
