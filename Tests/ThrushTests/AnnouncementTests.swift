import SwiftUI
import Testing
@testable import Thrush

@MainActor @Test func visibleViewAnnouncesEachDelayedReconnectAndEndsOnlyOnce() async throws {
    func waitFor(_ reason: Comment, until condition: () -> Bool) async throws {
        // A fresh simulator can stall the first test it runs for several seconds.
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), reason)
    }
    func label(in view: TerminalMetalView) -> String? {
        let spinner = view.subviews.compactMap { $0 as? CursorSpinner }.first
        #if os(macOS)
        return spinner?.accessibilityLabel()
        #else
        return spinner?.accessibilityLabel
        #endif
    }

    let peer = try ShellTestPeer()
    defer { peer.stop() }
    peer.automaticallySendsReady = false
    try await waitFor("The peer is listening.") { peer.port != nil }
    let port = try #require(peer.port)
    let endpoint = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    // Retrying at once leaves only the view's own delays. The integration tests cover the backoff.
    let session = TerminalSession(sleepForRetry: { _ in }) { _ in sockets.webSocketTask(with: endpoint) }
    var announcements: [String] = []
    var times: [ContinuousClock.Instant] = []
    let rect = CGRect(x: 0, y: 0, width: 440, height: 300)
    func surface() -> TerminalMetalView {
        let view = TerminalMetalView(frame: rect, device: nil)
        view.onAccessibilityAnnouncement = { message in
            announcements.append(message)
            times.append(.now)
        }
        return view
    }
    func terminalView(_ view: TerminalMetalView, isVisible: Bool = true) -> some View {
        TerminalView(session)
            .environment(\.terminalProbe, .init(metalView: view, isVisible: isVisible))
            .id(ObjectIdentifier(view))
    }
    let view = surface()
    #if os(macOS)
    _ = NSApplication.shared
    let host = NSHostingView(rootView: terminalView(view))
    host.sizingOptions = []
    let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    #else
    let host = UIHostingController(rootView: terminalView(view))
    let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map(UIWindow.init(windowScene:))
        ?? UIWindow(frame: rect)
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    host.view.layoutIfNeeded()
    #endif

    try await waitFor("The initial spinner is labeled Connecting.") { label(in: view) == "Connecting" && peer.opens == 1 }
    #expect(announcements.isEmpty)
    try peer.send(#"{"type":"ready","resumed":false}"#, opcode: .text)
    let output = "keep reading"
    try peer.send(output, opcode: .binary)
    try await waitFor("The live screen is displayed.") { view.snapshot?.rows.first?.text == output && label(in: view) == nil }
    view.selectWord(row: 0, column: 0)
    for episode in 1...2 {
        let started = ContinuousClock.now
        let opens = peer.opens
        peer.drop()
        try await waitFor("Recovery exposes its own label and posts its announcement.") {
            label(in: view) == "Reconnecting" && announcements.count >= episode && peer.opens > opens
        }
        #expect(times[episode - 1] - started >= .milliseconds(200))
        peer.drop() // A failed retry is still the same reconnect episode.
        try await waitFor("A second retry socket opened.") { peer.opens == opens + 2 }
        #expect(announcements == Array(repeating: "Reconnecting", count: episode))
        try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
        try peer.send(output, opcode: .binary)
        try await waitFor("The replay restored the live view.") { label(in: view) == nil }
        #expect(view.selectedText == "keep")
    }

    try peer.send("\u{1b}]2;old title\u{7}", opcode: .binary)
    try await waitFor("The old title is observable.") { session.title == "old title" }
    peer.drop()
    try await waitFor("A third reconnect is awaiting its ready frame.") { label(in: view) == "Reconnecting" && peer.opens == 6 }
    view.sendInput(.text("old-shell-only"))
    var typedDuringReplacement = false
    // The actor has adopted the new shell when its title clears, but the view still displays the old one.
    let typeOnOldScreen: @MainActor @Sendable () -> Void = {
        typedDuringReplacement = true
        view.sendInput(.text("key-during-replacement"))
        view.selectWord(row: 0, column: 0)
    }
    withObservationTracking { _ = session.title } onChange: {
        MainActor.assumeIsolated { typeOnOldScreen() }
    }
    try peer.send(#"{"type":"ready","resumed":false}"#, opcode: .text)
    try await waitFor("The view announces the replacement and returns to live input.") {
        announcements.last == "New shell" && label(in: view) == nil
    }
    #expect(typedDuringReplacement && session.status != .closed)
    #expect(view.viewport.isAtLatest && view.selectedText == "keep")
    let newPrompt = "replacement shell"
    try peer.send(newPrompt, opcode: .binary)
    try await waitFor("Fresh output appears on the live grid.") { view.snapshot?.rows.first?.text == newPrompt }
    view.setHistoryOffset(view.historyCount)
    #expect(view.snapshot?.rows.first?.text == output && view.selectedText == "keep")
    let previousShellRows = view.historyCount
    peer.drop()
    try await waitFor("The next socket reattaches to the replacement shell.") { label(in: view) == "Reconnecting" && peer.opens == 7 }
    try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
    try peer.send(newPrompt, opcode: .binary) // The server knows only its current shell.
    try await waitFor("The view finished replay while reading the previous shell.") { label(in: view) == nil }
    #expect(view.viewport.offset == previousShellRows && view.historyCount == previousShellRows)
    #expect(view.snapshot?.rows.first?.text == output && view.selectedText == "keep")
    view.setHistoryOffset(0)
    view.sendInput(.text("new-shell-only"))
    try await waitFor("The replacement shell receives its new input.") { peer.receivedBinary.contains("new-shell-only") }
    #expect(peer.receivedBinary == ["new-shell-only"])

    // A hidden view parks the shell. Shown again, it reattaches over the screen it kept, as a tab does.
    let closes = peer.closes
    host.rootView = terminalView(view, isVisible: false)
    try await waitFor("Hiding the view parks its socket.") { peer.closes == closes + 1 }
    host.rootView = terminalView(view)
    try await waitFor("The shown view announces its reattachment.") {
        label(in: view) == "Reconnecting" && announcements.count == 6 && peer.opens == 8
    }
    #expect(view.snapshot?.rows.first?.text == newPrompt)
    try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
    try peer.send(newPrompt, opcode: .binary)
    try await waitFor("The replay restored the shown view.") { label(in: view) == nil }

    // A new view on a parked session shows the screen the session kept before the replay arrives.
    host.rootView = terminalView(view, isVisible: false)
    try await waitFor("Hiding the view parks its socket again.") { peer.closes == closes + 2 }
    let returning = surface()
    host.rootView = terminalView(returning)
    try await waitFor("The new view announces its reattachment over the kept screen.") {
        label(in: returning) == "Reconnecting" && announcements.count == 7 && peer.opens == 9
    }
    #expect(returning.snapshot?.rows.first?.text == newPrompt)
    try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
    try peer.send(newPrompt, opcode: .binary)
    try await waitFor("The replay restored the new view.") { label(in: returning) == nil }

    try peer.send(#"{"type":"exit"}"#, opcode: .text)
    try await waitFor("The shell end is announced.") { announcements.last == "Shell closed" }
    let reopened = surface()
    host.rootView = terminalView(reopened)
    try await waitFor("A new view displays the ended session's final screen.") { reopened.snapshot?.rows.first?.text == newPrompt }
    #expect(announcements == ["Reconnecting", "Reconnecting", "Reconnecting", "New shell", "Reconnecting",
                              "Reconnecting", "Reconnecting", "Shell closed"])
}
