import Foundation
import Observation
import Synchronization
import Testing
@testable import Thrush
import ThrushCore

@MainActor private final class ChangeCount {
    private(set) var count = 0

    func observe(_ read: () -> Void) {
        withObservationTracking(read) {
            MainActor.assumeIsolated { self.count += 1 }
        }
    }
}

@MainActor @Test func observingSessionMetadataAcrossAttachments() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let session = TerminalSession(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    let titleChanges = ChangeCount()
    titleChanges.observe { _ = session.title }

    func attach(resumed: Bool) async throws {
        peer.resumeNextAttachment = resumed
        try #require(await session.actor.show())
        let event = try await session.actor.nextEvent()
        try #require(event == .ready(resumed: resumed))
    }
    func output(_ text: String, expecting expected: SessionActor.Event = .output) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await session.actor.nextEvent() == expected)
    }

    #expect(session.title.isEmpty && session.status == .disconnected)
    try await attach(resumed: false)
    // A newer server may send a control this client doesn't know, which it passes over.
    try peer.send(#"{"type":"notice"}"#, opcode: .text)
    try peer.send(#"{"type":"program","name":"vim"}"#, opcode: .text)
    try await output("ordinary output")
    #expect(titleChanges.count == 0 && session.status == .connected && session.program == "vim")
    try peer.send(#"{"type":"program"}"#, opcode: .text)
    try await output("\u{1b}]2;Shell title\u{7}")
    #expect(session.title == "Shell title" && titleChanges.count == 1 && session.program == nil)

    titleChanges.observe { _ = session.title }
    try await output("\u{1b}]7;file://mac/tmp/a%20b\u{7}\u{1b}]9;4;2;30\u{7}")
    #expect(session.workingDirectory?.host == "mac" && session.workingDirectory?.path == "/tmp/a b")
    #expect(session.progress == TerminalProgress(state: .error, percent: 30))
    try peer.send(#"{"type":"program","name":"vim"}"#, opcode: .text)
    try await output("\u{1b}]2;Shell title\u{7}more output")
    await session.actor.hide()
    try await attach(resumed: true)
    // The program stays until the server says otherwise after the replay.
    #expect(session.title == "Shell title" && titleChanges.count == 1 && session.program == "vim")
    #expect(await session.actor.text(inRow: 0) == "ordinary outputmore output")
    try await output("\u{1b}]2;Shell title\u{7}restored output", expecting: .replay)
    #expect(await session.actor.text(inRow: 0) == "restored output")
    #expect(titleChanges.count == 1 && session.workingDirectory == nil && session.progress == nil)

    // An empty replay supersedes the retained title, even without a title sequence.
    await session.actor.hide()
    try await attach(resumed: true)
    try await output("", expecting: .replay)
    #expect(session.title.isEmpty && titleChanges.count == 2)

    // A new shell in the old one's place runs no program yet, and a closed session runs none.
    await session.actor.hide()
    peer.resumeNextAttachment = false
    try #require(await session.actor.show())
    #expect(try await session.actor.nextEvent() == .replaced && session.program == nil)
    try peer.send(#"{"type":"program","name":"sleep"}"#, opcode: .text)
    try await output("\u{1b}]2;Finished\u{7}")
    #expect(session.program == "sleep")
    try peer.send(#"{"type":"exit"}"#, opcode: .text)
    #expect(try await session.actor.nextEvent() == .closed)
    #expect(session.title == "Finished" && session.status == .closed)
    #expect(session.program == nil)
}

@MainActor @Test func theAppHearsEachReadsBellOnceAndEveryNotificationInOrder() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let session = TerminalSession(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    var heard: [String] = []
    session.onBell = { heard.append("bell") }
    session.onNotification = { heard.append("\($0.title): \($0.body)") }
    func output(_ text: String) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await session.actor.nextEvent() == .output)
    }

    try #require(await session.actor.show())
    try #require(try await session.actor.nextEvent() == .ready(resumed: false))
    // Nothing else the app sees changes, and the app still hears them.
    try await output("\u{7}\u{7}\u{1b}]9;Tests passed\u{7}\u{1b}]777;notify;Codex;Done; 3 files changed\u{1b}\\")
    #expect(heard == ["bell", ": Tests passed", "Codex: Done; 3 files changed"])
    try await output("quiet output")
    try await output("\u{7}")
    #expect(heard == ["bell", ": Tests passed", "Codex: Done; 3 files changed", "bell"])
}

@MainActor @Test func theAppHearsEachCommandStartAndEndButNoneAReplayRestores() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let session = TerminalSession(url: try await endpoint(of: peer), id: UUID().uuidString, urlSession: urlSession)
    var heard: [String] = []
    session.onCommandStart = { heard.append("start") }
    session.onCommandEnd = { heard.append("end \($0.map(String.init) ?? "")") }
    func attach(resumed: Bool) async throws {
        peer.resumeNextAttachment = resumed
        try #require(await session.actor.show())
        try #require(try await session.actor.nextEvent() == .ready(resumed: resumed))
    }
    func output(_ text: String, expecting expected: SessionActor.Event = .output) async throws {
        try peer.send(text, opcode: .binary)
        #expect(try await session.actor.nextEvent() == expected)
    }
    let (a, c) = ("\u{1b}]133;A\u{7}", "\u{1b}]133;C\u{7}")
    let make = "\(a)$ make\r\n\(c)built\r\n\u{1b}]133;D;2\u{7}\(a)$ sleep 60\r\n\(c)"

    try await attach(resumed: false)
    try await output(make)
    #expect(heard == ["start", "end 2", "start"])

    // The replay restores both commands without the app hearing either again, and the running one still ends.
    await session.actor.hide()
    try await attach(resumed: true)
    try await output(make, expecting: .replay)
    #expect(heard == ["start", "end 2", "start"])
    try await output("\u{1b}]133;D;0\u{7}")
    #expect(heard == ["start", "end 2", "start", "end 0"])
}

// A size badge reads the grid the screen shows, so it follows the server's answer, not the view's request.
@MainActor @Test func sessionSizeChangesWhereTheAnswerLands() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let urlSession = URLSession(configuration: .ephemeral)
    defer { urlSession.invalidateAndCancel() }
    let session = TerminalSession(url: try await endpoint(of: peer), urlSession: urlSession)
    let (first, next) = (Terminal.Size(columns: 40, rows: 10), Terminal.Size(columns: 30, rows: 8))
    try await session.actor.sendResize(to: first)
    #expect(session.size == nil)
    try #require(await session.actor.show())
    #expect(try await session.actor.nextEvent() == .ready(resumed: false))
    #expect(session.size == first)

    try await session.actor.sendResize(to: next)
    #expect(session.size == first)
    try peer.send(#"{"type":"resize","cols":30,"rows":8}"#, opcode: .text)
    #expect(try await session.actor.nextEvent() == .output)
    #expect(session.size == next)
    await session.close()

    // An app transport answers as its resize returns.
    let app = TerminalSession(openTransport: { _ in ControlledTransport() })
    try await app.actor.sendResize(to: first)
    try #require(await app.actor.show())
    #expect(try await app.actor.nextEvent() == .ready(resumed: false))
    try await app.actor.sendResize(to: next)
    #expect(app.size == next)
    await app.close()
}

/// A session keeps as many rows of history as its server says it keeps, for live output and for a replay.
@MainActor @Test func aSessionKeepsTheHistoryItsServerKeeps() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let rows = String(repeating: "row\r\n", count: 1_500)
    peer.history = 2_000
    let session = await SessionActor(size: .init(columns: 10, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    #expect(try await session.nextEvent() == .ready(resumed: false))
    try peer.send(rows, opcode: .binary)
    #expect(try await session.nextEvent() == .output)
    #expect(await session.snapshot().history.count == 1_499)

    peer.history = 5
    peer.resumeNextAttachment = true
    await session.hide()
    await session.show()
    #expect(try await session.nextEvent() == .ready(resumed: true))
    try peer.send(rows, opcode: .binary)
    #expect(try await session.nextEvent() == .replay)
    #expect(await session.snapshot().history.count == 5)
}

@MainActor @Test func releasingSessionInterruptsQuietWebSocketReadAndPreservesTheShell() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    var session: TerminalSession? = TerminalSession { _ in sockets.webSocketTask(with: url) }
    weak let released = session
    let actor = try #require(session?.actor)
    try #require(await actor.show())

    try await actor.readUpdates(into: OutputMailbox(), notify: {}) { update in
        if update.event == .ready(resumed: false) { return false }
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
            } catch SessionActor.TransportError.concurrentRead {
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
    session = nil
    #expect(released == nil)
    try await waitFor("The read must return and the peer must see a disconnect.") { interrupted && peer.closes == 1 }
    #expect(peer.opens == 1)
    #expect(peer.receivedText.isEmpty)
    #expect(await actor.status == .idle)
}

/// The session takes text a program copies as the terminal applies it, so a view's copy can't keep megabytes of it.
@MainActor @Test func aViewsCopyHoldsNoTextForThePasteboard() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    // With no app to hear of it, the copy never reaches the pasteboard.
    let actor = await SessionActor(size: .init(columns: 8, rows: 2)) { _ in sockets.webSocketTask(with: url) }
    #expect(try await actor.nextEvent() == .ready(resumed: false))
    try peer.send("\u{1b}]52;c;aGk=\u{7}", opcode: .binary)
    #expect(try await actor.nextEvent() == .output)
    #expect(await actor.snapshot().copiedText == nil)
}

@Test func everySocketCanReceiveAWholeReplay() async {
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let endpoint = URL(string: "ws://127.0.0.1:9/socket")!
    let made = Mutex<[URLSessionWebSocketTask]>([])
    // URLSession's default and an app's own higher limit. A sized session opens its socket at once.
    for limit in [1 << 20, 128 << 20] {
        _ = await SessionActor(size: .init(columns: 80, rows: 24)) { _ in
            let task = sockets.webSocketTask(with: endpoint)
            task.maximumMessageSize = limit
            made.withLock { $0.append(task) }
            return task
        }
    }
    #expect(made.withLock { $0.map(\.maximumMessageSize) } == [64 << 20, 128 << 20])
}

@Test func aSessionOpensTheAppsURLWithOnlyItsShellAndGridAdded() throws {
    let size = Terminal.Size(columns: 45, rows: 30)
    func socket(_ url: String) -> String? {
        TerminalSession.socketURL(URL(string: url)!, id: "shell", size: size)?.absoluteString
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
    #expect(TerminalSession.socketURL(URL(string: "https://example.test/terminal?token=x")!, id: nil, size: size)?
        .absoluteString == "wss://example.test/terminal?token=x&cols=45&rows=30")

    for id in ["a+b c", "a/b&c=d", "100%", "café ☕️", "A-z.0_9~"] {
        let url = try #require(TerminalSession.socketURL(URL(string: "http://example.test")!, id: id, size: size))
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        // ThrushServer reads query items, which keep a plus.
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
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }
    let focusDuringReply = Mutex<Bool?>(nil)
    // Changes focus as the output's reply goes out, the moment a racing click or tap would land.
    await session.actor.trace(applied: { [actor = session.actor] _ in
        guard let focused = focusDuringReply.withLock({ $0.take() }) else { return }
        actor.assumeIsolated { actor in _ = Task { await actor.setFocused(focused) } }
    })
    let report = "\u{1b}[?1004h"

    // A program that asks hears the current focus at once, then each change, even one made while
    // the title it set is being published.
    try #require(await session.actor.show())
    #expect(try await session.actor.nextEvent() == .ready(resumed: false))
    focusDuringReply.withLock { $0 = true }
    try peer.send("\u{1b}]2;oshen\u{7}" + report, opcode: .binary)
    #expect(try await session.actor.nextEvent() == .output)
    await session.actor.setFocused(true)
    await session.actor.setFocused(false)
    try await waitFor("The program must hear each focus change once.") { peer.receivedBinary.count == 3 }
    #expect(peer.receivedBinary == ["\u{1b}[O", "\u{1b}[I", "\u{1b}[O"])
    withExtendedLifetime(session) {}
}

@MainActor @Test func aResumedProgramHearsTheCurrentAppearance() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }
    // Typed input follows any report on the same socket, so it marks where reports would have arrived.
    func expectWrites(_ expected: [String], through marker: String) async throws {
        try await session.actor.send(.text(marker))
        try await waitFor("The shell must receive \(marker).") { peer.receivedBinary.last == marker }
        #expect(peer.receivedBinary == expected + [marker])
    }
    func resume(replaying replay: String) async throws {
        await session.actor.hide()
        peer.resumeNextAttachment = true
        try #require(await session.actor.show())
        #expect(try await session.actor.nextEvent() == .ready(resumed: true))
        try peer.send(replay, opcode: .binary)
        #expect(try await session.actor.nextEvent() == .replay)
    }
    let light = TerminalTheme.light

    // Another attachment may have told the shell otherwise, so a resumed program that asked hears the current
    // appearance, and one that hasn't asked hears nothing.
    try #require(await session.actor.show())
    #expect(try await session.actor.nextEvent() == .ready(resumed: false))
    await session.actor.setPalette(light.palette, cursor: light.cursor)
    try await resume(replaying: "\u{1b}[?2031h")
    try await expectWrites(["\u{1b}[?997;2n"], through: "1")
    try await resume(replaying: "")
    try await expectWrites(["\u{1b}[?997;2n", "1"], through: "2")
}

/// A view SwiftUI removes after another view showed the session, as when a tab moves to another window, names the show
/// it began, so the session stays attached and keeps reading for the view that has it now.
@MainActor @Test func aHideNamingAnEarlierShowLeavesTheSessionAttached() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }
    let theme = TerminalTheme.light
    let removed = await session.actor.show(userInitiated: false, palette: theme.palette, cursor: theme.cursor)
    #expect(try await session.actor.nextEvent() == .ready(resumed: false))
    let current = await session.actor.show(userInitiated: false, palette: theme.palette, cursor: theme.cursor)

    await session.actor.hide(lifetime: removed.lifetime)
    try peer.send("still reading", opcode: .binary)
    #expect(try await session.actor.nextEvent() == .output)
    #expect(await session.actor.status == .connected)

    await session.actor.hide(lifetime: current.lifetime)
    try await waitFor("The current view's hide must detach.") { await session.actor.status == .idle && peer.closes == 1 }
    #expect(peer.opens == 1)
}

/// A view that shows the session while the view it replaces still waits on the shell hears the shell's next output,
/// and the replaced view's read ends.
@MainActor @Test func aShowWhileAnotherViewReadsTakesTheShellsNextOutput() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }
    defer { await session.close() }
    let theme = TerminalTheme.light
    _ = await session.actor.show(userInitiated: false, palette: theme.palette, cursor: theme.cursor)
    #expect(try await session.actor.nextEvent() == .ready(resumed: false))

    // The second read proves the first one is waiting on the shell.
    var waiting = false
    var ended = false
    let removed = (0..<2).map { _ in
        Task {
            do { _ = try await session.actor.nextEvent() } catch SessionActor.TransportError.concurrentRead {
                waiting = true
            } catch is CancellationError {
                ended = true
            }
        }
    }
    defer { for reader in removed { reader.cancel() } }
    try await waitFor("The first view must be waiting on the shell.") { waiting }

    _ = await session.actor.show(userInitiated: false, palette: theme.palette, cursor: theme.cursor)
    var events: [SessionActor.Event] = []
    let current = Task { events.append(try await session.actor.nextEvent()) }
    defer { current.cancel() }
    try peer.send("after the second show", opcode: .binary)
    try await waitFor("The second view must read the output.") { events == [.output] && ended }
    #expect(await session.actor.text(inRow: 0).hasPrefix("after the second show"))
}

/// A view that shows the session begins its lifetime before telling the shell its appearance, so the hide of the view
/// it replaces, landing meanwhile, leaves the shell attached.
@MainActor @Test func aHideDuringTheNextShowsAppearanceReportLeavesTheSessionAttached() async throws {
    let peer = try ShellTestPeer()
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }
    defer { await session.close() }
    let actor = session.actor
    let light = TerminalTheme.light, dark = TerminalTheme.dark
    let removed = await actor.show(userInitiated: false, palette: light.palette, cursor: light.cursor)
    #expect(try await actor.nextEvent() == .ready(resumed: false))
    try peer.send("\u{1b}[?2031h", opcode: .binary)
    #expect(try await actor.nextEvent() == .output)

    // The removed view's hide reaches the session as the report's write begins.
    let hidden = Mutex(false)
    await actor.trace(inputWrites: { _ in
        Task {
            await actor.hide(lifetime: removed.lifetime)
            hidden.withLock { $0 = true }
        }
    })
    _ = await actor.show(userInitiated: false, palette: dark.palette, cursor: dark.cursor)
    try await waitFor("The removed view's hide must land.") { hidden.withLock { $0 } }
    try await waitFor("The shell must hear the new appearance.") { peer.receivedBinary == ["\u{1b}[?997;1n"] }
    #expect(await actor.status == .connected)
    #expect(peer.opens == 1 && peer.closes == 0)
}

@MainActor private func endpoint(of peer: ShellTestPeer) async throws -> URL {
    try await waitFor("The loopback peer must be listening.") { peer.port != nil }
    let port = try #require(peer.port)
    return try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))
}

/// A server that takes the socket and never answers holds up an app that's dismissing its terminal only for the
/// close's cap, and the exit keeps trying after close returns.
@MainActor @Test func closingWaitsOutItsCapWhenTheServerNeverAnswers() async throws {
    let peer = try ShellTestPeer(answers: false)
    defer { peer.stop() }
    let url = try await endpoint(of: peer)
    let sockets = URLSession(configuration: .ephemeral)
    defer { sockets.invalidateAndCancel() }
    let session = TerminalSession { _ in sockets.webSocketTask(with: url) }

    let start = ContinuousClock.now
    await session.close()
    #expect(start.duration(to: .now) >= .seconds(3))
    #expect(session.status == .closed)
    try await Task.sleep(for: .milliseconds(250))
    #expect(peer.opens == 1 && peer.closes == 0)
}
