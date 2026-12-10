#if os(macOS)
import AppKit
import SwiftUI
import Synchronization
import Testing
import ThrushFixtures
@testable import Thrush

@MainActor private struct ClientTestView: View {
    let client: TerminalClient
    let shown: Bool

    // Command-line windows may be occluded. SwiftUI still mounts and removes the actual view.
    private var terminalView: some View {
        TerminalView(client).environment(\.terminalProbe, .init(isVisible: true))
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

/// Shows `root` in a borderless window, which the test closes when it ends.
@MainActor private func mount<Root: View>(_ root: Root, in kind: NSWindow.Type = NSWindow.self) -> (NSHostingView<Root>, NSWindow) {
    _ = NSApplication.shared
    let hostingView = NSHostingView(rootView: root)
    hostingView.sizingOptions = []
    let window = kind.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                           styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hostingView
    window.orderFront(nil)
    hostingView.layoutSubtreeIfNeeded()
    return (hostingView, window)
}

@MainActor @Test func remountedMacViewDisplaysOutputReadWhileRemoved() async throws {
    let pty = ControlledPTY()
    let opens = Mutex<[Terminal.Size]>([])
    let client = TerminalClient(pty: { size in
        opens.withLock { $0.append(size) }
        return pty
    })
    let (hostingView, window) = mount(ClientTestView(client: client, shown: true))
    defer { window.close() }

    await pty.emit("first\r\n")
    try await waitFor("the first native grid") { metalView(in: hostingView)?.viewport.shownRows.first?.text == "first" }
    let firstView = try #require(metalView(in: hostingView))
    let measured = try #require(firstView.gridSize)
    #expect(measured.columns > 1 && measured.rows > 1)
    #expect(opens.withLock { $0 } == [measured])

    hostingView.rootView = ClientTestView(client: client, shown: false)
    hostingView.layoutSubtreeIfNeeded()
    try await waitFor("native view removal") { firstView.window == nil && metalView(in: hostingView) == nil }
    await pty.emit("\u{1b}]2;Hidden title\u{7}second")
    try await waitFor("output while unmounted") { client.title == "Hidden title" }
    #expect(await pty.closes == 0)

    hostingView.rootView = ClientTestView(client: client, shown: true)
    hostingView.layoutSubtreeIfNeeded()
    try await waitFor("the new native grid") {
        guard let view = metalView(in: hostingView), view !== firstView else { return false }
        let rows = view.viewport.shownRows
        return rows.prefix(2).map(\.text) == ["first", "second"]
    }
    #expect(opens.withLock { $0 } == [measured])
    #expect(client.status != .closed)
    await client.close()
    #expect(await pty.closes == 1)
}

// A window that isn't key takes no typing, so the program hears that it lost focus and the cursor shows it.
@MainActor @Test func macViewInAWindowThatIsNotKeyDrawsUnfocused() async throws {
    let client = TerminalClient(pty: { _ in ControlledPTY() })
    let (hostingView, window) = mount(ClientTestView(client: client, shown: true))
    defer { window.close() }

    try await waitFor("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitFor("the unfocused cursor") { !view.drawsFocused }
    await client.close()
}

@MainActor @Test func shellThatOpensDuringTheSpinnerWaitLeavesNoSpinner() async throws {
    let pty = ControlledPTY()
    let requested = Mutex(false)
    let opening = AsyncStream<Void>.makeStream()
    let client = TerminalClient(pty: { _ in
        requested.withLock { $0 = true }
        for await _ in opening.stream { break }
        return pty
    })
    let (hostingView, window) = mount(ClientTestView(client: client, shown: true))
    defer { window.close() }

    try await waitFor("the PTY request") { requested.withLock { $0 } }
    try await Task.sleep(for: .milliseconds(50))
    // The shell opens while the main actor stays busy past the spinner's 200 ms wait, so the
    // spinner's wakeup runs after the first screen has already cancelled it.
    opening.continuation.yield()
    usleep(400_000)
    let view = try #require(metalView(in: hostingView))
    try await waitFor("the fresh shell") { view.viewport.source != nil }
    try await Task.sleep(for: .milliseconds(100))
    #expect(view.cursorSpinnerFrameInWindow == nil)
    #expect(!view.subviews.contains { $0 is CursorSpinner })
    await client.close()
}

// A window toolbar's safe area can settle after the window resizes, so one layout passes through two grids.
@MainActor @Test func macShellHearsOnlyTheGridALayoutSettlesOn() async throws {
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in pty })
    let (hostingView, window) = mount(ClientTestView(client: client, shown: true))
    defer { window.close() }
    await pty.emit("first")
    try await waitFor("the first native grid") { metalView(in: hostingView)?.viewport.shownRows.first?.text == "first" }
    let view = try #require(metalView(in: hostingView))
    let first = try #require(view.gridSize)

    window.setContentSize(NSSize(width: 440, height: 280))
    hostingView.layoutSubtreeIfNeeded()
    let passing = try #require(view.gridSize)
    window.setContentSize(NSSize(width: 440, height: 260))
    hostingView.layoutSubtreeIfNeeded()
    let settled = try #require(view.gridSize)
    #expect(first != passing && passing != settled && settled != first)

    try await waitFor("the settled grid") { await pty.resizes.last == settled }
    #expect(await pty.resizes == [settled])
    try await waitFor("the settled grid on screen") { view.viewport.source?.size == settled }
    await client.close()
}

// Keys typed into a new terminal before its shell opens reach the shell once it does, as typing right after a new tab
// opens does.
@MainActor @Test func keysTypedBeforeANewShellOpensReachIt() async throws {
    let pty = ControlledPTY()
    let requested = Mutex(false)
    let opening = AsyncStream<Void>.makeStream()
    let client = TerminalClient(pty: { _ in
        requested.withLock { $0 = true }
        for await _ in opening.stream { break }
        return pty
    })
    let (hostingView, window) = mount(ClientTestView(client: client, shown: true))
    defer { window.close() }

    try await waitFor("the PTY request") { requested.withLock { $0 } }
    let view = try #require(metalView(in: hostingView))
    view.sendInput(.text("typed"))
    opening.continuation.yield()
    try await waitFor("the keys typed as the shell opened") { await pty.writes.contains(Data("typed".utf8)) }
    await client.close()
}

// A window the app keeps to show again holds keys from the moment it shows until its shell answers, so typing as it
// reopens reaches the shell.
@MainActor @Test func keysTypedAsAClosedWindowReopensReachTheShell() async throws {
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in pty })
    let (hostingView, window) = mount(TerminalView(client))
    defer { window.close() }
    try await waitFor("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitFor("the live shell") { view.acceptsTerminalInput }

    window.close()
    #expect(!view.acceptsTerminalInput)
    window.orderFront(nil)
    view.sendInput(.text("typed"))
    try await waitFor("the keys typed as the window reopened") { await pty.writes.contains(Data("typed".utf8)) }
    await client.close()
}

// A paste that would run its lines waits for the app's answer, and one the program brackets goes straight to it.
@MainActor @Test func aPasteThatWouldPressReturnWaitsForTheApp() async throws {
    let pty = ControlledPTY()
    let client = TerminalClient(pty: { _ in pty })
    // The app turns down the first paste it's asked about and allows the rest.
    var asked: [String] = []
    let (hostingView, window) = mount(TerminalView(client) { asked.append($0); return asked.count > 1 })
    defer { window.close() }
    try await waitFor("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitFor("the live shell") { view.acceptsTerminalInput }
    func written(_ text: String) async -> Bool { await pty.writes.contains(Data(text.utf8)) }

    view.sendInput(.paste("rm -rf build\n"))
    try await waitFor("the app's question") { asked.count == 1 }
    view.sendInput(.paste("ls"))
    view.sendInput(.paste("one\ntwo"))
    try await waitFor("the paste the app allowed") { await written("one\rtwo") }
    await pty.emit("\u{1b}[?2004h$ ")
    try await waitFor("bracketed paste") { client.bracketsPaste }
    view.sendInput(.paste("three\n"))
    try await waitFor("the bracketed paste") { await written("\u{1b}[200~three\r\u{1b}[201~") }
    #expect(await written("ls"))
    #expect(await !written("rm -rf build\r"))
    #expect(asked == ["rm -rf build\n", "one\ntwo"])
    await client.close()
}

@MainActor @Test func aWindowHiddenAndShownAgainDrawsAgain() async throws {
    let client = TerminalClient(pty: { _ in ControlledPTY() })
    let (hostingView, window) = mount(TerminalView(client), in: UncoveredWindow.self)
    defer { window.close() }
    try await waitFor("the mounted view") { metalView(in: hostingView) != nil }
    let view = try #require(metalView(in: hostingView))
    try await waitFor("the live shell") { view.acceptsTerminalInput }
    #expect(view.active)

    // SwiftUI hides a window and shows it again as it reopens it, and its occlusion needn't change in between.
    window.orderOut(nil)
    #expect(!view.active)
    window.orderFront(nil)
    #expect(view.active)
    await client.close()
}
#endif
