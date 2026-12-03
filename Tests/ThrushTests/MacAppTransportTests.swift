#if os(macOS)
import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import Thrush

@MainActor private struct SessionTestView: View {
    let session: TerminalSession
    let shown: Bool

    // Command-line windows may be occluded. SwiftUI still mounts and removes the actual view.
    private var terminalView: some View {
        TerminalView(session).environment(\.terminalProbe, .init(isVisible: true))
    }

    var body: some View {
        if shown {
            terminalView
        } else {
            Color.clear
        }
    }
}

@MainActor private func metalView(in view: NSView) -> TerminalMetalView? {
    if let metalView = view as? TerminalMetalView { return metalView }
    return view.subviews.lazy.compactMap { metalView(in: $0) }.first
}

@MainActor private func waitForView(_ change: String, until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for \(change)")
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor @Test func remountedMacViewDisplaysOutputReadWhileRemoved() async throws {
    _ = NSApplication.shared
    let transport = ControlledTransport()
    let opens = Mutex<[Terminal.Size]>([])
    let session = TerminalSession(openTransport: { size in
        opens.withLock { $0.append(size) }
        return transport
    })
    let hostingView = NSHostingView(rootView: SessionTestView(session: session, shown: true))
    hostingView.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()

    await transport.emit("first\r\n")
    try await waitForView("the first native grid") { metalView(in: hostingView)?.snapshot?.rows.first?.text == "first" }
    let firstView = try #require(metalView(in: hostingView))
    let measured = try #require(firstView.gridSize)
    #expect(measured.columns > 1 && measured.rows > 1)
    #expect(opens.withLock { $0 } == [measured])

    hostingView.rootView = SessionTestView(session: session, shown: false)
    hostingView.layoutSubtreeIfNeeded()
    try await waitForView("native view removal") { firstView.window == nil && metalView(in: hostingView) == nil }
    await transport.emit("\u{1b}]2;Hidden title\u{7}second")
    try await waitForView("output while unmounted") { session.title == "Hidden title" }
    #expect(await transport.closes == 0)

    hostingView.rootView = SessionTestView(session: session, shown: true)
    hostingView.layoutSubtreeIfNeeded()
    try await waitForView("the new native grid") {
        guard let view = metalView(in: hostingView), view !== firstView, let rows = view.snapshot?.rows else { return false }
        return rows.prefix(2).map(\.text) == ["first", "second"]
    }
    #expect(opens.withLock { $0 } == [measured])
    #expect(session.status != .closed)
    try await session.close()
    #expect(await transport.closes == 1)
}

// A window that isn't key takes no typing, so the program hears that it lost focus and the cursor shows it.
@MainActor @Test func macViewInAWindowThatIsNotKeyDrawsUnfocused() async throws {
    _ = NSApplication.shared
    let session = TerminalSession(openTransport: { _ in ControlledTransport() })
    let hostingView = NSHostingView(rootView: SessionTestView(session: session, shown: true))
    hostingView.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()

    try await waitForView("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitForView("the unfocused cursor") { !view.drawsFocused }
    try await session.close()
}

@MainActor @Test func shellThatOpensDuringTheSpinnerWaitLeavesNoSpinner() async throws {
    _ = NSApplication.shared
    let transport = ControlledTransport()
    let requested = Mutex(false)
    let opening = AsyncStream<Void>.makeStream()
    let session = TerminalSession(openTransport: { _ in
        requested.withLock { $0 = true }
        for await _ in opening.stream { break }
        return transport
    })
    let hostingView = NSHostingView(rootView: SessionTestView(session: session, shown: true))
    hostingView.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()

    try await waitForView("the transport request") { requested.withLock { $0 } }
    try await Task.sleep(for: .milliseconds(50))
    // The shell opens while the main actor stays busy past the spinner's 200 ms wait, so the
    // spinner's wakeup runs after the first screen has already cancelled it.
    opening.continuation.yield()
    usleep(400_000)
    let view = try #require(metalView(in: hostingView))
    try await waitForView("the fresh shell") { view.snapshot != nil }
    try await Task.sleep(for: .milliseconds(100))
    #expect(view.cursorSpinnerFrameInWindow == nil)
    #expect(!view.subviews.contains { $0 is CursorSpinner })
    try await session.close()
}

// A window toolbar's safe area can settle after the window resizes, so one layout passes through two grids.
@MainActor @Test func macShellHearsOnlyTheGridALayoutSettlesOn() async throws {
    _ = NSApplication.shared
    let transport = ControlledTransport()
    let session = TerminalSession(openTransport: { _ in transport })
    let hostingView = NSHostingView(rootView: SessionTestView(session: session, shown: true))
    hostingView.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()
    await transport.emit("first")
    try await waitForView("the first native grid") { metalView(in: hostingView)?.snapshot?.rows.first?.text == "first" }
    let view = try #require(metalView(in: hostingView))
    let first = try #require(view.gridSize)

    window.setContentSize(NSSize(width: 440, height: 280))
    hostingView.layoutSubtreeIfNeeded()
    let passing = try #require(view.gridSize)
    window.setContentSize(NSSize(width: 440, height: 260))
    hostingView.layoutSubtreeIfNeeded()
    let settled = try #require(view.gridSize)
    #expect(first != passing && passing != settled && settled != first)

    let deadline = ContinuousClock.now + .seconds(5)
    while await transport.resizes.last != settled {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for the settled grid")
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await transport.resizes == [settled])
    try await waitForView("the settled grid on screen") { view.snapshot?.size == settled }
    try await session.close()
}

// A window the app keeps to show again holds keys from the moment it shows until its shell answers, so typing as it
// reopens reaches the shell.
@MainActor @Test func keysTypedAsAClosedWindowReopensReachTheShell() async throws {
    _ = NSApplication.shared
    let transport = ControlledTransport()
    let session = TerminalSession(openTransport: { _ in transport })
    let hostingView = NSHostingView(rootView: TerminalView(session))
    hostingView.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()
    try await waitForView("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitForView("the live shell") { view.acceptsTerminalInput }

    window.close()
    #expect(!view.acceptsTerminalInput)
    window.orderFront(nil)
    view.sendInput(.text("typed"))
    let deadline = ContinuousClock.now + .seconds(5)
    while await !transport.writes.contains(Data("typed".utf8)) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for the keys typed as the window reopened")
        try await Task.sleep(for: .milliseconds(10))
    }
    try await session.close()
}

/// A window that stays uncovered, as a window the window server hasn't yet reported covered does.
@MainActor private final class UncoveredWindow: NSWindow {
    override var occlusionState: OcclusionState { .visible }
}

@MainActor @Test func aWindowHiddenAndShownAgainDrawsAgain() async throws {
    _ = NSApplication.shared
    let session = TerminalSession(openTransport: { _ in ControlledTransport() })
    let hostingView = NSHostingView(rootView: TerminalView(session))
    hostingView.sizingOptions = []
    let window = UncoveredWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                                 styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    defer { window.close() }
    hostingView.layoutSubtreeIfNeeded()
    try await waitForView("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitForView("the live shell") { view.acceptsTerminalInput }
    #expect(view.active)

    // SwiftUI hides a window and shows it again as it reopens it, and its occlusion needn't change in between.
    window.orderOut(nil)
    #expect(!view.active)
    window.orderFront(nil)
    #expect(view.active)
    try await session.close()
}
#endif
