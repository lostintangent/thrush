import Testing
import ThrushCore
import ThrushProtocol

private func size(_ columns: Int, _ rows: Int) -> Terminal.Size { .init(columns: columns, rows: rows) }

/// A session state that answers each event with the actions it performed.
private struct Session {
    var state = SessionState()

    /// A session whose first socket, attachment 1, reached a fresh shell at 80 by 24.
    static func connected() -> Session {
        var session = Session()
        for event in [.show(reclaim: false), .opened(attachment: 1), .ready(attachment: 1, resumed: false)] as [SessionState.Event] {
            _ = session(event)
        }
        return session
    }

    mutating func callAsFunction(_ event: SessionState.Event) -> [SessionState.Action] {
        var actions: [SessionState.Action] = []
        state.handle(event) { actions.append($0) }
        return actions
    }
}

struct SessionStateTests {
    @Test func holdsTypeAheadForTheFirstShell() {
        var session = Session()
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 1, size(80, 24)), .status(.connecting)])
        #expect(session(.input(count: 1, typed: true)) == [.hold])
        #expect(session(.input(count: 3, typed: false)) == [.drop])
        #expect(session(.opened(attachment: 1)) == [])
        #expect(session(.ready(attachment: 1, resumed: false)) == [.reset(size(80, 24)), .report, .release, .status(.connected)])
        #expect(session(.input(count: 3, typed: false)) == [.send])
    }

    @Test func resizesTheTerminalAtTheServersAnswer() {
        var session = Session()
        _ = session(.show(reclaim: false))
        #expect(session(.fit(size(100, 30))) == [])
        #expect(session(.ready(attachment: 1, resumed: false))
            == [.reset(size(80, 24)), .sendResize(size(100, 30)), .report, .status(.connected)])
        #expect(session(.fit(size(100, 30))) == [])
        #expect(session(.answer(attachment: 1, size(100, 30))) == [.resizeTerminal(size(100, 30))])
        #expect(session(.fit(size(5000, 40))) == [.sendResize(size(2048, 40))])
        #expect(session(.answer(attachment: 1, size(5000, 40))) == [.resizeTerminal(size(2048, 40))])
    }

    @Test func asksForASizeThatChangedWithoutASocketInTheNextURL() {
        var session = Session.connected()
        _ = session(.dropped(attachment: 1, code: 1006))
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.retry(attachment: 2)) == [.connect(attachment: 3, size(90, 30)), .status(.connecting)])
        #expect(session(.ready(attachment: 3, resumed: false)) == [.startNewShell(size(90, 30)), .report, .status(.connected)])
    }

    @Test func retriesWithBackoffAndResumesAtTheSizeItAskedFor() {
        var session = Session.connected()
        #expect(session(.dropped(attachment: 1, code: 1006)) == [.wait(milliseconds: 250, attachment: 2), .status(.waiting)])
        #expect(session(.retry(attachment: 2)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])
        #expect(session(.dropped(attachment: 3, code: 1006)) == [.wait(milliseconds: 500, attachment: 4), .status(.waiting)])
        #expect(session(.retry(attachment: 4)) == [.connect(attachment: 5, size(80, 24)), .status(.connecting)])
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.ready(attachment: 5, resumed: true)) == [.status(.resuming)])
        #expect(session(.binary(attachment: 5))
            == [.prepareReplay(size(80, 24)), .write, .sendResize(size(90, 30)), .report, .status(.connected)])
        // A ready starts the backoff over.
        #expect(session(.dropped(attachment: 5, code: 1006)) == [.wait(milliseconds: 250, attachment: 6), .status(.waiting)])
    }

    @Test func waitsAtMostFourSecondsAndStartsOverWhenShownAgain() {
        var session = Session.connected()
        var waits: [Int] = []
        for attachment in stride(from: 1, through: 11, by: 2) {
            for action in session(.dropped(attachment: attachment, code: 1006)) {
                if case .wait(let milliseconds, _) = action { waits.append(milliseconds) }
            }
            _ = session(.retry(attachment: attachment + 1))
        }
        #expect(waits == [250, 500, 1_000, 2_000, 4_000, 4_000])
        // A person who comes back doesn't wait out the delay from before they left.
        #expect(session(.dropped(attachment: 13, code: 1006)) == [.wait(milliseconds: 4_000, attachment: 14), .status(.waiting)])
        #expect(session(.hide) == [.status(.idle)])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 16, size(80, 24)), .status(.connecting)])
        #expect(session(.dropped(attachment: 16, code: 1006)) == [.wait(milliseconds: 250, attachment: 17), .status(.waiting)])
    }

    @Test func typingWhileWaitingConnectsAtOnce() {
        var session = Session.connected()
        _ = session(.dropped(attachment: 1, code: 1006))
        #expect(session(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .status(.connecting)])
        #expect(session(.retry(attachment: 2)) == [])
        _ = session(.ready(attachment: 3, resumed: true))
        #expect(session(.binary(attachment: 3))
            == [.prepareReplay(size(80, 24)), .write, .report, .release, .status(.connected)])
    }

    @Test func catchesUpAConnectedSocketAtTheSizeItHas() {
        var session = Session.connected()
        #expect(session(.ready(attachment: 1, resumed: true)) == [])
        #expect(session(.fit(size(90, 30))) == [])
        #expect(session(.binary(attachment: 1)) == [.prepareReplay(size(80, 24)), .write, .sendResize(size(90, 30))])
        #expect(session(.binary(attachment: 1)) == [.write])

        // A catch-up the socket dropped before doesn't hold back the next socket's fits.
        var dropped = Session.connected()
        _ = dropped(.ready(attachment: 1, resumed: true))
        _ = dropped(.dropped(attachment: 1, code: 1006))
        #expect(!dropped.state.catchingUp)
        _ = dropped(.retry(attachment: 2))
        _ = dropped(.ready(attachment: 3, resumed: true))
        #expect(dropped(.binary(attachment: 3)) == [.prepareReplay(size(80, 24)), .write, .report, .status(.connected)])
        #expect(dropped(.fit(size(90, 30))) == [.sendResize(size(90, 30))])

        // Nor does a catch-up the session let go of when the server broke the protocol.
        var parked = Session.connected()
        _ = parked(.ready(attachment: 1, resumed: true))
        #expect(parked.state.catchingUp)
        #expect(parked(.malformed(attachment: 1)) == [.disconnect, .status(.idle)])
        #expect(!parked.state.catchingUp)
    }

    @Test func staysDisplacedUntilAPersonReclaims() {
        var session = Session.connected()
        #expect(session(.dropped(attachment: 1, code: 4000)) == [.status(.displaced)])
        #expect(session(.hide) == [])
        #expect(session(.show(reclaim: false)) == [])
        #expect(session(.input(count: 3, typed: false)) == [.drop])
        #expect(session(.show(reclaim: true)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])

        var typing = Session.connected()
        _ = typing(.dropped(attachment: 1, code: 4000))
        #expect(typing(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .status(.connecting)])
        // Keys held for a shell another client takes are dropped with it.
        #expect(typing(.dropped(attachment: 3, code: 4000)) == [.discard, .status(.displaced)])
    }

    @Test func reportsAFullServerWhileItKeepsTrying() {
        var session = Session()
        _ = session(.show(reclaim: false))
        #expect(session(.dropped(attachment: 1, code: 4001)) == [.wait(milliseconds: 250, attachment: 2), .status(.waiting, full: true)])
        #expect(session(.retry(attachment: 2)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting, full: true)])
        #expect(session(.dropped(attachment: 3, code: 4001)) == [.wait(milliseconds: 500, attachment: 4), .status(.waiting, full: true)])
        _ = session(.retry(attachment: 4))
        #expect(session(.ready(attachment: 5, resumed: false)) == [.reset(size(80, 24)), .report, .status(.connected)])

        // Any other drop means the server isn't known to be full anymore.
        var dropped = Session()
        _ = dropped(.show(reclaim: false))
        _ = dropped(.dropped(attachment: 1, code: 4001))
        _ = dropped(.retry(attachment: 2))
        #expect(dropped(.dropped(attachment: 3, code: 1006)) == [.wait(milliseconds: 500, attachment: 4), .status(.waiting)])
    }

    @Test func startsANewShellWhenTheServerReplacedOne() {
        var session = Session.connected()
        _ = session(.dropped(attachment: 1, code: 1006))
        _ = session(.input(count: 1, typed: true))
        #expect(session(.ready(attachment: 3, resumed: false)) == [.discard, .startNewShell(size(80, 24)), .report, .status(.connected)])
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
        #expect(session(.hide) == [.disconnect, .discard, .status(.idle)])
        _ = session(.show(reclaim: false))
        #expect(session(.ready(attachment: 3, resumed: false)) == [.reset(size(80, 24)), .report, .status(.connected)])
    }

    @Test func closeEndsTheShellFromEveryStatus() {
        var idle = Session()
        #expect(idle(.close(canReattach: true)) == [.connect(attachment: 1, size(80, 24)), .status(.closing)])
        #expect(idle(.input(count: 1, typed: true)) == [.drop])
        #expect(idle(.opened(attachment: 1)) == [.sendExit, .disconnect, .status(.closed)])

        var connecting = Session()
        _ = connecting(.show(reclaim: false))
        _ = connecting(.input(count: 1, typed: true))
        #expect(connecting(.close(canReattach: true)) == [.discard, .status(.closing)])
        #expect(connecting(.dropped(attachment: 1, code: 1006)) == [.status(.closed)])

        var opened = Session()
        _ = opened(.show(reclaim: false))
        _ = opened(.opened(attachment: 1))
        #expect(opened(.close(canReattach: true)) == [.sendExit, .disconnect, .status(.closed)])

        var connected = Session.connected()
        #expect(connected(.close(canReattach: false)) == [.sendExit, .disconnect, .status(.closed)])
        #expect(connected(.close(canReattach: false)) == [])

        var waiting = Session.connected()
        _ = waiting(.dropped(attachment: 1, code: 1006))
        #expect(waiting(.close(canReattach: true)) == [.connect(attachment: 3, size(80, 24)), .status(.closing)])

        var displaced = Session.connected()
        _ = displaced(.dropped(attachment: 1, code: 4000))
        #expect(displaced(.close(canReattach: true)) == [.connect(attachment: 3, size(80, 24)), .status(.closing)])

        // A shell that ended with its socket, or an app's transport, has nothing to open again.
        var anonymous = Session.connected()
        _ = anonymous(.dropped(attachment: 1, code: 1006))
        #expect(anonymous(.close(canReattach: false)) == [.status(.closed)])
        #expect(anonymous(.retry(attachment: 2)) == [])
        var unopened = Session()
        #expect(unopened(.close(canReattach: false)) == [.status(.closed)])
    }

    @Test func keepsTheFinalScreenAfterExit() {
        var session = Session.connected()
        #expect(session(.exit(attachment: 1)) == [.disconnect, .status(.closed)])
        #expect(session(.show(reclaim: true)) == [])
        #expect(session(.input(count: 1, typed: true)) == [.drop])
    }

    @Test func ignoresASocketItLetGoOf() {
        var session = Session.connected()
        #expect(session(.hide) == [.disconnect, .status(.idle)])
        #expect(session(.binary(attachment: 1)) == [])
        #expect(session(.dropped(attachment: 1, code: 1000)) == [])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])
        // Output before the server says which shell it is breaks the protocol.
        #expect(session(.binary(attachment: 3)) == [.disconnect, .status(.idle)])
    }

    @Test func restsWithoutRetryingWhenTheServerBreaksTheProtocol() {
        var session = Session.connected()
        #expect(session(.malformed(attachment: 1)) == [.disconnect, .status(.idle)])
        #expect(session(.retry(attachment: 2)) == [])
        #expect(session(.show(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])

        // So does a fresh ready on a connected socket, or a second ready before the replay.
        var fresh = Session.connected()
        #expect(fresh(.ready(attachment: 1, resumed: false)) == [.disconnect, .status(.idle)])
        var twice = Session.connected()
        _ = twice(.ready(attachment: 1, resumed: true))
        #expect(twice(.ready(attachment: 1, resumed: true)) == [.disconnect, .status(.idle)])
    }
}
