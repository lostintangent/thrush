#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Testing
import ThrushCore
@testable import Thrush

@MainActor @Test func outputArrivingDuringDrawSupersedesTheFirstInvalidation() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 140))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) { view.removeFromSuperview() } }
    view.setVisible(false)
    view.setVisible(true)
    let mailbox = OutputMailbox()
    var terminal = Terminal(size: .init(columns: 16, rows: 2))
    _ = terminal.write("old\r\n~ # clear".utf8)

    // The first Oshen Return message wakes the view. It can invalidate the view immediately.
    _ = terminal.write("\r\u{1b}[2K\u{1b}[32m~\u{1b}[0m # ".utf8)
    #expect(mailbox.offer(terminal.snapshot(), carriesBytes: true))
    let first = try #require(mailbox.take(notification: true))
    #expect(first.terminal.rows.last?.text == "~ # ")
    view.display(first.terminal)

    // These two reads can complete while the main actor is obtaining its drawable.
    _ = terminal.write("\u{1b}[32mclear\u{1b}[0m".utf8)
    #expect(mailbox.offer(terminal.snapshot(), carriesBytes: true))
    _ = terminal.write("\r\n".utf8)
    #expect(!mailbox.offer(terminal.snapshot(), carriesBytes: true))
    let encode = try #require(mailbox.take())
    #expect(encode.terminal.rows.map(\.text) == ["~ # clear", ""])
    view.display(encode.terminal)
    #expect(view.viewport.terminal?.generation == encode.terminal.generation)

    // Drawing takes the latest frame without queuing a second wakeup.
    _ = terminal.write("X".utf8)
    #expect(!mailbox.offer(terminal.snapshot(), carriesBytes: true))
    #expect(mailbox.take(notification: true)?.terminal.rows.last?.text == "X")
    #expect(mailbox.take() == nil)
}

@MainActor @Test func replayAndSynchronizedOutputWaitForEarlierShellMessages() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    try await waitFor("the loopback peer to listen") { peer.port != nil }
    let port = try #require(peer.port)
    let url = try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let actor = await ClientActor(size: .init(columns: 12, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    guard case .ready(resumed: false) = try await actor.nextChange() else {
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
        if let earlier = mailbox.take() { seen.append("pending " + earlier.terminal.rows[0].text) }
        let terminal = update.terminal
        switch update.change {
        case .output:
            #expect(await actor.snapshot().generation == terminal.generation)
            let state = terminal.modes.synchronizedOutput ? "synchronized " : "released "
            seen.append(state + terminal.rows[0].text)
        case .replay: seen.append("replay " + terminal.rows[0].text)
        case .closed:
            seen.append("ended " + terminal.rows[0].text)
            return false
        default:
            Issue.record("Unexpected client transition")
            return false
        }
        return true
    }
    #expect(seen == ["pending A", "synchronized AB", "synchronized ABC", "released ABCD",
                     "pending ABCDe", "replay R", "released RS", "pending RST", "ended RST"])
}
