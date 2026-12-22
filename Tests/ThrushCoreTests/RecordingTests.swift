import Testing
import ThrushCore
import ThrushFixtures

enum Delivery: String, CaseIterable, Sendable { case recorded, whole, singleByte }

@Test(arguments: Recording.names, Delivery.allCases)
func recordingPlaysBack(named name: String, delivery: Delivery) throws {
    let fixture = try Recording.load(named: name)
    try verifyRecording(fixture, delivery: delivery)
}

@Test(arguments: Delivery.allCases)
func handsetVimResumeRecording(delivery: Delivery) throws {
    let fixture = try Recording.load(named: "vim-resume", subdirectory: "recordings/phone")
    try #require(fixture.columns == 45 && fixture.rows == 18)
    try verifyRecording(fixture, delivery: delivery)
}

private func verifyRecording(_ fixture: Recording, delivery: Delivery) throws {
    var terminal = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
    var pending: [UInt8] = []
    var expectedReplies: [UInt8] = []

    func drain(_ context: String) {
        expectReply(terminal.write(pending), expectedReplies, context)
        pending.removeAll(keepingCapacity: true)
        expectedReplies.removeAll(keepingCapacity: true)
    }

    for event in fixture.events {
        // Host updates and semantic input observe all preceding bytes.
        if delivery == .whole, event.lifecycle != nil || event.palette != nil || event.resize != nil || event.hasSemanticInput {
            drain("replies before \(event.name)")
        }
        event.applyReady(to: &terminal)
        if let palette = event.palette { terminal.palette = palette }
        if let resize = event.resize {
            let before = terminal.snapshot()
            #expect(before.history.count == event.historyRowsBefore, "\(event.name)")
            if !before.isAlternate { #expect(before.history.count == event.normalHistoryRowsBefore, "\(event.name)") }
            terminal.resize(to: .init(columns: resize.columns, rows: resize.rows))
        }
        switch delivery {
        case .recorded:
            expectReply(terminal.write(event.bytes), event.reply, "\(event.name) reply")
        case .singleByte:
            var reply: [UInt8] = []
            for byte in event.bytes { reply += terminal.write(CollectionOfOne(byte)) }
            expectReply(reply, event.reply, "\(event.name) reply")
        case .whole:
            pending += event.bytes
            expectedReplies += event.reply
            if event.checkpoint != nil { drain("replies through \(event.name)") }
        }
        try event.verify(terminal)
        if let copy = event.copy {
            // The recorded end is exclusive, so one at a row's first column ends on the row above.
            let (row, column) = copy.end.column == 0 ? (copy.end.row - 1, terminal.size.columns - 1)
                                                      : (copy.end.row, copy.end.column - 1)
            let selection = Selection(anchor: .init(row: copy.start.row, column: copy.start.column),
                                      head: .init(row: row, column: column))
            #expect(terminal.snapshot().text(in: selection) == copy.text, "\(event.name)")
        }
    }
    if delivery == .whole { drain("replies through the last event") }
}

/// Shows both replies as escape sequences, such as `ESC[?1;2c`, rather than as byte arrays.
private func expectReply(_ reply: [UInt8], _ expected: [UInt8], _ context: String,
                         sourceLocation: SourceLocation = #_sourceLocation) {
    guard reply != expected else { return }
    Issue.record("\(context): expected \(Checkpoint.printable(expected)), got \(Checkpoint.printable(reply))",
                 sourceLocation: sourceLocation)
}
