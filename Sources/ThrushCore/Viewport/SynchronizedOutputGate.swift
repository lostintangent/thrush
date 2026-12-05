/// Holds a program's synchronized output, DEC mode 2026, so a view never shows half an update, while the terminal
/// keeps parsing. A hold that hasn't ended after `limit` seconds shows anyway, and its host calls `release(at:)` at
/// the `deadline`. Output that replaces held or unshown output keeps its receipt, since those bytes are still
/// undrawn. While inactive, as for a hidden view, it keeps the latest output that would have shown, and hands it over
/// when it becomes active again.
package struct SynchronizedOutputGate {
    package typealias Output = (snapshot: Terminal.Snapshot, receivedAt: Double?)

    /// The longest synchronized output holds what a view shows, in seconds.
    package static let limit = 1.0

    private var active: Bool
    private var group: UInt64?
    private var expiry: Double?
    private var held: Output?
    /// The latest output that would have shown while inactive.
    private var ready: Output?

    package init(active: Bool = true) { self.active = active }

    /// When held output shows even though its group hasn't ended, or nil when nothing waits for it.
    package var deadline: Double? { active ? expiry : nil }

    /// Takes the terminal's latest snapshot at `time`, and returns the output to show now, if any.
    package mutating func submit(_ snapshot: Terminal.Snapshot, receivedAt: Double?, at time: Double) -> Output? {
        var released: Output?
        let id = snapshot.synchronizedOutputID
        if id != group {
            if id == nil {
                expiry = nil
            } else {
                // A repeated DECSET changes the id but keeps the hold's first deadline. A DECSET after the deadline
                // starts a new hold.
                released = release(at: time)
                if expiry == nil { expiry = time + Self.limit }
            }
            group = id
        }
        let output = (snapshot: snapshot, receivedAt: held?.receivedAt ?? receivedAt)
        guard expiry != nil else {
            held = nil
            return publish(output)
        }
        held = output
        return released ?? release(at: time)
    }

    /// The held output, once its deadline has passed at `time`. Out of line, so its callers share one copy.
    @inline(never)
    package mutating func release(at time: Double) -> Output? {
        guard let expiry, let held, time >= expiry else { return nil }
        self.expiry = nil
        self.held = nil
        return publish(held)
    }

    /// Starts or stops handing over output, and returns what shows when it starts again.
    package mutating func setActive(_ active: Bool, at time: Double) -> Output? {
        guard self.active != active else { return nil }
        self.active = active
        guard active else { return nil }
        // A long suspension may already have used up the hold. Its newer output wins over a complete one that
        // arrived before its group began.
        if let released = release(at: time) { return released }
        guard let ready else { return nil }
        return publish(ready)
    }

    package mutating func reset() {
        group = nil
        expiry = nil
        held = nil
        ready = nil
    }

    private mutating func publish(_ output: Output) -> Output? {
        let output = (snapshot: output.snapshot, receivedAt: ready?.receivedAt ?? output.receivedAt)
        guard active else {
            ready = output
            return nil
        }
        ready = nil
        return output
    }
}
