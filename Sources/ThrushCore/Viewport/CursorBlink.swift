/// The blink of a cursor that takes typing, like a classic terminal cursor: shown for half a second, then hidden
/// for half a second. Its cycle starts shown with the first frame that blinks it, and again whenever the cursor moves
/// or a key goes to the program.
package struct CursorBlink {
    /// How long the cursor stays shown, and then hidden.
    package static let interval = 0.5

    /// When the cycle started, while the cursor blinks.
    private var start: Double?
    /// The column and row of the blinking cursor, so moving it starts the cycle again.
    private var position: SIMD2<Int>?

    package init() {}

    /// Whether a frame shown at `time` hides a blinking cursor at `position`. A nil position means no cursor
    /// blinks, which stops the cycle.
    package mutating func hides(_ position: SIMD2<Int>?, at time: Double) -> Bool {
        guard let position else {
            stop()
            return false
        }
        if start == nil || position != self.position {
            start = time
            self.position = position
        }
        return Self.switches(since: start!, at: time).truncatingRemainder(dividingBy: 2) != 0
    }

    /// Shows a blinking cursor and starts its cycle again at `time`, as a keystroke does. It returns whether the
    /// cursor was hidden, so the view draws it at once.
    package mutating func restart(at time: Double) -> Bool {
        guard let start else { return false }
        self.start = time
        return Self.switches(since: start, at: time).truncatingRemainder(dividingBy: 2) != 0
    }

    package mutating func stop() {
        start = nil
        position = nil
    }

    /// When the cursor next switches after `time`, or nil while it doesn't blink.
    package func next(after time: Double) -> Double? {
        start.map { $0 + (Self.switches(since: $0, at: time) + 1) * Self.interval }
    }

    /// How many times the cursor has switched since `start`. A time before it counts none.
    private static func switches(since start: Double, at time: Double) -> Double {
        (max(0, time - start) / interval).rounded(.down)
    }
}
