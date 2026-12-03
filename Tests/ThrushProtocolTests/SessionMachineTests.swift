import Testing
import ThrushCore
import ThrushProtocol

private func size(_ columns: Int, _ rows: Int) -> Terminal.Size { .init(columns: columns, rows: rows) }

/// A session machine that answers each event with the actions it performed.
private struct Session {
    var machine = SessionMachine()

    /// A session whose first socket, attachment 1, reached a fresh shell at 80 by 24.
    static func live() -> Session {
        var session = Session()
        for event in [.show(reclaim: false), .opened(attachment: 1), .ready(attachment: 1, resumed: false)] as [SessionMachine.Event] {
            _ = session(event)
        }
        return session
    }

    mutating func callAsFunction(_ event: SessionMachine.Event) -> [SessionMachine.Action] {
        var actions: [SessionMachine.Action] = []
        machine.handle(event) { actions.append($0) }
        return actions
    }
}

struct SessionMachineTests {
    @Test func holdsTypeAheadForTheFirstShell() {
        var session = Session()
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 1, size(80, 24)), .state(.connecting)])
        #expect(session(.input(count: 1, typed: true)) == [.hold])
        #expect(session(.input(count: 3, typed: false)) == [.drop])
        #expect(session(.opened(attachment: 1)) == [])
        #expect(session(.ready(attachment: 1, resumed: false)) == [.reset(size(80, 24)), .report, .release, .state(.live)])
        #expect(session(.input(count: 3, typed: false)) == [.send])
    }

    @Test func resizesTheTerminalAtTheServersAnswer() {
        var session = Session()
        _ = session(.show(reclaim: false))
        #expect(session(.fit(size(100, 30))) == [])
        #expect(session(.ready(attachment: 1, resumed: false))
            == [.reset(size(80, 24)), .sendResize(size(100, 30)), .report, .state(.live)])
        #expect(session(.fit(size(100, 30))) == [])
        #expect(session(.answer(attachment: 1, size(100, 30))) == [.resizeTerminal(size(100, 30))])
        #expect(session(.fit(size(5000, 40))) == [.sendResize(size(2048, 40))])
        #expect(session(.answer(attachment: 1, size(5000, 40))) == [.resizeTerminal(size(2048, 40))])
    }

    @Test func asksForASizeThatChangedWithoutASocketInTheNextURL() {
        var session = Session.live()
        _ = session(.dropped(attachment: 1, code: 1006))
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.retry(attachment: 2)) == [.connect(attachment: 3, size(90, 30)), .state(.connecting)])
        #expect(session(.ready(attachment: 3, resumed: false)) == [.startNewShell(size(90, 30)), .report, .state(.live)])
    }

    @Test func retriesWithBackoffAndResumesAtTheSizeItAskedFor() {
        var session = Session.live()
        #expect(session(.dropped(attachment: 1, code: 1006)) == [.wait(milliseconds: 250, attachment: 2), .state(.waiting)])
        #expect(session(.retry(attachment: 2)) == [.connect(attachment: 3, size(80, 24)), .state(.connecting)])
        #expect(session(.dropped(attachment: 3, code: 1006)) == [.wait(milliseconds: 500, attachment: 4), .state(.waiting)])
        #expect(session(.retry(attachment: 4)) == [.connect(attachment: 5, size(80, 24)), .state(.connecting)])
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.ready(attachment: 5, resumed: true)) == [.state(.resuming)])
        #expect(session(.binary(attachment: 5))
            == [.prepareReplay(size(80, 24)), .write, .sendResize(size(90, 30)), .report, .state(.live)])
        // A ready starts the backoff over.
        #expect(session(.dropped(attachment: 5, code: 1006)) == [.wait(milliseconds: 250, attachment: 6), .state(.waiting)])
    }

    @Test func waitsAtMostFourSecondsAndStartsOverWhenShownAgain() {
        var session = Session.live()
        var waits: [Int] = []
        for attachment in stride(from: 1, through: 11, by: 2) {
            for action in session(.dropped(attachment: attachment, code: 1006)) {
                if case .wait(let milliseconds, _) = action { waits.append(milliseconds) }
            }
            _ = session(.retry(attachment: attachment + 1))
        }
        #expect(waits == [250, 500, 1_000, 2_000, 4_000, 4_000])
        // A person who comes back doesn't wait out the delay from before they left.
        #expect(session(.dropped(attachment: 13, code: 1006)) == [.wait(milliseconds: 4_000, attachment: 14), .state(.waiting)])
        #expect(session(.hide) == [.state(.idle)])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 16, size(80, 24)), .state(.connecting)])
        #expect(session(.dropped(attachment: 16, code: 1006)) == [.wait(milliseconds: 250, attachment: 17), .state(.waiting)])
    }

    @Test func typingWhileWaitingConnectsAtOnce() {
        var session = Session.live()
        _ = session(.dropped(attachment: 1, code: 1006))
        #expect(session(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .state(.connecting)])
        #expect(session(.retry(attachment: 2)) == [])
        _ = session(.ready(attachment: 3, resumed: true))
        #expect(session(.binary(attachment: 3))
            == [.prepareReplay(size(80, 24)), .write, .report, .release, .state(.live)])
    }

    @Test func catchesUpALiveSocketAtTheSizeItHas() {
        var session = Session.live()
        #expect(session(.ready(attachment: 1, resumed: true)) == [])
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.binary(attachment: 1)) == [.prepareReplay(size(80, 24)), .write, .sendResize(size(90, 30))])
        #expect(session(.binary(attachment: 1)) == [.write])

        // A catch-up the socket dropped before doesn't hold back the next socket's fits.
        var dropped = Session.live()
        _ = dropped(.ready(attachment: 1, resumed: true))
        _ = dropped(.dropped(attachment: 1, code: 1006))
        _ = dropped(.retry(attachment: 2))
        _ = dropped(.ready(attachment: 3, resumed: true))
        #expect(dropped(.binary(attachment: 3)) == [.prepareReplay(size(80, 24)), .write, .report, .state(.live)])
        #expect(dropped(.fit(size(90, 30))) == [.sendResize(size(90, 30))])
    }

    @Test func staysDisplacedUntilAPersonReclaims() {
        var session = Session.live()
        #expect(session(.dropped(attachment: 1, code: 4000)) == [.state(.displaced)])
        #expect(session(.hide) == [])
        #expect(session(.show(reclaim: false)) == [])
        #expect(session(.input(count: 3, typed: false)) == [.drop])
        #expect(session(.show(reclaim: true)) == [.connect(attachment: 3, size(80, 24)), .state(.connecting)])

        var typing = Session.live()
        _ = typing(.dropped(attachment: 1, code: 4000))
        #expect(typing(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .state(.connecting)])
        // Keys held for a shell another client takes are dropped with it.
        #expect(typing(.dropped(attachment: 3, code: 4000)) == [.discard, .state(.displaced)])
    }

    @Test func startsANewShellWhenTheServerReplacedOne() {
        var session = Session.live()
        _ = session(.dropped(attachment: 1, code: 1006))
        _ = session(.input(count: 1, typed: true))
        #expect(session(.ready(attachment: 3, resumed: false)) == [.discard, .startNewShell(size(80, 24)), .report, .state(.live)])
    }

    @Test func holdsAtMost256InputsAnd64KiB() {
        var session = Session()
        _ = session(.show(reclaim: false))
        for _ in 0..<256 { #expect(session(.input(count: 1, typed: true)) == [.hold]) }
        #expect(session(.input(count: 1, typed: true)) == [.drop])

        var large = Session()
        _ = large(.show(reclaim: false))
        #expect(large(.input(count: 65_536, typed: true)) == [.hold])
        #expect(large(.input(count: 1, typed: true)) == [.drop])
    }

    @Test func dropsHeldInputWhenHidden() {
        var session = Session()
        _ = session(.show(reclaim: false))
        _ = session(.input(count: 1, typed: true))
        #expect(session(.hide) == [.disconnect, .discard, .state(.idle)])
        _ = session(.show(reclaim: false))
        #expect(session(.ready(attachment: 3, resumed: false)) == [.reset(size(80, 24)), .report, .state(.live)])
    }

    @Test func closeEndsTheShellFromEveryState() {
        var idle = Session()
        #expect(idle(.close) == [.exitShell(attachment: 1, size(80, 24)), .state(.closing)])
        #expect(idle(.input(count: 1, typed: true)) == [.drop])
        #expect(idle(.opened(attachment: 1)) == [.sendExit, .disconnect, .state(.closed)])

        var connecting = Session()
        _ = connecting(.show(reclaim: false))
        _ = connecting(.input(count: 1, typed: true))
        #expect(connecting(.close) == [.discard, .state(.closing)])
        #expect(connecting(.dropped(attachment: 1, code: 1006)) == [.state(.closed)])

        var opened = Session()
        _ = opened(.show(reclaim: false))
        _ = opened(.opened(attachment: 1))
        #expect(opened(.close) == [.sendExit, .disconnect, .state(.closed)])

        var live = Session.live()
        #expect(live(.close) == [.sendExit, .disconnect, .state(.closed)])
        #expect(live(.close) == [])

        var waiting = Session.live()
        _ = waiting(.dropped(attachment: 1, code: 1006))
        #expect(waiting(.close) == [.exitShell(attachment: 3, size(80, 24)), .state(.closing)])

        var displaced = Session.live()
        _ = displaced(.dropped(attachment: 1, code: 4000))
        #expect(displaced(.close) == [.exitShell(attachment: 3, size(80, 24)), .state(.closing)])
    }

    @Test func keepsTheFinalScreenAfterExit() {
        var session = Session.live()
        #expect(session(.exit(attachment: 1)) == [.disconnect, .state(.closed)])
        #expect(session(.show(reclaim: true)) == [])
        #expect(session(.input(count: 1, typed: true)) == [.drop])
    }

    @Test func ignoresASocketItLetGoOf() {
        var session = Session.live()
        #expect(session(.hide) == [.disconnect, .state(.idle)])
        #expect(session(.binary(attachment: 1)) == [])
        #expect(session(.dropped(attachment: 1, code: 1000)) == [])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .state(.connecting)])
        // Output before the server says which shell it is breaks the protocol.
        #expect(session(.binary(attachment: 3)) == [.disconnect, .state(.idle)])
    }

    @Test func restsWithoutRetryingWhenTheServerBreaksTheProtocol() {
        var session = Session.live()
        #expect(session(.malformed(attachment: 1)) == [.disconnect, .state(.idle)])
        #expect(session(.retry(attachment: 2)) == [])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .state(.connecting)])
    }
}
