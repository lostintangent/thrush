import Testing
import ThrushCore
import ThrushProtocol

private func size(_ columns: Int, _ rows: Int) -> Terminal.Size { .init(columns: columns, rows: rows) }

/// A host state, with a 30-second idle timeout unless a test names another, that answers each event with the actions
/// it performed.
private struct Host {
    var state: HostState<String>
    /// The timer the last one it scheduled hands back.
    var timer = 0

    init(idleTimeout: Int? = 30_000, limit: Int = 16) { state = HostState(idleTimeout: idleTimeout, limit: limit) }

    mutating func callAsFunction(_ event: HostState<String>.Event) -> [HostState<String>.Action] {
        var actions: [HostState<String>.Action] = []
        state.handle(event) { actions.append($0) }
        for case .schedule(_, let timer, _) in actions { self.timer = timer }
        return actions
    }

    /// What a grid does when the PTY isn't resting: the terminal and PTY take it, and the PTY rests.
    func resize(_ id: String, _ size: Terminal.Size) -> [HostState<String>.Action] {
        [.resizeTerminal(id, size), .resizePTY(id, size), .schedule(id, timer: timer, milliseconds: 50)]
    }
}

struct HostStateTests {
    @Test func startsAShellAndCarriesItsInputAndOutput() {
        var host = Host()
        #expect(host(.attach(1, "a", size(80, 24))) == [.spawn("a", size(80, 24)), .ready(1, resumed: false)])
        #expect(host(.binary(1)) == [.forward("a")])
        #expect(host(.binary(2)) == [])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: false), .send(1)])
        #expect(host(.resize(1, size(5000, 30))) == host.resize("a", size(2048, 30)) + [.answer(1, size(2048, 30))])
        #expect(host(.attach(2, "b", size(1, 1))) == [.spawn("b", size(2, 1)), .ready(2, resumed: false)])
    }

    @Test func handsAShellToTheClientThatTakesIt() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.attach(2, "a", size(100, 30)))
            == [.close(1, code: 4000)] + host.resize("a", size(100, 30)) + [.ready(2, resumed: true), .replay(2, "a")])
        #expect(host(.binary(1)) == [])
        #expect(host(.detach(1)) == [])
        #expect(host(.binary(2)) == [.forward("a")])
        #expect(host.state.attachment(of: "a") == 2)
    }

    @Test func catchesASlowReaderUpWithAReplay() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.output("a", queued: HostState<String>.backlog)) == [.write("a", reply: true)])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: true)])
        #expect(host(.resize(1, size(90, 30))) == host.resize("a", size(90, 30)) + [.answer(1, size(90, 30))])
        #expect(host(.drained(1)) == [.ready(1, resumed: true), .replay(1, "a")])
        #expect(host(.drained(1)) == [])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: false), .send(1)])
    }

    @Test func keepsADetachedShellUntilAWholeIdleTimeoutPassesQuietly() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.detach(1)) == [.schedule("a", timer: host.timer, milliseconds: 30_000)])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: true)])
        let first = host.timer
        #expect(host(.expire("a", timer: first)) == [.schedule("a", timer: host.timer, milliseconds: 30_000)])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: true)])
        let second = host.timer
        #expect(host(.expire("a", timer: second)) == [.schedule("a", timer: host.timer, milliseconds: 30_000)])
        #expect(host(.expire("a", timer: second)) == [])
        #expect(host(.expire("a", timer: host.timer)) == [.kill("a")])
        #expect(host(.attach(2, "a", size(80, 24))) == [.spawn("a", size(80, 24)), .ready(2, resumed: false)])
    }

    @Test func reattachingKeepsADetachedShell() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        _ = host(.detach(1))
        let idle = host.timer
        #expect(host(.attach(2, "a", size(80, 24)))
            == host.resize("a", size(80, 24)) + [.ready(2, resumed: true), .replay(2, "a")])
        #expect(host(.expire("a", timer: idle)) == [])
        // Output from an earlier absence doesn't stretch the next one.
        _ = host(.detach(2))
        _ = host(.output("a", queued: 0))
        _ = host(.attach(3, "a", size(80, 24)))
        #expect(host(.detach(3)) == [.schedule("a", timer: host.timer, milliseconds: 30_000)])
        #expect(host(.expire("a", timer: host.timer)) == [.kill("a")])
    }

    @Test func keepsADetachedShellUntilItEndsWithNoIdleTimeout() {
        var host = Host(idleTimeout: nil)
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.detach(1)) == [])
        #expect(host(.output("a", queued: 0)) == [.write("a", reply: true)])
        #expect(host(.attach(2, "a", size(80, 24)))
            == host.resize("a", size(80, 24)) + [.ready(2, resumed: true), .replay(2, "a")])
    }

    @Test func restsThePTYBetweenGridsAndGivesItTheLast() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.resize(1, size(90, 24))) == host.resize("a", size(90, 24)) + [.answer(1, size(90, 24))])
        let rest = host.timer
        // While the PTY rests, the terminal takes every grid and the PTY waits for the newest.
        #expect(host(.resize(1, size(100, 24))) == [.resizeTerminal("a", size(100, 24)), .answer(1, size(100, 24))])
        #expect(host(.resize(1, size(110, 30))) == [.resizeTerminal("a", size(110, 30)), .answer(1, size(110, 30))])
        #expect(host(.expire("a", timer: rest))
            == [.resizePTY("a", size(110, 30)), .schedule("a", timer: host.timer, milliseconds: 50)])
        // A rest with no newer grid ends quietly, so the next grid reaches the PTY at once.
        #expect(host(.expire("a", timer: host.timer)) == [])
        #expect(host(.resize(1, size(80, 24))) == host.resize("a", size(80, 24)) + [.answer(1, size(80, 24))])

        // A socket that leaves while the PTY rests still gives it the last grid, and the idle timeout runs beside it.
        let last = host.timer
        _ = host(.resize(1, size(70, 20)))
        _ = host(.detach(1))
        let idle = host.timer
        #expect(host(.expire("a", timer: last))
            == [.resizePTY("a", size(70, 20)), .schedule("a", timer: host.timer, milliseconds: 50)])
        #expect(host(.expire("a", timer: host.timer)) == [])
        #expect(host(.expire("a", timer: idle)) == [.kill("a")])
    }

    @Test func makesRoomByEndingTheIdlestDetachedShell() {
        var host = Host(limit: 2)
        _ = host(.attach(1, "a", size(80, 24)))
        _ = host(.attach(2, "b", size(80, 24)))
        #expect(host(.attach(3, "c", size(80, 24))) == [.close(3, code: 4001)])
        _ = host(.detach(1))
        _ = host(.detach(2))
        // Output counts as activity, so "b" has been idle longer than "a", which wrote after "b" detached.
        _ = host(.output("a", queued: 0))
        #expect(host(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])

        var later = Host(limit: 2)
        _ = later(.attach(1, "a", size(80, 24)))
        _ = later(.attach(2, "b", size(80, 24)))
        _ = later(.detach(2))
        _ = later(.detach(1))
        #expect(later(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])
    }

    @Test func makesRoomOnlyWithAShellAtItsPrompt() {
        var host = Host(limit: 2)
        _ = host(.attach(1, "a", size(80, 24)))
        _ = host(.attach(2, "b", size(80, 24)))
        _ = host(.program("a", running: true))
        _ = host(.detach(1))
        _ = host(.detach(2))
        // "a" has been idle longest, but the program running in it keeps it.
        #expect(host(.attach(3, "c", size(80, 24))) == [.kill("b"), .spawn("c", size(80, 24)), .ready(3, resumed: false)])
        _ = host(.program("c", running: true))
        _ = host(.detach(3))
        #expect(host(.attach(4, "d", size(80, 24))) == [.close(4, code: 4001)])
        _ = host(.program("a", running: false))
        #expect(host(.attach(5, "d", size(80, 24))) == [.kill("a"), .spawn("d", size(80, 24)), .ready(5, resumed: false)])
    }

    @Test func endsAShellWithNoIDWhenItsSocketCloses() {
        var host = Host(limit: 2)
        _ = host(.attach(1, "a", size(80, 24)))
        _ = host(.detach(1))
        // The driver keys each socket with no ID apart, here by its attachment.
        #expect(host(.attach(2, "#2", size(80, 24), endsWithSocket: true)) == [.spawn("#2", size(80, 24)), .ready(2, resumed: false)])
        #expect(host(.attach(3, "#3", size(80, 24), endsWithSocket: true))
            == [.kill("a"), .spawn("#3", size(80, 24)), .ready(3, resumed: false)])
        #expect(host(.attach(4, "#4", size(80, 24), endsWithSocket: true)) == [.close(4, code: 4001)])
        #expect(host(.detach(2)) == [.kill("#2")])
        #expect(host(.attach(4, "#4", size(80, 24), endsWithSocket: true)) == [.spawn("#4", size(80, 24)), .ready(4, resumed: false)])
    }

    @Test func showsTheFinalScreenBeforeExit() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        _ = host(.output("a", queued: HostState<String>.backlog))
        #expect(host(.finished("a")) == [.ready(1, resumed: true), .replay(1, "a"), .sendExit(1), .close(1, code: 1000)])
        #expect(host(.binary(1)) == [])

        _ = host(.attach(2, "b", size(80, 24)))
        _ = host(.detach(2))
        let timer = host.timer
        #expect(host(.finished("b")) == [])
        #expect(host(.expire("b", timer: timer)) == [])
        // A new shell under the same ID lives until its own idle timeout ends.
        _ = host(.attach(3, "b", size(80, 24)))
        _ = host(.detach(3))
        #expect(host(.expire("b", timer: timer)) == [])
        #expect(host(.expire("b", timer: host.timer)) == [.kill("b")])
    }

    @Test func endsTheShellAClientExits() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.exit(1)) == [.close(1, code: 1000), .kill("a")])
        #expect(host(.exit(1)) == [])
    }

    @Test func closesASocketThatBreaksTheProtocol() {
        var host = Host()
        _ = host(.attach(1, "a", size(80, 24)))
        #expect(host(.malformed(1)) == [.close(1, code: 1002)])
        #expect(host(.detach(1)) == [.schedule("a", timer: host.timer, milliseconds: 30_000)])
    }
}
