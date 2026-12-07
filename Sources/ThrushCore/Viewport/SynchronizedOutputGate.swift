/// Holds a program's synchronized output, DEC mode 2026, so a view never shows half an update, while the terminal
/// keeps parsing. A hold that hasn't ended after `limit` seconds shows anyway, and its host calls `release(at:)` at
/// the `deadline`. While inactive, as for a hidden view, it keeps the latest output that would have shown, and hands
/// it over when it becomes active again.
package struct SynchronizedOutputGate {
    /// The longest synchronized output holds what a view shows, in seconds.
    package static let limit = 1.0

    private var active: Bool
    private var group: UInt64?
    private var expiry: Double?
    private var held: Terminal?
    /// The latest output that would have shown while inactive.
    private var ready: Terminal?

    package init(active: Bool = true) { self.active = active }

    /// When held output shows even though its group hasn't ended, or nil when nothing waits for it.
    package var deadline: Double? { active ? expiry : nil }

    /// Takes the terminal's latest output at `time`, and returns the output to show now, if any.
    package mutating func submit(_ terminal: Terminal, at time: Double) -> Terminal? {
        var released: Terminal?
        let id = terminal.modes.synchronizedOutputID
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
        guard expiry != nil else {
            held = nil
            return publish(terminal)
        }
        held = terminal
        return released ?? release(at: time)
    }

    /// The held output, once its deadline has passed at `time`. Out of line, so its callers share one copy.
    @inline(never)
    package mutating func release(at time: Double) -> Terminal? {
        guard let expiry, let held, time >= expiry else { return nil }
        self.expiry = nil
        self.held = nil
        return publish(held)
    }

    /// Starts or stops handing over output, and returns what shows when it starts again.
    package mutating func setActive(_ active: Bool, at time: Double) -> Terminal? {
        guard self.active != active else { return nil }
        self.active = active
        guard active else { return nil }
        // A long suspension may already have used up the hold. Its newer output wins over a complete one that
        // arrived before its group began.
        if let released = release(at: time) { return released }
        guard let ready else { return nil }
        return publish(ready)
    }

    /// Hands over the latest output an inactive gate kept aside, for a frame a view draws before it's active, and
    /// stays inactive. With `endingHold`, output a synchronized update still holds is handed over too, as a view with
    /// nothing to show needs.
    package mutating func handOver(at time: Double, endingHold: Bool) -> Terminal? {
        defer { ready = nil }
        guard let expiry, let held, endingHold || time >= expiry else { return ready }
        self.expiry = nil
        self.held = nil
        return held
    }

    package mutating func reset() {
        group = nil
        expiry = nil
        held = nil
        ready = nil
    }

    private mutating func publish(_ terminal: Terminal) -> Terminal? {
        guard active else {
            ready = terminal
            return nil
        }
        ready = nil
        return terminal
    }
}
