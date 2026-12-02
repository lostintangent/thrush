import QuartzCore

/// Paces the blink of a cursor that takes typing, like a classic terminal cursor: shown for half a second, then
/// hidden for half a second. The cursor shows whenever it moves or a key goes to the program, and its cycle starts
/// again. The view draws once at each switch and sleeps in between, with no display link.
@MainActor
package final class CursorBlink {
    /// How long the cursor stays shown, and then hidden.
    package nonisolated static let interval = 0.5

    private let redraw: @MainActor () -> Void
    private var wake: Task<Void, Never>?
    /// When the cursor next switches, or nil while it holds steady.
    private var due: Double?
    private var hidden = false

    init(redraw: @escaping @MainActor () -> Void) { self.redraw = redraw }

    isolated deinit { wake?.cancel() }

    /// Whether drawn frames show a blinking cursor.
    var isRunning: Bool { due != nil }

    /// Whether a frame drawn now hides the cursor. A cursor that `moved` shows and starts its cycle again.
    func hides(moved: Bool) -> Bool {
        if moved, isRunning { start() }
        return hidden
    }

    /// Follows a drawn frame. Paces the blink while the frame shows a cursor that blinks, otherwise stops.
    func frameDrawn(blinking: Bool) {
        guard blinking else { return stop() }
        if !isRunning { start() }
    }

    /// Shows a blinking cursor and starts its cycle again, as a keystroke does.
    func restart() {
        guard isRunning else { return }
        let wasHidden = hidden
        start()
        if wasHidden { redraw() }
    }

    func stop() {
        wake?.cancel()
        wake = nil
        due = nil
        hidden = false
    }

    private func start() {
        hidden = false
        hold(until: CACurrentMediaTime() + Self.interval)
    }

    /// Sleeps until the cursor switches, then draws it and waits for the next switch.
    private func hold(until due: Double) {
        wake?.cancel()
        self.due = due
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, due - CACurrentMediaTime())), tolerance: .milliseconds(4))
            guard !Task.isCancelled, let self else { return }
            hidden.toggle()
            hold(until: due + Self.interval)
            redraw()
        }
    }
}
