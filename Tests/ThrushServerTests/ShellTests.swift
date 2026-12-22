#if os(macOS)
import Foundation
import Synchronization
import Testing
import Thrush

/// A shell's command that prints `count` numbered lines, and the lines it prints.
private func numbered(_ count: Int) -> (command: String, lines: [String]) {
    let dots = String(repeating: ".", count: 48)
    return ("seq -f 'THRUSH %06.0f \(dots)' \(count)", (1...count).map { "THRUSH \("\(1_000_000 + $0)".dropFirst()) \(dots)" })
}

/// 512 KiB stays under what a server queues for a client before it skips ahead, so every byte arrives. 8 MiB doesn't, so
/// a slow client can miss lines but never sees one twice or out of order. Each ends on the same screen, live and replayed.
@Test(arguments: [8_192, 131_072])
func aLongOutputArrivesInOrderAndEndsOnTheSameScreenReplayed(count: Int) async throws {
    try await ServerProcess.run { server in
        // An app's own path and query, with an item that has no value and one that repeats.
        let url = try #require(URL(string: server.addresses[0] + "apps/terminal?debug&tag=a&tag=b")), id = UUID().uuidString
        let log = numbered(count), frame = Mutex(Data())
        let live = await ClientActor(url: url, id: id)
        try await live.open()
        await live.trace(applied: { bytes in frame.withLock { $0 = bytes } })
        try await live.type("stty -echo; \(log.command); printf '\\033[HEND\\033[K'; read ack; exec printf '\\033[2HFINAL\\033[K'\r")
        var output = Data()
        while await live.snapshot().lines[0] != "END" {
            let change = try await live.nextChange()
            try #require(change == .output || change == .replay)
            if change == .output { output += frame.withLock { $0 } }
        }
        let numbers = String(decoding: output, as: UTF8.self).matches(of: /THRUSH (\d{6}) \.{48}\r\n/).compactMap { Int($0.1) }
        #expect(zip(numbers, numbers.dropFirst()).allSatisfy(<))
        let isWhole = output.range(of: Data(log.lines.joined(separator: "\r\n").utf8)) != nil
        if count == 8_192 { #expect(isWhole) }
        let screen = await live.snapshot().lines
        #expect(screen == ["END"] + log.lines.suffix(22) + [""])

        await live.detach()
        let fresh = await ClientActor(url: url, id: id)
        try await fresh.open(resumed: true)
        #expect(await fresh.snapshot().lines == screen)
        try await fresh.type("ack\r")
        while try await fresh.nextChange() == .output {}
        #expect(await fresh.status == .closed)
        #expect(await fresh.snapshot().lines[1] == "FINAL")
    }
}

/// A client that reads nothing while its shell prints 8 MiB and exits still gets the last screen before it closes, and
/// its ID then starts a new shell.
@Test func aClientThatStopsReadingGetsTheLastScreenBeforeItCloses() async throws {
    try await ServerProcess.run { server in
        let id = UUID().uuidString, client = await ClientActor(url: server.url(), id: id), log = numbered(131_072)
        try await client.open()
        try await client.type("stty -echo; echo $$ > pid; \(log.command); exec printf '\\033[HEND\\033[K'\r")
        let shell = try await number(in: server.work.appending(path: "pid"))
        try await waitFor("The shell must end.") { kill(shell, 0) != 0 }
        try await Task.sleep(for: .seconds(1))
        var changes: [ClientActor.Change] = []
        while changes.last != .closed { changes.append(try await client.nextChange()) }
        #expect(changes.suffix(2) == [.replay, .closed])
        #expect(await client.snapshot().lines == ["END"] + log.lines.suffix(22) + [""])
        let next = await server.client(id: id)
        try await next.actor.open()
        await next.close()
    }
}

/// A second client of a shell takes it over, and the first hears so and stays away until a person takes it back.
@Test func aSecondClientTakesAShellUntilThePersonAtTheFirstTakesItBack() async throws {
    try await ServerProcess.run { server in
        let id = UUID().uuidString, url = server.url()
        let first = await ClientActor(url: url, id: id), second = await ClientActor(url: url, id: id)
        // Reads past the output still on its way, and returns the change after it.
        func next(after client: ClientActor) async throws -> ClientActor.Change {
            var change = try await client.nextChange()
            while change == .output { change = try await client.nextChange() }
            return change
        }
        try await first.open()
        try await first.type("echo one-$((6*7))\r")
        try await first.read(until: "one-42")
        try await second.open(resumed: true)
        #expect(await second.snapshot().lines.contains("one-42"))
        #expect(try await next(after: first) == .displaced)
        #expect(await !first.attach())

        try #require(await first.attach(reclaim: true))
        #expect(try await first.nextChange() == .ready(resumed: true))
        #expect(try await first.nextChange() == .replay)
        #expect(try await next(after: second) == .displaced)
        try await first.type("echo two-$((6*7))\r")
        try await first.read(until: "two-42")
        await first.closeShell()
    }
}

/// The number a shell writes to `file`.
private func number(in file: URL) async throws -> pid_t {
    var number: pid_t?
    try await waitFor("The shell must write its number.") {
        number = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .newlines)) }
        return number != nil
    }
    return number!
}

/// The screen takes each grid where the server answers, so it equals a fresh client's replay even when the program's last
/// frame for the old grid went unread. The program ignores SIGWINCH and paints when asked, as many simple ones do.
@Test func aResizedScreenEqualsAFreshReplay() async throws {
    let painter = """
        paint() {
            row=1
            while [ $row -le $rows ]; do
                printf '\\033[%d;1H%d of %dx%d, frame %d\\033[K' $row $row $columns $rows $frame
                row=$((row + 1))
            done
        }
        rows=24 columns=80 frame=0
        printf '\\033[?1049h'
        # Each line after that names the grid to paint at, which the PTY takes once it rests.
        while
            until [ "$(stty size)" = "$rows $columns" ]; do sleep 0.01; done
            printf %s "$(paint)"
            read rows columns
        do frame=$((frame + 1)); done
        """
    try await ServerProcess.run { server in
        try painter.write(to: server.work.appending(path: "painter"), atomically: true, encoding: .utf8)
        let id = UUID().uuidString
        var live = await ClientActor(url: server.url(), id: id)
        try await live.open()
        try await live.type("stty -echo; exec sh painter\r")
        try await live.read { $0.lines.last == "24 of 80x24, frame 0" }
        // The second step resizes twice before the first answer.
        let steps: [[Terminal.Size]] = [[.init(columns: 40, rows: 12)],
                                        [.init(columns: 60, rows: 30), .init(columns: 100, rows: 20)],
                                        [.init(columns: 80, rows: 10)]]
        for (step, grids) in steps.enumerated() {
            let painted = await live.terminal.size, last = grids.last!
            try await live.type("\(painted.rows) \(painted.columns)\r")
            // Let the server read the frame at the old grid while this client leaves it unread.
            try await Task.sleep(for: .milliseconds(300))
            for grid in grids { try await live.sendResize(to: grid) }
            #expect(await live.terminal.size == painted)
            let frame = " of \(painted.columns)x\(painted.rows), frame \(step + 1)"
            let screen = try await live.read { terminal in terminal.size == last && terminal.lines.contains { $0.hasSuffix(frame) } }
            await live.detach()
            live = await ClientActor(url: server.url(), id: id)
            try await live.sendResize(to: last)
            try await live.open(resumed: true)
            #expect(await live.snapshot().lines == screen.lines)
        }
        await live.closeShell()
    }
}

/// A client with no ID has a shell that ends with its socket. Closing that client then opens nothing.
@Test func aShellWithNoIDEndsWithItsSocket() async throws {
    try await ServerProcess.run { server in
        let client = await server.client(id: nil)
        try await client.actor.open()
        try await client.actor.type("echo $$ > pid\r")
        let shell = try await number(in: server.work.appending(path: "pid"))
        #expect(kill(shell, 0) == 0)
        await client.actor.detach()
        try await waitFor("The shell must end with its socket.") { kill(shell, 0) != 0 }
        let attempts = await client.actor.socketAttempts
        await client.close()
        #expect(await client.actor.status == .closed)
        #expect(await client.actor.socketAttempts == attempts)
    }
}

/// A server that has every shell it allows turns a new client away, which says so and connects once a shell closes.
@Test func aFullServerTakesAClientOnceAShellCloses() async throws {
    try await ServerProcess.run("--limit", "1") { server in
        let first = await server.client(), second = await server.client()
        try await first.actor.open()
        await second.actor.attach()
        #expect(try await second.actor.nextChange() == .reconnecting)
        try await waitFor("The client must hear that the server is full.") { await second.status == .full }
        await first.close()
        var change = try await second.actor.nextChange()
        while change == .reconnecting { change = try await second.actor.nextChange() }
        #expect(change == .ready(resumed: false))
        #expect(await second.actor.status == .connected)
        await second.close()
    }
}

/// A shell starts in the folder its URL names, at the path it names, here through a link. One whose folder is missing
/// starts in the server's.
@Test func aShellStartsInTheFolderItsURLNames() async throws {
    try await ServerProcess.run { server in
        let folder = server.folder.appending(path: "start here"), link = server.folder.appending(path: "linked here")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        for (named, started) in [(link, link), (server.folder.appending(path: "missing"), server.work)] {
            let client = await server.client(["directory": named.path])
            try await client.actor.open()
            // The shell echoes the command as typed, so only its output reads 42.
            try await client.actor.type("printf %s \"$PWD\" > started; echo wrote-$((6*7))\r")
            try await client.actor.read(until: "wrote-42")
            #expect(try String(contentsOf: started.appending(path: "started"), encoding: .utf8) == started.path)
            await client.close()
        }
    }
}

/// A shell starts the program its URL names, and the server's own when that's a folder or isn't there.
@Test func aShellStartsTheProgramItsURLNames() async throws {
    try await ServerProcess.run { server in
        let missing = server.folder.appending(path: "missing").path
        for (named, started) in [("/bin/bash", "/bin/bash"), (server.folder.path, "/bin/sh"), (missing, "/bin/sh")] {
            let client = await server.client(["shell": named])
            try await client.actor.open()
            try await client.actor.type("echo started-$0\r")
            try await client.actor.read(until: "started-\(started)")
            // Of the two, only bash gets the script that reports its folder.
            #expect(await client.workingDirectory?.path == (started == "/bin/bash" ? server.work.path : nil))
            await client.close()
        }
    }
}

/// A shell closes its client however it ends, whether it exits with a failure or a signal ends it.
@Test(arguments: ["exit 3", "kill -9 $$"])
func aShellClosesItsClientHoweverItEnds(command: String) async throws {
    try await ServerProcess.run { server in
        let client = await server.client()
        try await client.actor.open()
        try await client.actor.type(command + "\r")
        while try await client.actor.nextChange() == .output {}
        #expect(await client.actor.status == .closed)
        try await waitFor("The app must hear that the client closed.") { await client.status == .closed }
    }
}

/// A shell's supervisor exits normally once a signal ends its shell. macOS would report the app as crashed if it ended by
/// the signal too. `script` gives it a PTY and ends with its status.
@Test func aSupervisorExitsNormallyOnceASignalEndsItsShell() async throws {
    let process = Process(), input = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/script")
    process.arguments = ["-q", "/dev/null", ServerProcess.executable.path, "--pty-child", "/bin/sh", "sh"]
    (process.standardInput, process.standardOutput) = (input, FileHandle.nullDevice)
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: Data("kill -9 $$\n".utf8))
    try await waitFor("The supervisor must end with its shell.") { !process.isRunning }
    #expect(process.terminationStatus == 0)
}
#endif
