import QuartzCore
import Testing
@testable import Thrush
import ThrushCore

#if os(macOS)
@Test func motionAndOutputTickAtTheDisplaysRateAndAFadeAtSixtyHertz() throws {
    let view = TerminalMetalView(frame: .zero)
    let pacer = FramePacer(view: view)
    defer { pacer.stop() }
    // The rate the link ticks at, or nil while there's none.
    func rate() -> CAFrameRateRange? { pacer.link?.preferredFrameRateRange }
    let fade = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60), past = CACurrentMediaTime() - 1
    pacer.drew(next: past, moves: false)
    #expect(rate() == fade)
    pacer.drew(next: past, moves: true)
    #expect(rate() == .default)
    // With nothing to tick for, it lets its link go after a refresh, since a paused one still wakes the main thread.
    // A change at every refresh, as a window's resize makes, keeps the one link.
    pacer.drew(next: nil)
    let link = try #require(pacer.link)
    for _ in 1...3 {
        pacer.tick(link)
        pacer.frameChanged()
        pacer.drew(next: nil)
    }
    pacer.tick(link)
    #expect(pacer.link === link)
    pacer.tick(link)
    #expect(pacer.link == nil)
    // Output takes the display's rate until the refresh after it arrives, whatever the frame said.
    pacer.drew(next: past, moves: false)
    #expect(rate() == fade)
    pacer.outputChanged()
    #expect(rate() == .default)
}
#endif

@Test func outputDrawsOncePerRefreshAfterItsWritesPause() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 60
    // Before the link reports a refresh, a frame draws at once.
    #expect(schedule.drawTime(for: schedule.refresh(after: 50, past: nil), change: 50, output: 50) == 50)
    schedule.observe(target: 100, duration: interval)
    schedule.observe(target: 100 + interval, duration: interval)
    let next = 100 + 2 * interval, margin = schedule.margin, deadline = next - margin, output = 100 + interval + 0.002
    func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-9 } ?? false }

    // Output draws for the next refresh once its writes pause, but never past the deadline.
    #expect(near(schedule.refresh(after: output, past: nil), next))
    #expect(near(schedule.drawTime(for: next, change: output, output: output), output + FramePacer.Schedule.quiet))
    #expect(near(schedule.drawTime(for: next, change: output, output: deadline - 0.0001), deadline))
    // A frame for a grid its program hasn't answered waits for the answer until the deadline.
    #expect(near(schedule.drawTime(for: next, change: output, output: output, awaitsAnswer: true), deadline))
    // Output past the deadline waits for the following refresh.
    #expect(near(schedule.refresh(after: deadline + 0.0001, past: nil), next + interval))
    // So does output for a refresh that already has a frame, which draws no earlier than that
    // refresh's deadline, so it can't share it.
    #expect(near(schedule.refresh(after: output, past: next), next + interval))
    #expect(near(schedule.drawTime(for: next + interval, change: output, output: output), deadline))
}

@Test func scheduleKeepsTheDisplayCadenceWhileTheLinkPauses() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 120
    // Each tick's own duration jitters. The interval comes from the whole run, across a pause.
    for beat in [0, 1, 2, 50, 51] {
        schedule.observe(target: 5 + Double(beat) * interval, duration: interval * 1.01)
    }
    #expect(abs(schedule.interval - interval) < 1e-9)
    #expect(abs(schedule.refresh(after: 5 + 51 * interval, past: nil) - (5 + 52 * interval)) < 1e-9)
    // A new rate starts over.
    schedule.observe(target: 5 + 51 * interval + 1.0 / 60, duration: 1.0 / 60)
    #expect(abs(schedule.interval - 1.0 / 60) < 1e-9)
}

@Test func outputDeadlineFollowsTheSlowestRecentFrame() {
    var schedule = FramePacer.Schedule()
    schedule.drew(cost: 0.008)
    #expect(abs(schedule.margin - 0.008 - FramePacer.Schedule.slack) < 1e-9)
    for _ in 0..<16 { schedule.drew(cost: 0.001) }
    #expect(schedule.margin < 0.003)
    // A frame slower than a refresh couldn't make one, so the margin stops at three quarters of it.
    schedule.drew(cost: 0.5)
    #expect(abs(schedule.margin - 0.75 / 60) < 1e-9)
}

@Test func scrollFramesKeepTheMarginNearTheirOwnCost() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 60, work = 0.0015
    var drawn: Double?
    // A scroll event arrives just after each tick, and its frame draws at once for the coming refresh. Its cost
    // runs from its draw time until its GPU work ends, so it never takes in the margin before the event.
    for beat in 1...30 {
        let refresh = 100 + Double(beat) * interval, event = refresh - interval + 0.001
        schedule.observe(target: refresh, duration: interval)
        let next = schedule.refresh(after: event, past: drawn)
        let time = schedule.drawTime(for: next, change: event, output: 0)
        #expect(abs(next - refresh) < 1e-9 && time <= event)
        schedule.drew(cost: event + work - time)
        drawn = next
    }
    #expect(schedule.margin < work + FramePacer.Schedule.slack + 0.0001)
}
