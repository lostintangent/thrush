import Foundation
import Observation
import Synchronization
import Testing
@testable import Thrush
import ThrushCore
import ThrushFixtures

@MainActor private final class ChangeCount {
    private(set) var count = 0

    func observe(_ read: () -> Void) {
        withObservationTracking(read) {
            MainActor.assumeIsolated { self.count += 1 }
        }
    }
}

@MainActor @Test func observingClientMetadataAcrossAttachments() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    let titleChanges = ChangeCount()
    titleChanges.observe { _ = client.title }

    func attach(resumed: Bool) async throws {
        peer.resumeNextAttachment = resumed
        try #require(await client.actor.attach())
        let change = try await client.actor.nextChange()
        try #require(change == .ready(resumed: resumed))
    }
    func output(_ text: String, expecting expected: ClientActor.Change = .output) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await client.actor.nextChange() == expected)
    }

    #expect(client.title.isEmpty && client.status == .disconnected)
    try await attach(resumed: false)
    // A newer server may send a control this client doesn't know, which it passes over.
    try peer.send(#"{"type":"notice"}"#, opcode: .text)
    try peer.send(#"{"type":"program","name":"vim"}"#, opcode: .text)
    try await output("ordinary output")
    #expect(titleChanges.count == 0 && client.status == .connected && client.program == "vim")
    try peer.send(#"{"type":"program"}"#, opcode: .text)
    try await output("\(esc)]2;Shell title\u{7}")
    #expect(client.title == "Shell title" && titleChanges.count == 1 && client.program == nil)

    titleChanges.observe { _ = client.title }
    try await output("\(esc)]7;file://mac/tmp/a%20b\u{7}\(esc)]9;4;2;30\u{7}")
    #expect(client.workingDirectory?.host == "mac" && client.workingDirectory?.path == "/tmp/a b")
    #expect(client.progress == TerminalProgress(state: .error, percent: 30))
    try peer.send(#"{"type":"program","name":"vim"}"#, opcode: .text)
    try await output("\(esc)]2;Shell title\u{7}more output")
    await client.actor.detach()
    try await attach(resumed: true)
    // The program stays until the server says otherwise after the replay.
    #expect(client.title == "Shell title" && titleChanges.count == 1 && client.program == "vim")
    #expect(await client.actor.text(inRow: 0) == "ordinary outputmore output")
    try await output("\(esc)]2;Shell title\u{7}restored output", expecting: .replay)
    #expect(await client.actor.text(inRow: 0) == "restored output")
    #expect(titleChanges.count == 1 && client.workingDirectory == nil && client.progress == nil)

    // An empty replay supersedes the retained title, even without a title sequence.
    await client.actor.detach()
    try await attach(resumed: true)
    try await output("", expecting: .replay)
    #expect(client.title.isEmpty && titleChanges.count == 2)

    // A new shell in the old one's place runs no program yet, and a closed client runs none.
    await client.actor.detach()
    peer.resumeNextAttachment = false
    try #require(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .replaced && client.program == nil)
    try peer.send(#"{"type":"program","name":"sleep"}"#, opcode: .text)
    try await output("\(esc)]2;Finished\u{7}")
    #expect(client.program == "sleep")
    try peer.send(#"{"type":"exit"}"#, opcode: .text)
    #expect(try await client.actor.nextChange() == .closed)
    #expect(client.title == "Finished" && client.status == .closed)
    #expect(client.program == nil)
}

@MainActor @Test func theAppHearsEachReadsBellOnceAndEveryNotificationInOrder() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    var heard: [String] = []
    client.onBell = { heard.append("bell") }
    client.onNotification = { heard.append("\($0.title): \($0.body)") }
    func output(_ text: String) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await client.actor.nextChange() == .output)
    }

    try #require(await client.actor.attach())
    try #require(try await client.actor.nextChange() == .ready(resumed: false))
    // Nothing else the app sees changes, and the app still hears them.
    try await output("\u{7}\u{7}\(esc)]9;Tests passed\u{7}\(esc)]777;notify;Codex;Done; 3 files changed\(esc)\\")
    #expect(heard == ["bell", ": Tests passed", "Codex: Done; 3 files changed"])
    try await output("quiet output")
    try await output("\u{7}")
    #expect(heard == ["bell", ": Tests passed", "Codex: Done; 3 files changed", "bell"])
}

@MainActor @Test func aClientListsTheLocalAddressesItsProgramsPrintAMomentAfterOutput() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    func output(_ text: String) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await client.actor.nextChange() == .output)
    }
    func listed(_ expected: [String]) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while client.localAddresses.map(\.absoluteString) != expected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.localAddresses.map(\.absoluteString) == expected)
    }

    try #require(await client.actor.attach())
    try #require(try await client.actor.nextChange() == .ready(resumed: false))
    try await output("  Local:   http://localhost:5173/\r\n  Network: http://192.168.1.20:5173/\r\n")
    try await output("\(esc)]8;;http://0.0.0.0:8000/docs\u{7}docs\(esc)]8;;\u{7}\r\n")
    try await listed(["http://localhost:8000/docs", "http://localhost:5173/"])
    try await output("again at http://localhost:5173/\r\n")
    try await listed(["http://localhost:5173/", "http://localhost:8000/docs"])
}

/// A client types its command once the shell's line editor reads its first line: once it draws the prompt after the
/// prompt's mark, or once it turns on bracketed paste. A mark a hook prints before the line editor starts isn't
/// enough, since the terminal would still echo the command above the prompt.
@MainActor @Test(arguments: [["\(esc)]133;A\u{7}", "% "], ["\(esc)[?2004h"]])
func aClientTypesItsCommandOnceItsShellReadsTheFirstLine(prompt: [String]) async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    // The wait for a shell that shows neither outlasts the test, so only the shell's output types the command.
    let client = ClientActor(connection: WebSocketConnection { _ in sockets.webSocketTask(with: url) },
                             command: "make test", sleep: { _ in try await Task.sleep(for: hang * 2) })
    let wire = Mutex<[String]>([])
    await client.trace(applied: { bytes in wire.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) } },
                       inputWrites: { bytes in wire.withLock { $0.append("typed " + String(decoding: bytes, as: UTF8.self)) } })
    func output(_ text: String) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await client.nextChange() == .output)
    }

    try #require(await client.attach())
    try #require(try await client.nextChange() == .ready(resumed: false))
    for text in ["Last login: today\r\n"] + prompt { try await output(text) }
    try await waitFor("The shell must hear its command") { !peer.receivedBinary.isEmpty }
    #expect(wire.withLock { $0 } == ["Last login: today\r\n"] + prompt + ["typed make test\r"])
}

@MainActor @Test func theAppHearsEachCommandStartAndEndButNoneAReplayRestores() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    var heard: [String] = []
    client.onCommandStart = { heard.append("start") }
    client.onCommandEnd = { heard.append("end \($0.map(String.init) ?? "")") }
    func attach(resumed: Bool) async throws {
        peer.resumeNextAttachment = resumed
        try #require(await client.actor.attach())
        try #require(try await client.actor.nextChange() == .ready(resumed: resumed))
    }
    func output(_ text: String, expecting expected: ClientActor.Change = .output) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await client.actor.nextChange() == expected)
    }
    let (a, c) = ("\(esc)]133;A\u{7}", "\(esc)]133;C\u{7}")
    let make = "\(a)$ make\r\n\(c)built\r\n\(esc)]133;D;2\u{7}\(a)$ sleep 60\r\n\(c)"

    try await attach(resumed: false)
    try await output(make)
    #expect(heard == ["start", "end 2", "start"])

    // The replay restores both commands without the app hearing either again, and the running one still ends.
    await client.actor.detach()
    try await attach(resumed: true)
    try await output(make, expecting: .replay)
    #expect(heard == ["start", "end 2", "start"])
    // A command ends under the title it ran with, though the shell's next one comes in the same read.
    try await output("\(esc)]2;build\u{7}")
    client.onCommandEnd = { [weak client] in heard.append("\(client?.title ?? "") ended \($0.map(String.init) ?? "")") }
    try await output("\(esc)]133;D;0\u{7}\(esc)]2;thrush\u{7}")
    #expect(heard == ["start", "end 2", "start", "build ended 0"] && client.title == "thrush")
}

// A size badge reads the grid the screen shows, so it follows the server's answer, not the view's request.
@MainActor @Test func clientSizeChangesWhereTheAnswerLands() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), urlSession: urlSession)
    let (first, next) = (Terminal.Size(columns: 40, rows: 10), Terminal.Size(columns: 30, rows: 8))
    try await client.actor.sendResize(to: first)
    #expect(client.size == nil)
    try #require(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .ready(resumed: false))
    #expect(client.size == first)

    try await client.actor.sendResize(to: next)
    #expect(client.size == first)
    try peer.send(#"{"type":"resize","cols":30,"rows":8}"#, opcode: .text)
    #expect(try await client.actor.nextChange() == .output)
    #expect(client.size == next)
    await client.close()

    // An app's PTY answers as its resize returns.
    let app = TerminalClient(pty: { _ in ControlledPTY() })
    try await app.actor.sendResize(to: first)
    try #require(await app.actor.attach())
    #expect(try await app.actor.nextChange() == .ready(resumed: false))
    try await app.actor.sendResize(to: next)
    #expect(app.size == next)
    await app.close()
}

/// A client keeps as many rows of history as its server says it keeps, for live output and for a replay.
@MainActor @Test func aClientKeepsTheHistoryItsServerKeeps() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let rows = String(repeating: "row\r\n", count: 1_500)
    peer.history = 2_000
    let client = await ClientActor(size: .init(columns: 10, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    #expect(try await client.nextChange() == .ready(resumed: false))
    try peer.send(rows, opcode: .binary)
    #expect(try await client.nextChange() == .output)
    #expect(await client.snapshot().history.count == 1_499)

    peer.history = 5
    peer.resumeNextAttachment = true
    await client.detach()
    await client.attach()
    #expect(try await client.nextChange() == .ready(resumed: true))
    try peer.send(rows, opcode: .binary)
    #expect(try await client.nextChange() == .replay)
    #expect(await client.snapshot().history.count == 5)
}

@MainActor @Test func releasingClientInterruptsQuietWebSocketReadAndPreservesTheShell() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    var client: TerminalClient? = TerminalClient { _ in sockets.webSocketTask(with: url) }
    weak let released = client
    let actor = try #require(client?.actor)
    try #require(await actor.attach())

    try await actor.readUpdates(into: OutputMailbox(), notify: {}) { update in
        if update.change == .ready(resumed: false) { return false }
        Issue.record("Expected a fresh shell")
        return false
    }

    // The second read proves the first one reached the quiet socket before the app releases it.
    var pendingRead = false
    var interrupted = false
    let readers = (0..<2).map { _ in
        Task {
            do {
                try await actor.readUpdates(into: OutputMailbox(), notify: {
                    Issue.record("The quiet socket delivered output.")
                }) { _ in
                    Issue.record("The quiet socket delivered an unexpected update.")
                    return false
                }
            } catch ClientActor.ConnectionError.concurrentRead {
                pendingRead = true
            } catch is CancellationError {
                interrupted = true
            } catch {
                Issue.record(error)
            }
        }
    }
    defer { for reader in readers { reader.cancel() } }
    try await waitFor("One reader must be waiting on the quiet socket.") { pendingRead }
    client = nil
    #expect(released == nil)
    try await waitFor("The read must return and the peer must see a disconnect.") { interrupted && peer.closes == 1 }
    #expect(peer.opens == 1)
    #expect(peer.receivedText.isEmpty)
    #expect(await actor.status == .idle)
}

/// The client takes text a program copies as the terminal applies it, so a view's copy can't keep megabytes of it.
@MainActor @Test func aViewsCopyHoldsNoTextForThePasteboard() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    // With no app to hear of it, the copy never reaches the pasteboard.
    let actor = await ClientActor(size: .init(columns: 8, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    #expect(try await actor.nextChange() == .ready(resumed: false))
    try peer.send("\(esc)]52;c;aGk=\u{7}", opcode: .binary)
    #expect(try await actor.nextChange() == .output)
    #expect(await actor.snapshot().events.copiedText == nil)
}

@Test func everySocketCanReceiveAWholeReplay() async {
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let endpoint = URL(string: "ws://127.0.0.1:9/socket")!
    let made = Mutex<[URLSessionWebSocketTask]>([])
    // URLSession's default and an app's own higher limit. A sized client opens its socket at once.
    for limit in [1 << 20, 128 << 20] {
        _ = await ClientActor(size: .init(columns: 80, rows: 24)) { _ in
            let task = sockets.webSocketTask(with: endpoint)
            task.maximumMessageSize = limit
            made.withLock { $0.append(task) }
            return task
        }
    }
    #expect(made.withLock { $0.map(\.maximumMessageSize) } == [64 << 20, 128 << 20])
}

@Test func aClientOpensTheAppsURLWithOnlyItsShellAndGridAdded() throws {
    let size = Terminal.Size(columns: 45, rows: 30)
    func socket(_ url: String) -> String? {
        TerminalClient.socketURL(URL(string: url)!, id: "shell", size: size)?.absoluteString
    }
    let attach = "id=shell&cols=45&rows=30"
    #expect(socket("http://127.0.0.1:9138") == "ws://127.0.0.1:9138/?" + attach)
    #expect(socket("ws://127.0.0.1:9138/") == "ws://127.0.0.1:9138/?" + attach)
    #expect(socket("https://example.test/apps/shell%20one") == "wss://example.test/apps/shell%20one?" + attach)
    #expect(socket("wss://example.test/terminal/") == "wss://example.test/terminal/?" + attach)
    #expect(socket("WSS://example.test/socket?service=terminal&token=x%2By#top")
        == "wss://example.test/socket?service=terminal&token=x%2By&" + attach)
    #expect(socket("ftp://example.test") == nil)
    #expect(socket("http:/socket") == nil)
    #expect(TerminalClient.socketURL(URL(string: "https://example.test/terminal?token=x")!, id: nil, size: size)?
        .absoluteString == "wss://example.test/terminal?token=x&cols=45&rows=30")

    for id in ["a+b c", "a/b&c=d", "100%", "café ☕️", "A-z.0_9~"] {
        let url = try #require(TerminalClient.socketURL(URL(string: "http://example.test")!, id: id, size: size))
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        // thrush-server reads query items, which keep a plus.
        #expect(query.queryItems?.filter { $0.name == "id" }.map(\.value) == [id])
        // A JavaScript server's URLSearchParams reads a plus as a space before it decodes escapes.
        let escaped = query.percentEncodedQueryItems?.first { $0.name == "id" }?.value
        #expect(escaped?.replacingOccurrences(of: "+", with: " ").removingPercentEncoding == id)
    }
}

@MainActor @Test func programsHearTheCurrentFocusEvenWhenItChangesDuringAReply() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient { _ in sockets.webSocketTask(with: url) }
    let focusDuringReply = Mutex<Bool?>(nil)
    // Changes focus as the output's reply goes out, the moment a racing click or tap would land.
    await client.actor.trace(applied: { [actor = client.actor] _ in
        guard let focused = focusDuringReply.withLock({ $0.take() }) else { return }
        actor.assumeIsolated { actor in _ = Task { await actor.setFocused(focused) } }
    })
    let report = "\(esc)[?1004h"

    // A program that asks hears the current focus at once, then each change, even one made while
    // the title it set is being published.
    try #require(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .ready(resumed: false))
    focusDuringReply.withLock { $0 = true }
    try peer.send("\(esc)]2;oshen\u{7}" + report, opcode: .binary)
    #expect(try await client.actor.nextChange() == .output)
    await client.actor.setFocused(true)
    await client.actor.setFocused(false)
    try await waitFor("The program must hear each focus change once.") { peer.receivedBinary.count == 3 }
    #expect(peer.receivedBinary == ["\(esc)[O", "\(esc)[I", "\(esc)[O"])
    withExtendedLifetime(client) {}
}

@MainActor @Test func aResumedProgramHearsTheCurrentAppearance() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient { _ in sockets.webSocketTask(with: url) }
    // Typed input follows any report on the same socket, so it marks where reports would have arrived.
    func expectWrites(_ expected: [String], through marker: String) async throws {
        try await client.actor.send(.text(marker))
        try await waitFor("The shell must receive \(marker).") { peer.receivedBinary.last == marker }
        #expect(peer.receivedBinary == expected + [marker])
    }
    func resume(replaying replay: String) async throws {
        await client.actor.detach()
        peer.resumeNextAttachment = true
        try #require(await client.actor.attach())
        #expect(try await client.actor.nextChange() == .ready(resumed: true))
        try peer.send(replay, opcode: .binary)
        #expect(try await client.actor.nextChange() == .replay)
    }
    let light = TerminalTheme.light

    // Another attachment may have told the shell otherwise, so a resumed program that asked hears the current
    // appearance, and one that hasn't asked hears nothing.
    try #require(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .ready(resumed: false))
    await client.actor.setPalette(light.palette, cursor: light.cursor)
    try await resume(replaying: "\(esc)[?2031h")
    try await expectWrites(["\(esc)[?997;2n"], through: "1")
    try await resume(replaying: "")
    try await expectWrites(["\(esc)[?997;2n", "1"], through: "2")
}

/// A view SwiftUI removes after another view attached the client, as when a tab moves to another window, names the
/// lifetime it began, so whichever of the two shows and hides first, the client stays attached and keeps reading for
/// the view that has it now.
@MainActor @Test func aDetachNamingAnEarlierViewsLifetimeLeavesTheClientAttached() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient { _ in sockets.webSocketTask(with: url) }
    let actor = client.actor, theme = TerminalTheme.light
    func shows(_ lifetime: UInt64) async -> Bool {
        await actor.attach(lifetime: lifetime, reclaim: false, palette: theme.palette, cursor: theme.cursor,
                         cellPixels: nil) != nil
    }
    let removed = actor.beginViewLifetime()
    #expect(await shows(removed))
    #expect(try await actor.nextChange() == .ready(resumed: false))
    let current = actor.beginViewLifetime()

    await actor.detach(lifetime: removed)
    #expect(await !shows(removed))
    #expect(await shows(current))
    try peer.send("still reading", opcode: .binary)
    #expect(try await actor.nextChange() == .output)
    #expect(await actor.status == .connected)

    await actor.detach(lifetime: current)
    try await waitFor("The current view's hide must detach.") { await actor.status == .idle && peer.closes == 1 }
    #expect(peer.opens == 1)
}

/// A view that shows the client while the view it replaces still waits on the shell hears the shell's next output,
/// and the replaced view's read ends.
@MainActor @Test func anAttachWhileAnotherViewReadsTakesTheShellsNextOutput() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient { _ in sockets.webSocketTask(with: url) }
    defer { await client.close() }
    let theme = TerminalTheme.light
    _ = await client.actor.attach(lifetime: client.actor.beginViewLifetime(), reclaim: false,
                                palette: theme.palette, cursor: theme.cursor, cellPixels: nil)
    #expect(try await client.actor.nextChange() == .ready(resumed: false))

    // The second read proves the first one is waiting on the shell.
    var waiting = false
    var ended = false
    let removed = (0..<2).map { _ in
        Task {
            do { _ = try await client.actor.nextChange() } catch ClientActor.ConnectionError.concurrentRead {
                waiting = true
            } catch is CancellationError {
                ended = true
            }
        }
    }
    defer { for reader in removed { reader.cancel() } }
    try await waitFor("The first view must be waiting on the shell.") { waiting }

    _ = await client.actor.attach(lifetime: client.actor.beginViewLifetime(), reclaim: false,
                                palette: theme.palette, cursor: theme.cursor, cellPixels: nil)
    var changes: [ClientActor.Change] = []
    let current = Task { changes.append(try await client.actor.nextChange()) }
    defer { current.cancel() }
    try peer.send("after the second show", opcode: .binary)
    try await waitFor("The second view must read the output.") { changes == [.output] && ended }
    #expect(await client.actor.text(inRow: 0).hasPrefix("after the second show"))
}

@MainActor private func endpoint(of peer: ShellTestPeer) async throws -> URL {
    try await waitFor("The loopback peer must be listening.") { peer.port != nil }
    let port = try #require(peer.port)
    return try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
}

/// Closing returns once the server has heard the exit and closed the socket, so an app that quits right after closing
/// its terminal leaves no shell running behind it, even when the server takes a while to end the shell.
@MainActor @Test func closingWaitsForTheServerToEndTheShell() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    peer.exitDelay = .milliseconds(300)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: sockets)
    try #require(await client.actor.attach())
    #expect(try await client.actor.nextChange() == .ready(resumed: false))

    await client.close()
    #expect(peer.endedShells == 1 && client.status == .closed)
}

/// A server that takes the socket and never answers holds up an app that's dismissing its terminal only for the
/// close's cap, and the exit keeps trying after close returns.
@MainActor @Test func closingWaitsOutItsCapWhenTheServerNeverAnswers() async throws {
    let peer = try ShellTestPeer(answers: false)
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let client = TerminalClient { _ in sockets.webSocketTask(with: url) }

    let start = ContinuousClock.now
    await client.close()
    #expect(start.duration(to: .now) >= .seconds(3))
    #expect(client.status == .closed)
    try await Task.sleep(for: .milliseconds(250))
    #expect(peer.opens == 1 && peer.closes == 0)
}
