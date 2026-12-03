#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Network
import Testing
import ThrushCore
@testable import Thrush

@MainActor @Test func outputArrivingDuringDrawSupersedesTheFirstInvalidation() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 140))
    #if os(macOS)
    let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = view
    #else
    let window = UIWindow(frame: view.frame)
    window.addSubview(view)
    #endif
    defer { view.removeFromSuperview() }
    view.setDrawingVisible(false)
    view.setDrawingVisible(true)
    let mailbox = OutputMailbox()
    var terminal = Terminal(size: .init(columns: 16, rows: 2))
    _ = terminal.write("old\r\n~ # clear".utf8)

    // The first Oshen Return message wakes the view. It can invalidate the view immediately.
    _ = terminal.write("\r\u{1b}[2K\u{1b}[32m~\u{1b}[0m # ".utf8)
    #expect(mailbox.offer(terminal.snapshot(), receivedAt: 1))
    let first = try #require(mailbox.take(notification: true))
    #expect(first.screen.rows.last?.text == "~ # " && first.receipt == 1)
    view.display(first.screen, receivedAt: first.receipt)
    #expect(view.received == 1)

    // These two reads can complete while the main actor is obtaining its drawable.
    _ = terminal.write("\u{1b}[32mclear\u{1b}[0m".utf8)
    #expect(mailbox.offer(terminal.snapshot(), receivedAt: 1.000026))
    _ = terminal.write("\r\n".utf8)
    #expect(!mailbox.offer(terminal.snapshot(), receivedAt: 1.000033))
    let encode = try #require(mailbox.take())
    #expect(encode.screen.rows.map(\.text) == ["~ # clear", ""])
    #expect(encode.receipt == 1.000026)
    view.display(encode.screen, receivedAt: encode.receipt)
    #expect(view.received == 1)
    #expect(view.snapshot?.generation == encode.screen.generation)

    // Drawing takes the latest frame without queuing a second wakeup.
    _ = terminal.write("X".utf8)
    #expect(!mailbox.offer(terminal.snapshot(), receivedAt: 2))
    #expect(mailbox.take(notification: true)?.screen.rows.last?.text == "X")
    #expect(mailbox.take() == nil)
}

@MainActor @Test func replayAndSynchronizedOutputWaitForEarlierShellMessages() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while peer.port == nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    let port = try #require(peer.port)
    let url = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let actor = await SessionActor(size: .init(columns: 12, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    guard case .ready(resumed: false) = try await actor.nextEvent() else {
        Issue.record("Expected a fresh shell")
        return
    }
    for bytes in ["A", "\u{1b}[?2026hB", "C", "\u{1b}[?2026lD", "e"] {
        try peer.send(bytes, opcode: .binary)
    }
    try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
    for bytes in ["\u{1b}[?2026hR", "\u{1b}[?2026lS", "T"] { try peer.send(bytes, opcode: .binary) }
    try peer.send(#"{"type":"exit"}"#, opcode: .text)

    let mailbox = OutputMailbox()
    var seen: [String] = []
    // Leave ordinary frames for the next barrier, as if the view were still preparing its drawable.
    try await actor.readUpdates(into: mailbox, notify: {}) { update in
        if let earlier = mailbox.take() { seen.append("pending " + earlier.screen.rows[0].text) }
        let screen = update.screen
        switch update.event {
        case .output:
            #expect(await actor.snapshot().generation == screen.generation)
            let state = screen.synchronizedOutputID == nil ? "released " : "synchronized "
            seen.append(state + screen.rows[0].text)
        case .replay: seen.append("replay " + screen.rows[0].text)
        case .closed:
            seen.append("ended " + screen.rows[0].text)
            return false
        default:
            Issue.record("Unexpected session transition")
            return false
        }
        return true
    }
    #expect(seen == ["pending A", "synchronized AB", "synchronized ABC", "released ABCD",
                     "pending ABCDe", "replay R", "released RS", "pending RST", "ended RST"])
}

@MainActor @Test func anEchoAfterAResizeAnswerKeepsItsOwnReceipt() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while peer.port == nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    let port = try #require(peer.port)
    let url = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let actor = await SessionActor(size: .init(columns: 6, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    guard case .ready(resumed: false) = try await actor.nextEvent() else {
        Issue.record("Expected a fresh shell")
        return
    }
    func send(_ bytes: String, opcode: NWProtocolWebSocket.Opcode = .binary) {
        do { try peer.send(bytes, opcode: opcode) } catch { Issue.record(error) }
    }

    // Synchronized output reaches the view in order, so it marks the end of each step.
    send("a\u{1b}[?2026h")
    let mailbox = OutputMailbox()
    var step = 0
    var typedAt: CFTimeInterval?
    var echo: Output?
    try await actor.readUpdates(into: mailbox, notify: {}) { _ in
        step += 1
        switch step {
        case 1: send("\u{1b}[?2026l")
        case 2:
            // The first echo has been shown. The keyboard's resize answer then arrives just before the next echo.
            send(#"{"type":"resize","cols":6,"rows":1}"#, opcode: .text)
            typedAt = CACurrentMediaTime()
            send("b")
            send("\u{1b}[?2026h")
        default:
            echo = mailbox.take()
            return false
        }
        return true
    }
    let frame = try #require(echo)
    #expect(frame.screen.rows.map(\.text) == ["ab"])
    #expect(try #require(frame.receipt) >= #require(typedAt))
}
