import Synchronization
import ThrushCore

/// A copy of the terminal, and whether bytes from the wire changed it, as a resize answer's don't.
struct Output: Sendable {
    let terminal: Terminal
    let carriesBytes: Bool
}

/// The client keeps reading while the main actor presents the latest ordinary output.
/// Rows travel in the copy of the terminal that `Terminal.snapshot()` makes for a reader.
final class OutputMailbox: Sendable {
    private struct State: Sendable {
        var output: Output?
        var notified = false
        var newest: Terminal?
    }
    private let state: Mutex<State>

    /// A mailbox for a view that shows `terminal`, the client's when the view showed it.
    init(terminal: Terminal? = nil) { state = Mutex(State(newest: terminal)) }

    /// The newest copy of the terminal the client gave the view, which stays after the view takes it, so a view that
    /// takes the client from this one draws it as it shows.
    var newest: Terminal? { state.withLock { $0.newest } }

    /// Returns true when the view needs a wakeup. At most one wakeup can be queued.
    func offer(_ terminal: Terminal, carriesBytes: Bool) -> Bool {
        state.withLock { state in
            state.newest = terminal
            state.output = Output(terminal: terminal, carriesBytes: carriesBytes || state.output?.carriesBytes == true)
            guard !state.notified else { return false }
            state.notified = true
            return true
        }
    }

    /// Lets the next offer wake the view, even while output it hasn't taken waits.
    func wakeForNextOutput() { state.withLock { $0.notified = false } }

    /// Keeps a copy of the terminal the client hands the view in order rather than through the mailbox, as the newest.
    func keep(_ terminal: Terminal) { state.withLock { $0.newest = terminal } }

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
