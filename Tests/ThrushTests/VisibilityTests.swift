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
    var visible = true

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
/// screen at its full size at once, in the transaction that shows it, rather than showing nothing until the next frame.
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
    }
    var targets: [Target] = []
    view.onFrameSubmitted = { [unowned view] _, _, _ in
        let target = Target()
        target.texture = view.currentDrawable?.texture
        target.width = target.texture?.width ?? 0
        target.presentsWithTransaction = view.presentsWithTransaction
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
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    try await waitFor("the hidden tab's surfaces to go") { targets.allSatisfy { $0.texture == nil } }

    _ = terminal.write("Written while hidden\r\n".utf8)
    view.display(terminal)
    tab.isHidden = false
    let drawn = targets.count
    view.setDrawingVisible(true)
    let shown = try #require(targets.last)
    #expect(targets.count == drawn + 1 && shown.presentsWithTransaction)
    #expect(shown.width == Int(view.bounds.width * window.backingScaleFactor))
    #expect(view.viewport.shownRows.contains { $0.text == "Written while hidden" })

    // Shown again at once, as ⌘1 ⌘2 ⌘1 does, before its clear pixel presents, it draws the same way. Hidden once
    // more, it still gives up every surface.
    try await waitFor("the shown frame to finish") { view.inFlight == 0 }
    tab.isHidden = true
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    let hidden = targets.count
    tab.isHidden = false
    view.setDrawingVisible(true)
    let reshown = try #require(targets.last)
    #expect(targets.count == hidden + 1 && reshown.presentsWithTransaction && reshown.width == shown.width)
    tab.isHidden = true
    view.setDrawingVisible(false)
    view.releaseSurfaces()
    try await waitFor("the surfaces to go again") { targets.allSatisfy { $0.texture == nil } }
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
