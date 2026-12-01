import QuartzCore

/// Paces the blink of a cursor that takes typing, in the rhythm of the system's text insertion point on Mac and
/// iPhone. The cursor shows solid whenever it moves or a key goes to the program, then blinks once a second. The
/// view draws once at each of a cycle's eight steps and sleeps in between, with no display link.
@MainActor
package final class CursorBlink {
    /// Each step of the one-second cycle: when it starts and the opacity it shows. Like the system's insertion
    /// point, the cursor shows for 0.5375 s, steps down through ¾, ½ and ¼ every 0.0375 s, hides for 0.2375 s
    /// and steps back up.
    package nonisolated static let steps: [(start: Double, opacity: Float)] = [
        (0, 1), (0.5375, 0.75), (0.575, 0.5), (0.6125, 0.25), (0.65, 0), (0.8875, 0.25), (0.925, 0.5), (0.9625, 0.75),
    ]
    package nonisolated static let period = 1.0

    /// When the `n`th step after the cursor showed solid starts, in seconds from then.
    nonisolated static func start(ofStep n: Int) -> Double {
        Double(n / steps.count) * period + steps[n % steps.count].start
    }

    private let redraw: @MainActor () -> Void
    private var wake: Task<Void, Never>?
    /// When the cursor last showed solid, or nil while it holds steady.
    private var shown: Double?
    /// How many steps the cursor has taken since it showed solid.
    private var step = 0

    init(redraw: @escaping @MainActor () -> Void) { self.redraw = redraw }

    isolated deinit { wake?.cancel() }

    /// Whether drawn frames show a blinking cursor.
    var isRunning: Bool { shown != nil }

    /// The cursor's opacity in a frame drawn now. A cursor that `moved` shows solid and starts its cycle again.
    func opacity(moved: Bool) -> Float {
        guard isRunning else { return 1 }
        if moved { start() }
        return Self.steps[step % Self.steps.count].opacity
    }

    /// Follows a drawn frame. Paces the blink while the frame shows a cursor that blinks, otherwise stops.
    func frameDrawn(blinking: Bool) {
        guard blinking else { return stop() }
        if !isRunning { start() }
    }

    /// Shows a blinking cursor solid and starts its cycle again, as a keystroke does.
    func restart() {
        guard isRunning else { return }
        let solid = Self.steps[step % Self.steps.count].opacity == 1
        start()
        if !solid { redraw() }
    }

    func stop() {
        wake?.cancel()
        wake = nil
        shown = nil
        step = 0
    }

    private func start() {
        let now = CACurrentMediaTime()
        shown = now
        step = 0
        hold(from: now)
    }

    /// Sleeps until the next step starts, then draws it and waits for the one after.
    private func hold(from shown: Double) {
        wake?.cancel()
        let next = step + 1
        let delay = shown + Self.start(ofStep: next) - CACurrentMediaTime()
        wake = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, delay)), tolerance: .milliseconds(4))
            guard !Task.isCancelled, let self, self.shown == shown else { return }
            step = next
            hold(from: shown)
            redraw()
        }
    }
}
