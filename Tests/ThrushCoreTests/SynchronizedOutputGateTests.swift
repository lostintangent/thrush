import Testing
@testable import ThrushCore

/// A terminal whose first row names each update, and the gate it goes through, at explicit times in seconds.
private struct Gate {
    var gate = SynchronizedOutputGate()
    var outputs: [String] = []
    private var terminal = Terminal(size: .init(columns: 12, rows: 2))

    /// Writes `text` after `mode` at `time`. Each DECSET starts a new group, and a repeated one keeps the hold.
    mutating func send(_ text: String, _ mode: String = "", at time: Double) {
        _ = terminal.write((mode + escape + "1;1H" + escape + "K" + text).utf8)
        record(gate.submit(terminal.snapshot(), at: time))
    }

    mutating func release(at time: Double) { record(gate.release(at: time)) }

    mutating func setActive(_ active: Bool, at time: Double) { record(gate.setActive(active, at: time)) }

    mutating func handOver(at time: Double, endingHold: Bool) {
        record(gate.handOver(at: time, endingHold: endingHold))
    }

    private mutating func record(_ output: Terminal?) {
        guard let output else { return }
        outputs.append(output.rows[0].text)
    }
}

private let escape = "\u{1b}["
private let begin = escape + "?2026h", end = escape + "?2026l"

@Test func endOfSynchronizedOutputShowsTheClosingOutputAtOnce() {
    var g = Gate()
    g.send("ready", at: 0)
    g.send("half", begin, at: 0)
    g.send("newer", at: 0.7)
    #expect(g.outputs == ["ready"])
    #expect(g.gate.deadline == 1)
    g.send("complete", end, at: 0.8)
    #expect(g.outputs == ["ready", "complete"])
    #expect(g.gate.deadline == nil)
    g.release(at: 1)
    #expect(g.outputs.count == 2)
}

@Test func aHoldShowsAtItsFirstDeadlineAndLaterUpdatesInItsGroupPassThrough() {
    var g = Gate()
    g.send("first", begin, at: 0)
    g.send("second", begin, at: 0.999)
    #expect(g.gate.deadline == 1 && g.outputs.isEmpty)
    g.release(at: 0.9995)
    #expect(g.outputs.isEmpty)
    g.release(at: 1)
    #expect(g.outputs == ["second"])
    #expect(g.gate.deadline == nil)
    g.send("third", at: 1)
    #expect(g.outputs.last == "third")
    g.send("new group", begin, at: 1.25)
    #expect(g.outputs.count == 2 && g.gate.deadline == 2.25)
}

@Test func aResetForgetsTheHoldAndItsDeadline() {
    var g = Gate()
    g.send("a", begin, at: 0)
    g.send("b", begin, at: 0.5)
    g.gate.reset()
    #expect(g.gate.deadline == nil)
    g.send("c", begin, at: 0.5)
    #expect(g.gate.deadline == 1.5)
    // A wake for the forgotten deadline shows nothing.
    g.release(at: 1)
    #expect(g.outputs.isEmpty)
    g.release(at: 1.5)
    #expect(g.outputs == ["c"])
}

@Test func anInactiveGateKeepsTheCompleteAndLatestHeldUpdates() {
    var g = Gate()
    g.setActive(false, at: 0)
    g.send("complete", at: 0)
    g.send("partial", begin, at: 0)
    #expect(g.gate.deadline == nil && g.outputs.isEmpty)
    g.setActive(true, at: 0.3)
    #expect(g.outputs == ["complete"])
    #expect(g.gate.deadline == 1)
    g.setActive(false, at: 0.3)
    #expect(g.gate.deadline == nil)
    g.send("latest", at: 1.1)
    #expect(g.outputs.count == 1)
    g.setActive(true, at: 1.2)
    #expect(g.outputs.last == "latest")
    #expect(g.gate.deadline == nil)
}

@Test func anInactiveGateHandsOverWhatItKeptAndStaysInactive() {
    var g = Gate()
    g.setActive(false, at: 0)
    g.send("complete", at: 0)
    g.send("partial", begin, at: 0)
    g.handOver(at: 0.3, endingHold: false)
    #expect(g.outputs == ["complete"])
    g.handOver(at: 0.3, endingHold: false)
    #expect(g.outputs.count == 1)
    // A view with nothing to show takes the held update too, which ends its hold.
    g.handOver(at: 0.3, endingHold: true)
    #expect(g.outputs.last == "partial")
    g.send("later", at: 0.4)
    #expect(g.outputs.count == 2 && g.gate.deadline == nil)
    g.setActive(true, at: 0.5)
    #expect(g.outputs.last == "later")
}

@Test func anUpdatePastTheDeadlineShowsBeforeItsWake() {
    var g = Gate()
    g.send("held", begin, at: 0)
    g.send("latest", at: 2)
    #expect(g.outputs == ["latest"])
    g.release(at: 2)
    #expect(g.outputs.count == 1)
}

@Test func anOverdueHoldShowsBeforeARepeatedDECSETStartsANewOne() {
    var g = Gate()
    g.send("previous", begin, at: 0)
    g.send("next", begin, at: 1.25)
    #expect(g.outputs == ["previous"])
    #expect(g.gate.deadline == 2.25)
    g.release(at: 1.25)
    #expect(g.outputs.count == 1)
    g.release(at: 2.25)
    #expect(g.outputs.last == "next")
}
