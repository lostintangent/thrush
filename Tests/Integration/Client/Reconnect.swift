import Foundation
import Synchronization
import Thrush

/// The clock records requested backoff without wall-clock delays. A paused clock holds each sleep, ignoring
/// task cancellation, until the driver releases them, like timer callbacks already in flight.
private actor RetryClock {
    private(set) var delays: [Duration] = []
    private var paused = false
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var observers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(for delay: Duration) async {
        delays.append(delay)
        guard paused else { return }
        await withCheckedContinuation { continuation in
            sleepers.append(continuation)
            for observer in observers where observer.count <= sleepers.count { observer.continuation.resume() }
            observers.removeAll { $0.count <= sleepers.count }
        }
    }

    func pause() { paused = true }
    func waitForSleepers(_ count: Int) async {
        guard sleepers.count < count else { return }
        await withCheckedContinuation { observers.append((count, $0)) }
    }
    func advance() {
        paused = false
        for sleeper in sleepers { sleeper.resume() }
        sleepers.removeAll()
    }
}

/// Records each input write as it begins, including one whose delivery a socket loss leaves ambiguous.
private final class InputWrites: WebSocketFrameTrace {
    private let writes = Mutex<[String]>([])
    var all: [String] { writes.withLock { $0 } }

    func observe(_ event: String, attachment: Int, message: URLSessionWebSocketTask.Message?,
                 note: String?, stale: Bool?, closeCode: Int?, received: Int?) {
        guard event == "input-write", case .data(let bytes) = message else { return }
        writes.withLock { $0.append(String(decoding: bytes, as: UTF8.self)) }
    }
}

struct Reconnect {
    let endpoint: URL

    func run() async throws {
        try await closeDuringFirstRetry()
        let clock = RetryClock()
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let attempts = Mutex(0)
        let latest = Mutex<URLSessionWebSocketTask?>(nil)
        let size = Terminal.Size(columns: 16, rows: 3)
        let makeSocket: @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask = { size in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            // The sixth retry returns a socket. This visits the cap twice.
            if (2...6).contains(attempt) { throw URLError(.notConnectedToInternet) }
            guard let address = TerminalSession.socketURL(server: endpoint, id: "thrush lifecycle", size: size) else {
                throw Failure("Invalid reconnect endpoint")
            }
            let task = urlSession.webSocketTask(with: address)
            latest.withLock { $0 = task }
            return task
        }

        func open() async -> SessionActor {
            await SessionActor(size: size, sleepForRetry: { await clock.sleep(for: $0) }, makeSocket: makeSocket)
        }
        var session = await open()
        try await expect(.ready(resumed: false), from: session)
        try await session.send(.text("once"))
        try await expect(.output, from: session)
        // The peer saw the first write. Cancel the task while the session still believes it is
        // active, so a second send takes URLSession's actual ambiguous-write failure path.
        latest.withLock { $0 }?.cancel(with: .goingAway, reason: nil)
        let (_, interrupted) = try await urlSession.data(from: endpoint.appending(path: "checkpoint/interrupted"))
        try expectEqual((interrupted as? HTTPURLResponse)?.statusCode, 204, "The peer's socket-loss barrier")
        let writes = InputWrites()
        await session.trace(with: writes)
        // Each retry waits on the clock, so every keystroke below lands while the session waits to try again.
        await clock.pause()
        let result: Void? = try? await session.send(.text("ambiguous"))
        guard result == nil else { throw Failure("A write on the canceled socket succeeded") }
        try expectEqual(writes.all, ["ambiguous"], "Input writes on the canceled socket")
        try await expect(.reconnecting, from: session)
        await clock.waitForSleepers(1)
        // A keystroke skips the wait and tries at once, which fails while the server is out of reach.
        try await session.send(.key(.up))
        await clock.waitForSleepers(2)
        let emoji = String(repeating: "🪶", count: 16_384)
        try await reject(.paste(emoji + "x"), from: session)
        // One grapheme can exceed the byte budget, even when Control would encode it as no bytes.
        let grapheme = Character("a" + String(repeating: "\u{301}", count: 32_768))
        try await reject(.key(.character(grapheme), modifiers: .control), from: session)
        try await session.send(.paste("a\nb"))
        await clock.waitForSleepers(3)
        await clock.advance()
        try await waitForResumedReady(session)
        let schedule = [250, 500, 1_000, 2_000, 4_000, 4_000].map { Duration.milliseconds($0) }
        try await expectEqual(clock.delays, schedule, "The retry backoff")
        try await session.send(.key(.left))
        try expectEqual(writes.all, ["ambiguous"], "Input writes before the replay")
        try await expect(.replay, from: session) // Serialized application arrows and bracketed paste.
        try await expect(.output, from: session) // Peer acknowledged all three re-encoded inputs.
        let delivered = ["ambiguous", "\u{1B}OA", "\u{1B}[200~a\rb\u{1B}[201~", "\u{1B}OD"]
        // Held input drains exactly once, in order, after the replayed modes.
        let editor = await session.snapshot()
        try expectEqual(editor.isAlternate, true, "The alternate screen after the replay")
        try expectEqual(editor.rows[0].text, "ok", "The first row after the replay")
        try expectEqual(editor.modes.applicationCursorKeys, true, "Application cursor keys after the replay")
        try expectEqual(editor.modes.bracketedPaste, true, "Bracketed paste after the replay")
        try await expectEqual(session.terminal.title, "Original shell", "The title after the replay")
        try expectEqual(writes.all, delivered, "Input writes after the replay")

        try await session.send(.text("again"))
        try await expect(.reconnecting, from: session)
        // Exactly 64 KiB of source bytes across two items. Fresh ready must discard both.
        try await session.send(.text(String(emoji.dropLast())))
        try await session.send(.paste("abcd"))
        try await reject(.text("x"), from: session)
        try await expect(.replaced, from: session)
        // Replacement keeps the previous shell's normal screen in history, resets shell state and discards held input.
        let fresh = await session.snapshot()
        try await expectEqual(session.status, .connected, "The state after replacement")
        try expectEqual(fresh.isAlternate, false, "The alternate screen after replacement")
        try expectEqual(fresh.modes.applicationCursorKeys, false, "Application cursor keys after replacement")
        try expectEqual(fresh.modes.bracketedPaste, false, "Bracketed paste after replacement")
        try await expectEqual(session.terminal.title, "", "The title after replacement")
        try expectEqual(fresh.history.map(\.text).filter { !$0.isEmpty }, ["saved-main"], "History after replacement")
        try expectEqual(fresh.rows.map(\.text), ["", "", ""], "Rows after replacement")
        try await expectEqual(clock.delays, schedule + [.milliseconds(250)], "The retry backoff after replacement")
        try expectEqual(writes.all, delivered + ["again"], "Input writes after replacement")
        try await session.send(.text("clean"))
        try await expect(.output, from: session)
        try await expectEqual(session.text(inRow: 0), "new$ ", "The fresh prompt")
        try await expect(.output, from: session)
        try await expect(.closed, from: session)
        try await expectEqual(session.text(inRow: 0), "new$ clean", "The row at natural exit")
        guard !(await session.show()), !(await session.show(userInitiated: true)) else {
            throw Failure("The old session restarted after natural exit")
        }
        session = await open()
        try await expect(.ready(resumed: false), from: session)

        await clock.pause()
        try await session.send(.text("pause"))
        try await expect(.reconnecting, from: session)
        let waiting = Task { try await session.nextEvent() }
        await clock.waitForSleepers(1)
        let attemptsBeforeDetach = attempts.withLock { $0 }
        await session.hide()
        await clock.advance()
        guard case .failure = await waiting.result else { throw Failure("A receive survived backgrounding a suspended retry") }
        try await expectEqual(session.status, .idle, "The state after backgrounding a suspended retry")
        try expectEqual(attempts.withLock { $0 }, attemptsBeforeDetach, "Socket attempts after backgrounding a suspended retry")
        try await reject(.text("background"), from: session)
        guard await session.show() else { throw Failure("Foreground did not reattach") }
        try await expect(.ready(resumed: true), from: session)
        try await expect(.replay, from: session)
        try await session.send(.text("back"))
        try await expect(.closed, from: session)
    }

    private func closeDuringFirstRetry() async throws {
        let clock = RetryClock()
        let attempts = Mutex(0)
        let session = await SessionActor(size: nil, sleepForRetry: { await clock.sleep(for: $0) }) { _ in
            attempts.withLock { $0 += 1 }
            throw URLError(.notConnectedToInternet)
        }
        try expectEqual(attempts.withLock { $0 }, 0, "Socket attempts before an idle session is first shown")
        await clock.pause()
        guard await session.show() else { throw Failure("An idle session did not attach when first shown") }
        try await expect(.reconnecting, from: session)
        let pending = Task { try await session.nextEvent() }
        await clock.waitForSleepers(1)
        // Closing opens one socket to end the shell, and closes locally when that fails too.
        await session.closeShell()
        await clock.advance()
        let read = await pending.result
        guard case .success(.closed) = read else { throw Failure("A pending receive must hear the close, got \(read)") }
        try await expectEqual(session.status, .closed, "The state after offline explicit close")
        guard !(await session.show(userInitiated: true)) else { throw Failure("Offline explicit close did not cancel retry") }
        try expectEqual(attempts.withLock { $0 }, 2, "Socket attempts after offline explicit close")
    }

    private func waitForResumedReady(_ session: SessionActor, fileID: String = #fileID, line: Int = #line) async throws {
        // A retry may announce another unavailable factory before the next pull.
        for _ in 0..<7 {
            let event = try await session.nextEvent()
            if event == .ready(resumed: true) { return }
            guard event == .reconnecting else {
                throw Failure("An event during automatic recovery: expected reconnecting or ready(resumed: true), got \(event)",
                              fileID: fileID, line: line)
            }
        }
        throw Failure("The resumed socket was not ready after seven events", fileID: fileID, line: line)
    }

    private func expect(_ expected: SessionActor.Event, from session: SessionActor,
                        fileID: String = #fileID, line: Int = #line) async throws {
        try await expectEqual(session.nextEvent(), expected, "The next event", fileID: fileID, line: line)
    }

    private func reject(_ input: Terminal.Input, from session: SessionActor,
                        fileID: String = #fileID, line: Int = #line) async throws {
        do { try await session.send(input) }
        catch { return }
        throw Failure("The session accepted an invalid write", fileID: fileID, line: line)
    }
}
