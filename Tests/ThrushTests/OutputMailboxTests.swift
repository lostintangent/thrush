#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Testing
import ThrushCore
import ThrushFixtures
@testable import Thrush

@MainActor @Test func outputArrivingDuringDrawSupersedesTheFirstInvalidation() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 320, height: 140))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) { view.removeFromSuperview() } }
    view.setVisible(false)
    view.setVisible(true)
    let mailbox = OutputMailbox()
    var terminal = Terminal(columns: 16, rows: 2, "old\r\n~ # clear")

    // The first Oshen Return message wakes the view. It can invalidate the view immediately.
    terminal.write("\r\(esc)[2K\(esc)[32m~\(esc)[0m # ")
    #expect(mailbox.offer(terminal.snapshot(), carriesBytes: true))
    let first = try #require(mailbox.take(notification: true))
    #expect(first.terminal.rows.last?.text == "~ # ")
    view.display(first.terminal)

    // These two reads can complete while the main actor is obtaining its drawable.
    terminal.write("\(esc)[32mclear\(esc)[0m")
    #expect(mailbox.offer(terminal.snapshot(), carriesBytes: true))
    terminal.write("\r\n")
    #expect(!mailbox.offer(terminal.snapshot(), carriesBytes: true))
    let encode = try #require(mailbox.take())
    #expect(encode.terminal.rows.map(\.text) == ["~ # clear", ""])
    view.display(encode.terminal)
    #expect(view.viewport.terminal?.generation == encode.terminal.generation)

    // Drawing takes the latest frame without queuing a second wakeup.
    terminal.write("X")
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
    for bytes in ["A", "\(esc)[?2026hB", "C", "\(esc)[?2026lD", "e"] {
        try peer.send(bytes, opcode: .binary)
    }
    try peer.send(#"{"type":"ready","resumed":true}"#, opcode: .text)
    for bytes in ["\(esc)[?2026hR", "\(esc)[?2026lS", "T"] { try peer.send(bytes, opcode: .binary) }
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
