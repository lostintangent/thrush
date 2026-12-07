import Synchronization
import ThrushCore

/// A copy of the terminal, and whether bytes from the wire changed it, as a resize answer's don't.
struct Output: Sendable {
    let screen: Terminal
    let carriesBytes: Bool
}

/// The session keeps reading while the main actor presents the latest ordinary output.
/// Rows travel in the copy of the terminal that `Terminal.snapshot()` makes for a reader.
final class OutputMailbox: Sendable {
    private struct State: Sendable {
        var output: Output?
        var notified = false
    }
    private let state = Mutex(State())

    /// Returns true when the view needs a wakeup. At most one wakeup can be queued.
    func offer(_ screen: Terminal, carriesBytes: Bool) -> Bool {
        state.withLock { state in
            state.output = Output(screen: screen, carriesBytes: carriesBytes || state.output?.carriesBytes == true)
            guard !state.notified else { return false }
            state.notified = true
            return true
        }
    }

    /// Whether output waits to be taken with bytes from the wire.
    var carriesBytes: Bool { state.withLock { $0.output?.carriesBytes == true } }

    /// A draw or an ordered control can take the output before the queued wakeup arrives.
    func take(notification: Bool = false) -> Output? {
        state.withLock { state in
            if notification { state.notified = false }
            defer { state.output = nil }
            return state.output
        }
    }
}
