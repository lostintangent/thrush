import Testing
import ThrushCore
import ThrushProtocol

private func size(_ columns: Int, _ rows: Int) -> Terminal.Size { .init(columns: columns, rows: rows) }

/// A server state, with a 30-second idle timeout unless a test names another, that answers each event with the actions
/// it performed.
private struct Server {
    var state: ServerState<String>
    /// The timer the last one it scheduled hands back.
    var timer = 0

    init(idleTimeout: Int? = 30_000, limit: Int = 16) { state = ServerState(idleTimeout: idleTimeout, limit: limit) }

    mutating func callAsFunction(_ event: ServerState<String>.Event) -> [ServerState<String>.Action] {
        var actions: [ServerState<String>.Action] = []
        state.handle(event) { actions.append($0) }
        for case .schedule(_, let timer, _) in actions { self.timer = timer }
        return actions
    }

    /// What a grid does when the PTY isn't resting: the terminal and PTY take it, and the PTY rests.
    func resize(_ id: String, _ size: Terminal.Size) -> [ServerState<String>.Action] {
        [.resizeTerminal(id, size), .resizePTY(id, size), .schedule(id, timer: timer, milliseconds: 50)]
    }
}

struct ServerStateTests {
    @Test func startsAShellAndCarriesItsInputAndOutput() {
        var server = Server()
        #expect(server(.attach(1, "a", size(80, 24))) == [.spawn("a", size(80, 24)), .ready(1, resumed: false)])
        #expect(server(.binary(1)) == [.forward("a")])
        #expect(server(.binary(2)) == [])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: false), .send(1)])
        #expect(server(.resize(1, size(5000, 30))) == server.resize("a", size(2048, 30)) + [.answer(1, size(2048, 30))])
        #expect(server(.attach(2, "b", size(1, 1))) == [.spawn("b", size(2, 1)), .ready(2, resumed: false)])
    }

    @Test func handsAShellToTheClientThatTakesIt() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.attach(2, "a", size(100, 30)))
            == [.close(1, code: 4000)] + server.resize("a", size(100, 30)) + [.ready(2, resumed: true), .replay(2, "a")])
        #expect(server(.binary(1)) == [])
        #expect(server(.detach(1)) == [])
        #expect(server(.binary(2)) == [.forward("a")])
        #expect(server.state.attachment(of: "a") == 2)
    }

    @Test func catchesASlowReaderUpWithAReplay() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.output("a", queued: ServerState<String>.backlog)) == [.write("a", reply: true)])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: true)])
        #expect(server(.resize(1, size(90, 30))) == server.resize("a", size(90, 30)) + [.answer(1, size(90, 30))])
        #expect(server(.drained(1)) == [.ready(1, resumed: true), .replay(1, "a")])
        #expect(server(.drained(1)) == [])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: false), .send(1)])
    }

    @Test func keepsADetachedShellUntilAWholeIdleTimeoutPassesQuietly() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.detach(1)) == [.schedule("a", timer: server.timer, milliseconds: 30_000)])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: true)])
        let first = server.timer
        #expect(server(.expire("a", timer: first)) == [.schedule("a", timer: server.timer, milliseconds: 30_000)])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: true)])
        let second = server.timer
        #expect(server(.expire("a", timer: second)) == [.schedule("a", timer: server.timer, milliseconds: 30_000)])
        #expect(server(.expire("a", timer: second)) == [])
        #expect(server(.expire("a", timer: server.timer)) == [.kill("a")])
        #expect(server(.attach(2, "a", size(80, 24))) == [.spawn("a", size(80, 24)), .ready(2, resumed: false)])
    }

    @Test func reattachingKeepsADetachedShell() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        _ = server(.detach(1))
        let idle = server.timer
        #expect(server(.attach(2, "a", size(80, 24)))
            == server.resize("a", size(80, 24)) + [.ready(2, resumed: true), .replay(2, "a")])
        #expect(server(.expire("a", timer: idle)) == [])
        // Output from an earlier absence doesn't stretch the next one.
        _ = server(.detach(2))
        _ = server(.output("a", queued: 0))
        _ = server(.attach(3, "a", size(80, 24)))
        #expect(server(.detach(3)) == [.schedule("a", timer: server.timer, milliseconds: 30_000)])
        #expect(server(.expire("a", timer: server.timer)) == [.kill("a")])
    }

    @Test func keepsADetachedShellUntilItEndsWithNoIdleTimeout() {
        var server = Server(idleTimeout: nil)
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.detach(1)) == [])
        #expect(server(.output("a", queued: 0)) == [.write("a", reply: true)])
        #expect(server(.attach(2, "a", size(80, 24)))
            == server.resize("a", size(80, 24)) + [.ready(2, resumed: true), .replay(2, "a")])
    }

    @Test func restsThePTYBetweenGridsAndGivesItTheLast() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.resize(1, size(90, 24))) == server.resize("a", size(90, 24)) + [.answer(1, size(90, 24))])
        let rest = server.timer
        // While the PTY rests, the terminal takes every grid and the PTY waits for the newest.
        #expect(server(.resize(1, size(100, 24))) == [.resizeTerminal("a", size(100, 24)), .answer(1, size(100, 24))])
        #expect(server(.resize(1, size(110, 30))) == [.resizeTerminal("a", size(110, 30)), .answer(1, size(110, 30))])
        #expect(server(.expire("a", timer: rest))
            == [.resizePTY("a", size(110, 30)), .schedule("a", timer: server.timer, milliseconds: 50)])
        // A rest with no newer grid ends quietly, so the next grid reaches the PTY at once.
        #expect(server(.expire("a", timer: server.timer)) == [])
        #expect(server(.resize(1, size(80, 24))) == server.resize("a", size(80, 24)) + [.answer(1, size(80, 24))])

        // A socket that leaves while the PTY rests still gives it the last grid, and the idle timeout runs beside it.
        let last = server.timer
        _ = server(.resize(1, size(70, 20)))
        _ = server(.detach(1))
        let idle = server.timer
        #expect(server(.expire("a", timer: last))
            == [.resizePTY("a", size(70, 20)), .schedule("a", timer: server.timer, milliseconds: 50)])
        #expect(server(.expire("a", timer: server.timer)) == [])
        #expect(server(.expire("a", timer: idle)) == [.kill("a")])
    }

    @Test func makesRoomByEndingTheIdlestDetachedShell() {
        var server = Server(limit: 2)
        _ = server(.attach(1, "a", size(80, 24)))
        _ = server(.attach(2, "b", size(80, 24)))
        #expect(server(.attach(3, "c", size(80, 24))) == [.close(3, code: 4001)])
        _ = server(.detach(1))
        _ = server(.detach(2))
        // Output counts as activity, so "b" has been idle longer than "a", which wrote after "b" detached.
        _ = server(.output("a", queued: 0))
        #expect(server(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])

        var later = Server(limit: 2)
        _ = later(.attach(1, "a", size(80, 24)))
        _ = later(.attach(2, "b", size(80, 24)))
        _ = later(.detach(2))
        _ = later(.detach(1))
        #expect(later(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])
    }

    @Test func makesRoomOnlyWithAShellAtItsPrompt() {
        var server = Server(limit: 2)
        _ = server(.attach(1, "a", size(80, 24)))
        _ = server(.attach(2, "b", size(80, 24)))
        _ = server(.program("a", running: true))
        _ = server(.detach(1))
        _ = server(.detach(2))
        // "a" has been idle longest, but the program running in it keeps it.
        #expect(server(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])
        _ = server(.program("c", running: true))
        _ = server(.detach(3))
        #expect(server(.attach(4, "d", size(80, 24))) == [.close(4, code: 4001)])
        _ = server(.program("a", running: false))
        #expect(server(.attach(5, "d", size(80, 24))) == [.kill("a"), .spawn("d", size(80, 24)), .ready(5, resumed: false)])
    }

    @Test func endsAShellWithNoIDWhenItsSocketCloses() {
        var server = Server(limit: 2)
        _ = server(.attach(1, "a", size(80, 24)))
        _ = server(.detach(1))
        // The driver keys each socket with no ID apart, here by its attachment.
        #expect(server(.attach(2, "#2", size(80, 24), endsWithSocket: true)) == [.spawn("#2", size(80, 24)), .ready(2, resumed: false)])
        #expect(server(.attach(3, "#3", size(80, 24), endsWithSocket: true))
            == [.kill("a"), .spawn("#3", size(80, 24)), .ready(3, resumed: false)])
        #expect(server(.attach(4, "#4", size(80, 24), endsWithSocket: true)) == [.close(4, code: 4001)])
        #expect(server(.detach(2)) == [.kill("#2")])
        #expect(server(.attach(4, "#4", size(80, 24), endsWithSocket: true)) == [.spawn("#4", size(80, 24)), .ready(4, resumed: false)])
    }

    @Test func showsTheFinalScreenBeforeExit() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        _ = server(.output("a", queued: ServerState<String>.backlog))
        #expect(server(.finished("a")) == [.ready(1, resumed: true), .replay(1, "a"), .sendExit(1), .close(1, code: 1000)])
        #expect(server(.binary(1)) == [])

        _ = server(.attach(2, "b", size(80, 24)))
        _ = server(.detach(2))
        let timer = server.timer
        #expect(server(.finished("b")) == [])
        #expect(server(.expire("b", timer: timer)) == [])
        // A new shell under the same ID lives until its own idle timeout ends.
        _ = server(.attach(3, "b", size(80, 24)))
        _ = server(.detach(3))
        #expect(server(.expire("b", timer: timer)) == [])
        #expect(server(.expire("b", timer: server.timer)) == [.kill("b")])
    }

    @Test func endsTheShellAClientExits() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.exit(1)) == [.close(1, code: 1000), .kill("a")])
        #expect(server(.exit(1)) == [])
    }

    @Test func closesASocketThatBreaksTheProtocol() {
        var server = Server()
        _ = server(.attach(1, "a", size(80, 24)))
        #expect(server(.malformed(1)) == [.close(1, code: 1002)])
        #expect(server(.detach(1)) == [.schedule("a", timer: server.timer, milliseconds: 30_000)])
    }
}
