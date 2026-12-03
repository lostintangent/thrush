import Testing
@testable import ThrushCore

/// A terminal whose first row names each update, and the gate it goes through, at explicit times in seconds.
private struct Gate {
    struct Output: Equatable {
        var text: String
        var receivedAt: Double?
    }

    var gate = SynchronizedOutputGate()
    var outputs: [Output] = []
    private var terminal = Terminal(size: .init(columns: 12, rows: 2))

    /// Writes `text` after `mode` at `time`. Each DECSET starts a new group, and a repeated one keeps the hold.
    mutating func send(_ text: String, _ receipt: Double?, _ mode: String = "", at time: Double) {
        _ = terminal.write((mode + escape + "1;1H" + escape + "K" + text).utf8)
        record(gate.submit(terminal.snapshot(), receivedAt: receipt, at: time))
    }

    mutating func release(at time: Double) { record(gate.release(at: time)) }

    mutating func setActive(_ active: Bool, at time: Double) { record(gate.setActive(active, at: time)) }

    private mutating func record(_ output: SynchronizedOutputGate.Output?) {
        guard let output else { return }
        outputs.append(Output(text: output.snapshot.rows[0].text, receivedAt: output.receivedAt))
    }
}

private let escape = "\u{1b}["
private let begin = escape + "?2026h", end = escape + "?2026l"

@Test func endOfSynchronizedOutputShowsTheClosingSnapshotAtOnce() {
    var g = Gate()
    g.send("ready", 0, at: 0)
    g.send("half", 1, begin, at: 0)
    g.send("newer", 2, at: 0.7)
    #expect(g.outputs == [.init(text: "ready", receivedAt: 0)])
    #expect(g.gate.deadline == 1)
    // The update keeps the receipt of the earliest bytes it holds.
    g.send("complete", 3, end, at: 0.8)
    #expect(g.outputs == [.init(text: "ready", receivedAt: 0), .init(text: "complete", receivedAt: 1)])
    #expect(g.gate.deadline == nil)
    g.release(at: 1)
    #expect(g.outputs.count == 2)
}

@Test func aHoldShowsAtItsFirstDeadlineAndLaterUpdatesInItsGroupPassThrough() {
    var g = Gate()
    g.send("first", 1, begin, at: 0)
    g.send("second", 2, begin, at: 0.999)
    #expect(g.gate.deadline == 1 && g.outputs.isEmpty)
    g.release(at: 0.9995)
    #expect(g.outputs.isEmpty)
    g.release(at: 1)
    #expect(g.outputs == [.init(text: "second", receivedAt: 1)])
    #expect(g.gate.deadline == nil)
    g.send("third", 3, at: 1)
    #expect(g.outputs.last == .init(text: "third", receivedAt: 3))
    g.send("new group", 4, begin, at: 1.25)
    #expect(g.outputs.count == 2 && g.gate.deadline == 2.25)
}

@Test func aResetForgetsTheHoldAndItsDeadline() {
    var g = Gate()
    g.send("a", 1, begin, at: 0)
    g.send("b", 2, begin, at: 0.5)
    g.gate.reset()
    #expect(g.gate.deadline == nil)
    g.send("c", 3, begin, at: 0.5)
    #expect(g.gate.deadline == 1.5)
    // A wake for the forgotten deadline shows nothing.
    g.release(at: 1)
    #expect(g.outputs.isEmpty)
    g.release(at: 1.5)
    #expect(g.outputs == [.init(text: "c", receivedAt: 3)])
}

@Test func anInactiveGateKeepsTheCompleteAndLatestHeldUpdates() {
    var g = Gate()
    g.setActive(false, at: 0)
    g.send("complete", nil, at: 0)
    g.send("partial", 1, begin, at: 0)
    #expect(g.gate.deadline == nil && g.outputs.isEmpty)
    g.setActive(true, at: 0.3)
    #expect(g.outputs == [.init(text: "complete", receivedAt: nil)])
    #expect(g.gate.deadline == 1)
    g.setActive(false, at: 0.3)
    #expect(g.gate.deadline == nil)
    g.send("latest", 2, at: 1.1)
    #expect(g.outputs.count == 1)
    g.setActive(true, at: 1.2)
    #expect(g.outputs.last == .init(text: "latest", receivedAt: 1))
    #expect(g.gate.deadline == nil)
}

@Test func anUpdatePastTheDeadlineShowsBeforeItsWake() {
    var g = Gate()
    g.send("held", 1, begin, at: 0)
    g.send("latest", 2, at: 2)
    #expect(g.outputs == [.init(text: "latest", receivedAt: 1)])
    g.release(at: 2)
    #expect(g.outputs.count == 1)
}

@Test func anOverdueHoldShowsBeforeARepeatedDECSETStartsANewOne() {
    var g = Gate()
    g.send("previous", 1, begin, at: 0)
    g.send("next", 2, begin, at: 1.25)
    #expect(g.outputs == [.init(text: "previous", receivedAt: 1)])
    #expect(g.gate.deadline == 2.25)
    g.release(at: 1.25)
    #expect(g.outputs.count == 1)
    g.release(at: 2.25)
    #expect(g.outputs.last == .init(text: "next", receivedAt: 2))
}
