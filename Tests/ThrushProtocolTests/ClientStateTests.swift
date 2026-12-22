import Testing
import ThrushCore
import ThrushProtocol

private func size(_ columns: Int, _ rows: Int) -> Terminal.Size { .init(columns: columns, rows: rows) }

/// A client state that answers each event with the actions it performed.
private struct Client {
    var state = ClientState()
    /// The timer the last one it scheduled hands back.
    var timer = 0

    /// A client whose first socket, attachment 1, reached a fresh shell at 80 by 24.
    static func connected() -> Client {
        var client = Client()
        for event in [.attach(reclaim: false), .opened(attachment: 1), .ready(attachment: 1, resumed: false)] as [ClientState.Event] {
            _ = client(event)
        }
        return client
    }

    mutating func callAsFunction(_ event: ClientState.Event) -> [ClientState.Action] {
        var actions: [ClientState.Action] = []
        state.handle(event) { actions.append($0) }
        for case .schedule(let timer, _) in actions { self.timer = timer }
        return actions
    }

    /// What a client sends as it gives its PTY a grid, then rests.
    func resize(_ size: Terminal.Size) -> [ClientState.Action] {
        [.sendResize(size), .schedule(timer: timer, milliseconds: 50)]
    }
}

struct ClientStateTests {
    @Test func holdsTypeAheadForTheFirstShell() {
        var client = Client()
        // A view takes keys as it shows, which can be before it attaches its client.
        #expect(client(.input(count: 1, typed: true)) == [.hold])
        #expect(client(.attach(reclaim: false)) == [.connect(attachment: 1, size(80, 24)), .status(.connecting)])
        #expect(client(.input(count: 1, typed: true)) == [.hold])
        #expect(client(.input(count: 3, typed: false)) == [.drop])
        #expect(client(.opened(attachment: 1)) == [])
        #expect(client(.ready(attachment: 1, resumed: false)) == [.reset(size(80, 24)), .report, .release, .status(.connected)])
        #expect(client(.input(count: 3, typed: false)) == [.send])
    }

    @Test func resizesTheTerminalAtTheServersAnswer() {
        var client = Client()
        _ = client(.attach(reclaim: false))
        #expect(client(.fit(size(100, 30))) == [])
        #expect(client(.ready(attachment: 1, resumed: false))
            == [.reset(size(80, 24)), .sendResize(size(100, 30)), .report, .status(.connected)])
        #expect(client(.fit(size(100, 30))) == [])
        #expect(client(.answer(attachment: 1, size(100, 30))) == [.resizeTerminal(size(100, 30))])
        #expect(client(.fit(size(5000, 40))) == [.sendResize(size(2048, 40))])
        #expect(client(.answer(attachment: 1, size(5000, 40))) == [.resizeTerminal(size(2048, 40))])
        #expect(client(.fit(size(1, 1))) == [.sendResize(size(2, 1))])
        #expect(client(.answer(attachment: 1, size(1, 1))) == [.resizeTerminal(size(2, 1))])
    }

    /// An app's PTY tells its program each grid straight from the client, so the client rests after each as a server
    /// does: for 50 ms and until the program writes, but 250 ms at most unless it's sure to draw, then sends only the
    /// newest that waited.
    @Test func restsAfterEachGridItsPTYTakes() {
        var client = Client(state: ClientState(paces: true))
        for event in [.attach(reclaim: false), .opened(attachment: 1), .ready(attachment: 1, resumed: false)] as [ClientState.Event] {
            _ = client(event)
        }
        #expect(client(.fit(size(90, 24))) == client.resize(size(90, 24)))
        let rest = client.timer
        #expect(client(.fit(size(100, 24))) == [])
        #expect(client(.fit(size(110, 24))) == [])
        #expect(client(.answer(attachment: 1, size(90, 24))) == [.resizeTerminal(size(90, 24))])
        #expect(client(.binary(attachment: 1)) == [.write()])
        #expect(client(.expire(timer: rest)) == client.resize(size(110, 24)))
        // A program that hasn't drawn for its grid yet holds the next one, until it writes or 250 ms pass.
        _ = client(.fit(size(120, 24)))
        #expect(client(.expire(timer: client.timer)) == [.schedule(timer: client.timer, milliseconds: 200)])
        let drawLimit = client.timer
        #expect(client(.binary(attachment: 1)) == [.write()] + client.resize(size(120, 24)))
        #expect(client(.expire(timer: drawLimit)) == [])
        _ = client(.fit(size(130, 24)))
        _ = client(.expire(timer: client.timer))
        #expect(client(.expire(timer: client.timer)) == client.resize(size(130, 24)))
        // A shell at a prompt it draws again whole holds the next until it draws, however long that takes.
        _ = client(.fit(size(140, 24)))
        _ = client(.expire(timer: client.timer, willDraw: true))
        #expect(client(.expire(timer: client.timer, willDraw: true)) == [])
        #expect(client(.binary(attachment: 1)) == [.write()] + client.resize(size(140, 24)))
        // Over a socket the server rests, so the client sends each grid at once.
        var socket = Client.connected()
        #expect(socket(.fit(size(90, 24))) == [.sendResize(size(90, 24))])
        #expect(socket(.fit(size(100, 24))) == [.sendResize(size(100, 24))])
    }

    @Test func asksForASizeThatChangedWithoutASocketInTheNextURL() {
        var client = Client.connected()
        _ = client(.dropped(attachment: 1, code: 1006))
        #expect(client(.fit(size(90, 30))) == [])
        #expect(client(.expire(timer: client.timer)) == [.connect(attachment: 3, size(90, 30)), .status(.connecting)])
        #expect(client(.ready(attachment: 3, resumed: false)) == [.startNewShell(size(90, 30)), .report, .status(.connected)])
    }

    @Test func retriesWithBackoffAndResumesAtTheSizeItAskedFor() {
        var client = Client.connected()
        #expect(client(.dropped(attachment: 1, code: 1006)) == [.schedule(timer: client.timer, milliseconds: 250), .status(.waiting)])
        #expect(client(.expire(timer: client.timer)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])
        #expect(client(.dropped(attachment: 3, code: 1006)) == [.schedule(timer: client.timer, milliseconds: 500), .status(.waiting)])
        #expect(client(.expire(timer: client.timer)) == [.connect(attachment: 5, size(80, 24)), .status(.connecting)])
        #expect(client(.fit(size(90, 30))) == [])
        #expect(client(.ready(attachment: 5, resumed: true)) == [.status(.resuming)])
        #expect(client(.binary(attachment: 5))
            == [.write(replayAt: size(80, 24)), .sendResize(size(90, 30)), .report, .status(.connected)])
        // A ready starts the backoff over.
        #expect(client(.dropped(attachment: 5, code: 1006)) == [.schedule(timer: client.timer, milliseconds: 250), .status(.waiting)])
    }

    @Test func waitsAtMostFourSecondsAndStartsOverWhenShownAgain() {
        var client = Client.connected()
        var waits: [Int] = []
        for attachment in stride(from: 1, through: 11, by: 2) {
            for action in client(.dropped(attachment: attachment, code: 1006)) {
                if case .schedule(_, let milliseconds) = action { waits.append(milliseconds) }
            }
            _ = client(.expire(timer: client.timer))
        }
        #expect(waits == [250, 500, 1_000, 2_000, 4_000, 4_000])
        // A person who comes back doesn't wait out the delay from before they left.
        #expect(client(.dropped(attachment: 13, code: 1006)) == [.schedule(timer: client.timer, milliseconds: 4_000), .status(.waiting)])
        #expect(client(.detach) == [.status(.idle)])
        #expect(client(.attach(reclaim: false)) == [.connect(attachment: 16, size(80, 24)), .status(.connecting)])
        #expect(client(.dropped(attachment: 16, code: 1006)) == [.schedule(timer: client.timer, milliseconds: 250), .status(.waiting)])
    }

    @Test func typingWhileWaitingConnectsAtOnce() {
        var client = Client.connected()
        _ = client(.dropped(attachment: 1, code: 1006))
        #expect(client(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .status(.connecting)])
        #expect(client(.expire(timer: client.timer)) == [])
        _ = client(.ready(attachment: 3, resumed: true))
        #expect(client(.binary(attachment: 3))
            == [.write(replayAt: size(80, 24)), .report, .release, .status(.connected)])
    }

    @Test func catchesUpAConnectedSocketAtTheSizeItHas() {
        var client = Client.connected()
        #expect(client(.ready(attachment: 1, resumed: true)) == [])
        #expect(client(.fit(size(90, 30))) == [])
        #expect(client(.binary(attachment: 1)) == [.write(replayAt: size(80, 24)), .sendResize(size(90, 30))])
        #expect(client(.binary(attachment: 1)) == [.write()])

        // A catch-up the socket dropped before doesn't hold back the next socket's fits.
        var dropped = Client.connected()
        _ = dropped(.ready(attachment: 1, resumed: true))
        _ = dropped(.dropped(attachment: 1, code: 1006))
        #expect(!dropped.state.catchingUp)
        _ = dropped(.expire(timer: dropped.timer))
        _ = dropped(.ready(attachment: 3, resumed: true))
        #expect(dropped(.binary(attachment: 3)) == [.write(replayAt: size(80, 24)), .report, .status(.connected)])
        #expect(dropped(.fit(size(90, 30))) == [.sendResize(size(90, 30))])

        // Nor does a catch-up the client let go of when the server broke the protocol.
        var parked = Client.connected()
        _ = parked(.ready(attachment: 1, resumed: true))
        #expect(parked.state.catchingUp)
        #expect(parked(.malformed(attachment: 1)) == [.disconnect, .status(.idle)])
        #expect(!parked.state.catchingUp)
    }

    @Test func staysDisplacedUntilAPersonReclaims() {
        var client = Client.connected()
        #expect(client(.dropped(attachment: 1, code: 4000)) == [.status(.displaced)])
        #expect(client(.detach) == [])
        #expect(client(.attach(reclaim: false)) == [])
        #expect(client(.input(count: 3, typed: false)) == [.drop])
        #expect(client(.attach(reclaim: true)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])

        var typing = Client.connected()
        _ = typing(.dropped(attachment: 1, code: 4000))
        #expect(typing(.input(count: 1, typed: true)) == [.hold, .connect(attachment: 3, size(80, 24)), .status(.connecting)])
        // Keys held for a shell another client takes are dropped with it.
        #expect(typing(.dropped(attachment: 3, code: 4000)) == [.discard, .status(.displaced)])
    }

    @Test func reportsAFullServerWhileItKeepsTrying() {
        var client = Client()
        _ = client(.attach(reclaim: false))
        #expect(client(.dropped(attachment: 1, code: 4001)) == [.schedule(timer: client.timer, milliseconds: 250), .status(.waiting, full: true)])
        #expect(client(.expire(timer: client.timer)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting, full: true)])
        #expect(client(.dropped(attachment: 3, code: 4001)) == [.schedule(timer: client.timer, milliseconds: 500), .status(.waiting, full: true)])
        _ = client(.expire(timer: client.timer))
        #expect(client(.ready(attachment: 5, resumed: false)) == [.reset(size(80, 24)), .report, .status(.connected)])

        // Any other drop means the server isn't known to be full anymore.
        var dropped = Client()
        _ = dropped(.attach(reclaim: false))
        _ = dropped(.dropped(attachment: 1, code: 4001))
        _ = dropped(.expire(timer: dropped.timer))
        #expect(dropped(.dropped(attachment: 3, code: 1006)) == [.schedule(timer: dropped.timer, milliseconds: 500), .status(.waiting)])
    }

    @Test func startsANewShellWhenTheServerReplacedOne() {
        var client = Client.connected()
        _ = client(.dropped(attachment: 1, code: 1006))
        _ = client(.input(count: 1, typed: true))
        #expect(client(.ready(attachment: 3, resumed: false)) == [.discard, .startNewShell(size(80, 24)), .report, .status(.connected)])
    }

    @Test func holdsAtMost256InputsAnd64KiB() {
        var client = Client()
        _ = client(.attach(reclaim: false))
        for _ in 0..<256 { #expect(client(.input(count: 1, typed: true)) == [.hold]) }
        #expect(client(.input(count: 1, typed: true)) == [.drop])

        var large = Client()
        _ = large(.attach(reclaim: false))
        #expect(large(.input(count: 65_536, typed: true)) == [.hold])
        #expect(large(.input(count: 1, typed: true)) == [.drop])
    }

    @Test func dropsHeldInputWhenHidden() {
        var client = Client()
        _ = client(.attach(reclaim: false))
        _ = client(.input(count: 1, typed: true))
        #expect(client(.detach) == [.disconnect, .discard, .status(.idle)])
        _ = client(.attach(reclaim: false))
        #expect(client(.ready(attachment: 3, resumed: false)) == [.reset(size(80, 24)), .report, .status(.connected)])

        // A view that goes before it attaches its client lets go of the keys it took, so a later view's shell never
        // gets them.
        var unopened = Client()
        _ = unopened(.input(count: 1, typed: true))
        #expect(unopened(.detach) == [.discard])
        _ = unopened(.attach(reclaim: false))
        #expect(unopened(.ready(attachment: 2, resumed: false)) == [.reset(size(80, 24)), .report, .status(.connected)])
    }

    @Test func closeEndsTheShellFromEveryStatus() {
        var idle = Client()
        #expect(idle(.close(canReattach: true)) == [.connect(attachment: 1, size(80, 24)), .status(.closing)])
        #expect(idle(.input(count: 1, typed: true)) == [.drop])
        #expect(idle(.opened(attachment: 1)) == [.sendExit, .disconnect, .status(.closed)])

        var connecting = Client()
        _ = connecting(.attach(reclaim: false))
        _ = connecting(.input(count: 1, typed: true))
        #expect(connecting(.close(canReattach: true)) == [.discard, .status(.closing)])
        #expect(connecting(.dropped(attachment: 1, code: 1006)) == [.status(.closed)])

        var opened = Client()
        _ = opened(.attach(reclaim: false))
        _ = opened(.opened(attachment: 1))
        #expect(opened(.close(canReattach: true)) == [.sendExit, .disconnect, .status(.closed)])

        var connected = Client.connected()
        #expect(connected(.close(canReattach: false)) == [.sendExit, .disconnect, .status(.closed)])
        #expect(connected(.close(canReattach: false)) == [])

        var waiting = Client.connected()
        _ = waiting(.dropped(attachment: 1, code: 1006))
        #expect(waiting(.close(canReattach: true)) == [.connect(attachment: 3, size(80, 24)), .status(.closing)])

        var displaced = Client.connected()
        _ = displaced(.dropped(attachment: 1, code: 4000))
        #expect(displaced(.close(canReattach: true)) == [.connect(attachment: 3, size(80, 24)), .status(.closing)])

        // A shell that ended with its socket, or an app's PTY, has nothing to open again.
        var anonymous = Client.connected()
        _ = anonymous(.dropped(attachment: 1, code: 1006))
        #expect(anonymous(.close(canReattach: false)) == [.status(.closed)])
        #expect(anonymous(.expire(timer: anonymous.timer)) == [])
        var unopened = Client()
        #expect(unopened(.close(canReattach: false)) == [.status(.closed)])
    }

    @Test func keepsTheFinalScreenAfterExit() {
        var client = Client.connected()
        #expect(client(.exit(attachment: 1)) == [.disconnect, .status(.closed)])
        #expect(client(.attach(reclaim: true)) == [])
        #expect(client(.input(count: 1, typed: true)) == [.drop])
    }

    @Test func ignoresASocketItLetGoOf() {
        var client = Client.connected()
        #expect(client(.detach) == [.disconnect, .status(.idle)])
        #expect(client(.binary(attachment: 1)) == [])
        #expect(client(.dropped(attachment: 1, code: 1000)) == [])
        #expect(client(.attach(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])
        // Output before the server says which shell it is breaks the protocol.
        #expect(client(.binary(attachment: 3)) == [.disconnect, .status(.idle)])
    }

    @Test func restsWithoutRetryingWhenTheServerBreaksTheProtocol() {
        var client = Client.connected()
        #expect(client(.malformed(attachment: 1)) == [.disconnect, .status(.idle)])
        #expect(client(.expire(timer: client.timer)) == [])
        #expect(client(.attach(reclaim: false)) == [.connect(attachment: 3, size(80, 24)), .status(.connecting)])

        // So does a fresh ready on a connected socket, or a second ready before the replay.
        var fresh = Client.connected()
        #expect(fresh(.ready(attachment: 1, resumed: false)) == [.disconnect, .status(.idle)])
        var twice = Client.connected()
        _ = twice(.ready(attachment: 1, resumed: true))
        #expect(twice(.ready(attachment: 1, resumed: true)) == [.disconnect, .status(.idle)])
    }

    @Test func typesItsCommandOnceAtTheFirstPromptOfTheShellItStarts() {
        var client = Client(state: ClientState(command: true))
        _ = client(.attach(reclaim: false))
        #expect(client(.ready(attachment: 1, resumed: false))
            == [.reset(size(80, 24)), .report, .status(.connected), .schedule(timer: client.timer, milliseconds: 2_000)])
        // A drop before the prompt comes back to the same shell, which waits for its command still.
        _ = client(.dropped(attachment: 1, code: 1006))
        #expect(client(.prompted) == [])
        _ = client(.expire(timer: client.timer))
        _ = client(.ready(attachment: 3, resumed: true))
        #expect(client.state.command)
        #expect(client(.binary(attachment: 3)) == [.write(replayAt: size(80, 24)), .report, .status(.connected),
                                                   .schedule(timer: client.timer, milliseconds: 2_000)])
        #expect(client(.prompted) == [.typeCommand])
        #expect(client(.prompted) == [])
        #expect(!client.state.command)
        _ = client(.detach)
        _ = client(.attach(reclaim: false))
        _ = client(.ready(attachment: 5, resumed: true))
        #expect(client(.binary(attachment: 5)) == [.write(replayAt: size(80, 24)), .report, .status(.connected)])
    }

    @Test func keysTypedBeforeItsCommandFollowIt() {
        var client = Client(state: ClientState(command: true))
        _ = client(.attach(reclaim: false))
        #expect(client(.input(count: 1, typed: true)) == [.hold])
        #expect(client(.ready(attachment: 1, resumed: false))
            == [.reset(size(80, 24)), .report, .status(.connected), .schedule(timer: client.timer, milliseconds: 2_000)])
        // A key typed after ready but before the prompt waits too, while a report goes out as it comes.
        #expect(client(.input(count: 1, typed: true)) == [.hold])
        #expect(client(.input(count: 0, typed: false)) == [.send])
        #expect(client(.prompted) == [.typeCommand, .release])
        #expect(client(.input(count: 1, typed: true)) == [.send])
    }

    /// One event can start both a rest and the wait for a prompt, and the rest's end doesn't type the command.
    @Test func aRestsEndLeavesTheCommandWaitingForItsPrompt() {
        var client = Client(state: ClientState(command: true, paces: true))
        _ = client(.attach(reclaim: false))
        _ = client(.fit(size(90, 24)))
        let actions = client(.ready(attachment: 1, resumed: false))
        let timers = actions.compactMap { if case .schedule(let timer, _) = $0 { timer } else { nil } }
        #expect(timers.count == 2)
        _ = client(.binary(attachment: 1))
        #expect(client(.expire(timer: timers[0])) == [])
        #expect(client(.expire(timer: timers[1])) == [.typeCommand])
    }

    @Test func neverTypesItsCommandIntoAShellItDidntStart() {
        var resumed = Client(state: ClientState(command: true))
        _ = resumed(.attach(reclaim: false))
        _ = resumed(.ready(attachment: 1, resumed: true))
        #expect(!resumed.state.command)
        #expect(resumed(.binary(attachment: 1)) == [.write(replayAt: size(80, 24)), .report, .status(.connected)])

        var replaced = Client(state: ClientState(command: true))
        _ = replaced(.attach(reclaim: false))
        _ = replaced(.ready(attachment: 1, resumed: false))
        _ = replaced(.dropped(attachment: 1, code: 1006))
        _ = replaced(.expire(timer: replaced.timer))
        #expect(replaced(.ready(attachment: 3, resumed: false)) == [.startNewShell(size(80, 24)), .report, .status(.connected)])
        #expect(replaced(.prompted) == [])
        #expect(!replaced.state.command)
    }
}
