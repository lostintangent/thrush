import Synchronization
import ThrushCore

/// A snapshot with when its first undrawn bytes arrived. A newer snapshot keeps the earlier receipt, so a frame's
/// latency counts from the first bytes it draws.
struct Output: Sendable {
    let screen: Terminal.Snapshot
    let receipt: Double?
}

/// The session keeps reading while the main actor presents the latest ordinary output.
/// Rows travel as an immutable snapshot.
final class OutputMailbox: Sendable {
    private struct State: Sendable {
        var output: Output?
        var notified = false
    }
    private let state = Mutex(State())

    /// Returns true when the view needs a wakeup. At most one wakeup can be queued.
    func offer(_ screen: Terminal.Snapshot, receivedAt receipt: Double?) -> Bool {
        state.withLock { state in
            state.output = Output(screen: screen, receipt: state.output?.receipt ?? receipt)
            guard !state.notified else { return false }
            state.notified = true
            return true
        }
    }

    /// A draw or an ordered control can take the output before the queued wakeup arrives.
    func take(notification: Bool = false) -> Output? {
        state.withLock { state in
            if notification { state.notified = false }
            defer { state.output = nil }
            return state.output
        }
    }
}
