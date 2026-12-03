import Dispatch
import QuartzCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// When the view draws: program output once its writes pause for a millisecond and at most once per refresh, and
/// a blink when the latest drawing said the picture next changes. On the Mac every other change draws through it
/// too, at most once per refresh. It runs the view's one display link only while a change or a fade needs ticks,
/// and sleeps on a timer otherwise.
/// "When a frame draws" in docs/rendering.md explains the schedule.
@MainActor
final class FramePacer {
    private(set) var schedule = Schedule()
    /// When the frame in progress was due, so its cost includes any wait past that.
    private(set) var due: Double?
    /// When the picture next changes on its own, from the latest drawing. At or before the frame time, the picture
    /// changes at every refresh, so each tick draws until a drawing says otherwise.
    var nextDraw: Double? {
        didSet {
            changing = nextDraw.map { $0 <= frameTime } ?? false
            armWake()
            updateLink()
        }
    }
    /// When synchronized output that hasn't ended shows anyway. The pacer calls `release` then.
    var deadline: Double? {
        didSet { if deadline != oldValue { armWake() } }
    }
    /// Whether the picture changes at every refresh, as during a fade, so every tick draws.
    private(set) var changing = false
    /// When a frame drawn now shows on the media clock: the refresh the link last ticked for, or now once that
    /// has passed.
    var frameTime: Double { max(CACurrentMediaTime(), target) }

    private unowned let view: TerminalMetalView
    private let draw: @MainActor () -> Void
    private let redraw: @MainActor () -> Void
    private let release: @MainActor (Double) -> Void
    private var link: CADisplayLink?
    /// Whether the link ticks at the display's own rate for output, rather than a fade's slower one.
    private(set) var linkFollowsOutput: Bool?
    private var timer: DispatchSourceTimer?
    /// Sleeps until the picture next changes or held output must show.
    private var wake: DispatchSourceTimer?
    /// The refresh the latest tick was for.
    private var target = 0.0
    /// The refresh that the waiting change draws for.
    private var pending: Double?
    /// When the first change the waiting frame shows arrived.
    private var firstChange = 0.0
    /// The refresh the latest frame was drawn for. The compositor shows each frame for at least
    /// one refresh, so a second frame for the same refresh would show a refresh late.
    private var drawn: Double?
    private var lastOutput = 0.0
    /// A change arrived since the last tick, so the link runs until the next one.
    private var awaitingTick = false
    /// The next tick draws a frame, one that couldn't draw or one that wakes the compositor.
    private var tickDraws = false

    init(view: TerminalMetalView, draw: @escaping @MainActor () -> Void,
         redraw: @escaping @MainActor () -> Void, release: @escaping @MainActor (Double) -> Void) {
        self.view = view
        self.draw = draw
        self.redraw = redraw
        self.release = release
    }

    isolated deinit {
        link?.invalidate()
        timer?.cancel()
        wake?.cancel()
    }

    /// Schedules newly arrived output, which draws once its writes pause.
    func outputChanged() {
        lastOutput = CACurrentMediaTime()
        changed()
    }

    /// Schedules a change the user or the app made, such as a scroll. It joins any output waiting to draw, and
    /// otherwise draws at once unless the coming refresh already has a frame.
    func frameChanged() { changed() }

    private func changed() {
        awaitingTick = true
        updateLink()
        let now = CACurrentMediaTime()
        if pending == nil { firstChange = now }
        let refresh = pending ?? schedule.refresh(after: now, past: drawn)
        pending = refresh
        arm(schedule.drawTime(for: refresh, change: firstChange, output: lastOutput))
    }

    /// Follows a submitted frame, which includes all waiting output, and whose drawing changes next at `next`.
    /// Only a frame that draws ends a fade, so a fade's last frame never goes missing. It also stands in for a frame
    /// the next tick would draw.
    func drew(next: Double?) {
        drawn = pending ?? schedule.refresh(after: CACurrentMediaTime(), past: drawn)
        cancel()
        tickDraws = false
        nextDraw = next
    }

    func record(cost: Double) { schedule.drew(cost: cost) }

    /// Draws a frame that couldn't draw, such as without a drawable, at the next tick.
    func retry() {
        tickDraws = true
        updateLink()
    }

    #if os(macOS)
    /// Draws an unchanged frame at the next tick, unless a frame waits to draw or the coming refresh already has one.
    /// AppKit has often queued the scroll's first event already, and a frame drawn at once would make it hold that
    /// event until the refresh after. A change that arrives before the tick draws in the frame's place.
    func wakeCompositor() {
        let now = CACurrentMediaTime()
        guard pending == nil, schedule.refresh(after: now, past: drawn) == schedule.refresh(after: now, past: nil)
        else { return }
        tickDraws = true
        updateLink()
    }
    #endif

    /// Drops the link and its refreshes, so the next link follows the view's current window and display.
    func reattach() {
        link?.invalidate()
        link = nil
        schedule = Schedule()
        drawn = nil
        updateLink()
    }

    /// Forgets waiting output and blinks and stops ticking. The view draws its latest state when it shows again.
    func stop() {
        cancel()
        awaitingTick = false
        tickDraws = false
        nextDraw = nil
        deadline = nil
        link?.invalidate()
        link = nil
    }

    private func cancel() {
        guard pending != nil else { return }
        pending = nil
        timer?.schedule(deadline: .distantFuture)
    }

    private func arm(_ time: Double) {
        let timer = self.timer ?? {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.fire() }
            }
            timer.activate()
            self.timer = timer
            return timer
        }()
        timer.schedule(deadline: Self.uptime(time), leeway: .microseconds(50))
    }

    /// Sleeps until the next blink or the synchronized output deadline. A blink's frame waits for a tick anyway,
    /// so this timer needn't be strict.
    private func armWake() {
        var time = deadline
        if !changing, let nextDraw { time = min(time ?? nextDraw, nextDraw) }
        guard let time else {
            wake?.schedule(deadline: .distantFuture)
            return
        }
        let wake = self.wake ?? {
            let wake = DispatchSource.makeTimerSource(queue: .main)
            wake.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.woke() }
            }
            wake.activate()
            self.wake = wake
            return wake
        }()
        wake.schedule(deadline: Self.uptime(time), leeway: .milliseconds(4))
    }

    private func woke() {
        let now = CACurrentMediaTime()
        if let deadline, deadline <= now + 0.0001 {
            // The view sets the gate's next deadline as it releases this one.
            self.deadline = nil
            release(max(now, deadline))
        }
        if !changing, let nextDraw, nextDraw <= now + 0.0001 {
            changing = true
            updateLink()
        }
        armWake()
    }

    /// Dispatch uptime and the media clock both count host time since boot.
    private static func uptime(_ time: Double) -> DispatchTime {
        DispatchTime(uptimeNanoseconds: UInt64(max(time, 0) * 1_000_000_000))
    }

    private func fire() {
        guard let pending else { return }
        let time = schedule.drawTime(for: pending, change: firstChange, output: lastOutput)
        // Output arrived after the timer fired and before this ran, so wait for it to pause.
        if time > CACurrentMediaTime() + 0.0001 { return arm(time) }
        due = time
        draw()
        due = nil
        // A frame that couldn't draw, such as with three already in flight, draws when one completes.
        self.pending = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        schedule.observe(target: link.targetTimestamp, duration: link.targetTimestamp - link.timestamp)
        target = link.targetTimestamp
        awaitingTick = false
        let draws = tickDraws
        tickDraws = false
        if let pending {
            let now = CACurrentMediaTime()
            if schedule.drawTime(for: pending, change: firstChange, output: lastOutput) <= now {
                // The main thread was busy past the draw time, so the frame draws now.
                fire()
            } else {
                // A paused link predicted the refresh. Place it on the display's actual cadence.
                let refresh = schedule.refresh(after: now, past: drawn)
                self.pending = refresh
                arm(schedule.drawTime(for: refresh, change: firstChange, output: lastOutput))
            }
        } else if changing || draws {
            // A fade draws at every tick, unless a waiting frame draws this refresh with it.
            redraw()
        }
        updateLink()
    }

    private func updateLink() {
        let output = pending != nil || awaitingTick
        guard output || changing || tickDraws else {
            link?.isPaused = true
            return
        }
        if link == nil {
            let tick = Tick(owner: self)
            #if os(macOS)
            link = view.displayLink(target: tick, selector: #selector(Tick.fire(_:)))
            #else
            link = view.window?.windowScene?.displayLink(target: tick, selector: #selector(Tick.fire(_:)))
            #endif
            link?.add(to: .main, forMode: .common)
            linkFollowsOutput = nil
        }
        guard let link else { return }
        if linkFollowsOutput != output {
            linkFollowsOutput = output
            // Output follows the display's own rate. An opacity fade looks smooth at 60 Hz, and
            // ProMotion would spend twice the frames.
            link.preferredFrameRateRange = output ? .default : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        }
        link.isPaused = false
    }
}

extension FramePacer {
    /// The refresh grid and the deadlines on it, as a value the pacer feeds with display link
    /// ticks and frame costs.
    struct Schedule {
        /// How long output must pause before its frame draws, so the pieces of one change share it.
        static let quiet = 0.001
        /// Room for the timer's wakeup and for the compositor to pick up a finished frame.
        static let slack = 0.001

        /// The latest refresh the display link reported.
        private(set) var refresh: Double?
        /// The measured time between refreshes. It averages over every refresh since `epoch`, so a
        /// paused link still predicts refreshes on the display's own cadence.
        private(set) var interval = 1.0 / 60
        private var epoch: Double?
        /// The slowest recent frame, from when it was due until its GPU work ended. It rises to a
        /// slower frame at once and settles back over about ten frames.
        private(set) var cost = 0.002

        /// How long before a refresh its frame must start. It never takes more than three quarters of a refresh.
        var margin: Double { min(cost + Self.slack, interval * 0.75) }

        /// Follows a display link tick. A new refresh rate or a beat off the measured cadence starts a
        /// new measurement.
        mutating func observe(target: Double, duration: Double) {
            if duration > 0, abs(duration - interval) > interval / 20 {
                interval = duration
                epoch = nil
            }
            if let epoch {
                let refreshes = ((target - epoch) / interval).rounded()
                if abs(target - epoch - refreshes * interval) >= interval / 4 {
                    self.epoch = target
                } else if refreshes >= 1 {
                    interval = (target - epoch) / refreshes
                }
            } else {
                epoch = target
            }
            refresh = target
        }

        /// The first refresh that a frame starting at `now` still makes and that comes after the
        /// refresh `drawn` already has a frame for. Until the display link reports a refresh, it's the earliest
        /// such time, so the view's first frames draw at once.
        func refresh(after now: Double, past drawn: Double?) -> Double {
            let earliest = max(now + margin, (drawn ?? -.infinity) + interval / 2)
            guard let refresh else { return earliest }
            return refresh + max(0, ((earliest - refresh) / interval).rounded(.down) + 1) * interval
        }

        /// When the frame for `refresh` draws, given its first change arrived at `change` and the latest output at
        /// `output`: once output pauses, but not before the change or the previous refresh's deadline, and not after
        /// its own. The frame's cost counts from here, so it never includes time before the change.
        func drawTime(for refresh: Double, change: Double, output: Double) -> Double {
            let deadline = refresh - margin
            return min(max(deadline - interval, change, output + Self.quiet), deadline)
        }

        /// Follows a frame's cost. A frame slower than a refresh couldn't make one at any margin.
        mutating func drew(cost sample: Double) {
            guard sample.isFinite, sample > 0 else { return }
            let sample = min(sample, interval)
            cost = sample > cost ? sample : cost + (sample - cost) / 8
        }
    }
}

/// A display link retains its target, so this forwards each tick without retaining the pacer.
@MainActor
private final class Tick: NSObject {
    weak var owner: FramePacer?

    init(owner: FramePacer) { self.owner = owner }

    @objc func fire(_ link: CADisplayLink) {
        guard let owner else { return link.invalidate() }
        owner.tick(link)
    }
}
