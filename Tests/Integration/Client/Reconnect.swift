import Foundation
import Synchronization
import Thrush

/// A clock without wall-clock delays. A paused clock holds each sleep, ignoring task cancellation, until the
/// driver releases them, like timer callbacks already in flight.
private actor RetryClock {
    private var paused = false
    private var sleepers: [CheckedContinuation<Void, Never>] = []
    private var observers: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(for delay: Duration) async {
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

/// What the native driver does around SessionState's decisions: a write URLSession can't confirm, keys held
/// through retries and encoded under the modes the replay restores, and a retry the app hides.
struct Reconnect {
    let endpoint: URL

    func run() async throws {
        let clock = RetryClock()
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let attempts = Mutex(0)
        let latest = Mutex<URLSessionWebSocketTask?>(nil)
        let size = Terminal.Size(columns: 16, rows: 3)
        let makeSocket: @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask = { size in
            let attempt = attempts.withLock { $0 += 1; return $0 }
            // Each keystroke while waiting tries at once, and the server is out of reach for both.
            if (2...3).contains(attempt) { throw URLError(.notConnectedToInternet) }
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
        try await session.send(.paste("a\nb"))
        await clock.waitForSleepers(3)
        await clock.advance()
        try await waitForResumedReady(session)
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
        try await expect(.closed, from: session) // The shell exits once it has the keys.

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
        guard await session.show() else { throw Failure("Foreground did not reattach") }
        try await expect(.ready(resumed: true), from: session)
        try await expect(.replay, from: session)
        try await session.send(.text("back"))
        try await expect(.closed, from: session)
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
}
