import Foundation
import Synchronization
import Thrush
import ThrushServer

/// Sample immediately after each frame's bytes have been applied to Terminal.
private final class WireCapture: Sendable {
    struct Sample: Encodable {
        let uptimeNanoseconds: UInt64
        let cumulativeBytes: Int
    }

    struct State {
        var bytes = Data()
        var samples: [Sample] = []
        var finished = false
        var replayBytes = 0
        var replayFrames = 0
        var pending: Data?
        var receiptTime: UInt64 = 0
    }

    private let end = Data("\u{1B}[1;1HTHRUSH-END\u{1B}[K".utf8)
    private let state = Mutex(State())

    func receive(_ chunk: Data) {
        let receiptTime = DispatchTime.now().uptimeNanoseconds
        state.withLock { state in
            state.pending = chunk
            state.receiptTime = receiptTime
        }
    }

    /// The client reports whether this frame replaced the screen or added live output.
    func next(_ client: ClientActor) async throws -> ClientActor.Change {
        let change = try await client.nextChange()
        state.withLock { state in
            guard let chunk = state.pending else { return }
            state.pending = nil
            if change == .replay {
                state.replayBytes += chunk.count
                state.replayFrames += 1
                return
            }
            let time = state.receiptTime
            state.bytes.append(chunk)
            state.samples.append(Sample(uptimeNanoseconds: time, cumulativeBytes: state.bytes.count))
            if state.bytes.suffix(128).range(of: end) != nil { state.finished = true }
        }
        return change
    }

    var finished: Bool { state.withLock { $0.finished } }
    var result: State { state.withLock { $0 } }
}

private struct PTYResult: Encodable {
    var receivedBytes: Int
    var replayBytes: Int
    var replayFrames: Int
    var commandToLiveEndMs: Double
    var commandToExitMs: Double
    var liveRows: [String]
    var replayRows: [String]
}

extension Integration {
    /// Runs one numbered log through a real shell and writes the wire capture beside the producer's report.
    static func runPTY(at endpoint: URL, token: String, scenario: String, directory: URL) async throws {
        let scenarios = ["paced", "live", "suspended", "resize", "full", "no-id", "directory", "shell", "exit",
                         "folder", "program", "command", "command-wait", "marks", "prompt-marks", "prompt-resize",
                         "prompt-burst", "prompt-end", "handoff", "update"]
        guard UUID(uuidString: token) != nil, scenarios.contains(scenario)
        else { throw Failure("Run scripts/test-integration.sh pty") }
        if scenario == "resize" { return try await runResize(at: endpoint, token: token, directory: directory) }
        if scenario == "prompt-resize" { return try await runPromptResize(at: endpoint) }
        if scenario == "prompt-burst" { return try await runPromptBurst(at: endpoint) }
        if scenario == "prompt-end" { return try await runPromptEnd(at: endpoint) }
        if scenario == "full" { return try await runFull(at: endpoint) }
        if scenario == "no-id" { return try await runWithNoID(at: endpoint, token: token, directory: directory) }
        if scenario == "directory" { return try await runInDirectory(at: endpoint, directory: directory) }
        if scenario == "shell" { return try await runShell(at: endpoint, directory: directory) }
        if scenario == "exit" { return try await runExit(at: endpoint) }
        if scenario == "handoff" { return try await runHandoff(at: endpoint, directory: directory) }
        if scenario == "update" {
            return try await runHandoff(at: endpoint, directory: directory, file: directory.appending(path: "Server.json"))
        }
        if scenario == "folder" { return try await runFolder(at: endpoint, directory: directory) }
        if scenario == "program" { return try await runProgram(at: endpoint, directory: directory) }
        if scenario.hasPrefix("command") { return try await runCommand(at: endpoint, waits: scenario == "command-wait") }
        if scenario.hasSuffix("marks") { return try await runMarks(at: endpoint, starts: scenario == "marks") }
        let capture = WireCapture(), id = UUID().uuidString
        let size = Terminal.Size(columns: 80, rows: 24)
        let socket = terminalSocket(at: endpoint, id: id)
        let live = await ClientActor(size: size, makeSocket: socket)
        await live.trace(applied: capture.receive)
        try await expectEqual(capture.next(live), .ready(resumed: false), "The first change")
        while !(await live.snapshot().rows.contains { $0.text == "THRUSH-\(token)" }) {
            try await expectEqual(capture.next(live), .output, "A change before the shell's identity")
        }
        let start = DispatchTime.now().uptimeNanoseconds
        try await live.send(.text("stty -echo -onlcr && exec /usr/bin/python3 producer.py \(scenario)\r"))
        // The suspended shell exits while this process is stopped. The others repeat an end fence until acknowledged.
        var previous: ClientActor.Change?
        while true {
            let change = try await capture.next(live)
            if scenario == "suspended" ? change == .closed : capture.finished { break }
            guard change == .output || change == .replay else {
                throw Failure("A change before the end of the log: expected output or replay, got \(change)")
            }
            previous = change
        }
        let liveEnd = DispatchTime.now().uptimeNanoseconds
        let liveRows = await live.snapshot().rows.map(\.text)
        let replayRows: [String], exited: UInt64

        if scenario == "suspended" {
            // A reader that fell behind gets the final screen as a replay right before exit.
            try expectEqual(previous, .replay, "The last change before exit")
            replayRows = liveRows
            exited = liveEnd
            let fresh = await ClientActor(size: size, makeSocket: socket)
            try await expectEqual(fresh.nextChange(), .ready(resumed: false), "The first change for the exited shell's ID")
            await fresh.closeShell()
        } else {
            await live.detach()
            // A fresh observer of the same shell restores the server's serialized grid. Its replay
            // and subsequent frames belong to a separate attachment and never enter the live totals.
            let restored = await ClientActor(size: size, makeSocket: socket)
            try await expectEqual(restored.nextChange(), .ready(resumed: true), "The first change for a fresh observer")
            try await expectEqual(restored.nextChange(), .replay, "The change after a fresh observer's ready")
            replayRows = await restored.snapshot().rows.map(\.text)
            try await restored.send(.text("ack\r"))
            while try await restored.nextChange() == .output {}
            exited = DispatchTime.now().uptimeNanoseconds
            try await expectEqual(restored.status, .closed, "The state after the final screen")
            let finalRows = await restored.snapshot().rows.map(\.text)
            guard finalRows.contains("THRUSH-FINAL") else { throw Failure("The rows at exit lack THRUSH-FINAL: \(finalRows)") }
        }
        let captureResult = capture.result
        let result = PTYResult(receivedBytes: await live.receivedBytes,
                               replayBytes: captureResult.replayBytes, replayFrames: captureResult.replayFrames,
                               commandToLiveEndMs: Double(liveEnd - start) / 1e6,
                               commandToExitMs: Double(exited - start) / 1e6, liveRows: liveRows, replayRows: replayRows)
        try captureResult.bytes.write(to: directory.appending(path: "wire.bin"))
        try JSONEncoder().encode(captureResult.samples).write(to: directory.appending(path: "frames.json"))
        try JSONEncoder().encode(result).write(to: directory.appending(path: "client.json"))
    }

    /// A server that keeps one shell turns a second tab away. That tab reports that the server is full while it keeps
    /// trying, and connects once the first tab closes its shell.
    private static func runFull(at endpoint: URL) async throws {
        let first = await TerminalClient(url: endpoint, id: UUID().uuidString)
        guard await first.actor.attach() else { throw Failure("The first tab did not open its shell") }
        try await expectEqual(first.actor.nextChange(), .ready(resumed: false), "The first tab's first change")
        let second = await TerminalClient(url: endpoint, id: UUID().uuidString)
        guard await second.actor.attach() else { throw Failure("The second tab did not try to open its shell") }
        try await expectEqual(second.actor.nextChange(), .reconnecting, "The second tab's first change")
        // The app hears each status from the main actor, a moment after the client changes it.
        let deadline = ContinuousClock.now + .seconds(5)
        while await second.status != .full, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await expectEqual(second.status, .full, "The second tab's status while the first holds the only shell")
        await first.close()
        var change = try await second.actor.nextChange()
        while change == .reconnecting { change = try await second.actor.nextChange() }
        try expectEqual(change, .ready(resumed: false), "The second tab's change once the first closes")
        try await expectEqual(second.actor.status, .connected, "The second tab's client once it connects")
        await second.close()
    }

    /// A shell starts in the folder its URL names, here a link to one with a space in its name. One whose folder is
    /// missing starts in the server's, rather than fail. Each writes the folder it says it's in to a file where it
    /// started, which the runner reads.
    private static func runInDirectory(at endpoint: URL, directory: URL) async throws {
        for (folder, file) in [(directory.path, "started"), (directory.appending(path: "missing").path, "fallback")] {
            var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "directory", value: folder)]
            let client = await TerminalClient(url: url.url!, id: UUID().uuidString)
            guard await client.actor.attach() else { throw Failure("The client for \(folder) did not open its shell") }
            try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change for \(folder)")
            // The shell echoes the command as typed, so only its output reads 42.
            try await client.actor.send(.text("printf %s \"$PWD\" > \(file) && echo wrote-$((6*7))\r"))
            while !(await client.actor.snapshot().rows.contains { $0.text == "wrote-42" }) {
                try await expectEqual(client.actor.nextChange(), .output, "A change before the shell wrote \(file)")
            }
            await client.close()
        }
    }

    /// A shell starts the program its URL names, here bash, set up to report its folder. One that names a folder or a
    /// missing file starts the server's shell rather than fail.
    private static func runShell(at endpoint: URL, directory: URL) async throws {
        let missing = directory.appending(path: "missing").path
        for (shell, started) in [("/bin/bash", "/bin/bash"), (directory.path, "/bin/sh"), (missing, "/bin/sh")] {
            var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "shell", value: shell),
                                                       URLQueryItem(name: "directory", value: directory.path)]
            let client = await TerminalClient(url: url.url!, id: UUID().uuidString)
            guard await client.actor.attach() else { throw Failure("The client for \(shell) did not open its shell") }
            try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change for \(shell)")
            try await client.actor.send(.text("echo started-$0\r"))
            while true {
                let named = await client.actor.snapshot().rows.contains { $0.text == "started-\(started)" }
                let folder = await client.workingDirectory?.path
                // Only bash has a row, which reports its folder.
                if named, (folder == directory.path) == (started == "/bin/bash") { break }
                try await expectEqual(client.actor.nextChange(), .output, "A change before \(started) started")
            }
            await client.close()
        }
    }

    /// The shell reports the folder it starts in and each one it moves to, as a client's working directory, even
    /// when the folder's name has to be percent-encoded.
    private static func runFolder(at endpoint: URL, directory: URL) async throws {
        var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "directory", value: directory.path)]
        let client = await TerminalClient(url: url.url!, id: UUID().uuidString)
        guard await client.actor.attach() else { throw Failure("The client did not open its shell") }
        try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change")
        let next = directory.appending(path: "a b%é#?")
        for folder in [directory, next] {
            if folder == next { try await client.actor.send(.text("cd '\(next.path)'\r")) }
            while await client.workingDirectory?.path != folder.path {
                try await expectEqual(client.actor.nextChange(), .output, "A change before the shell reported \(folder.path)")
            }
        }
        await client.close()
    }

    /// The shell says which program runs in it, to a client that takes it over too, and when it's back at its prompt.
    /// On a server that keeps one shell, the running program keeps that shell from ending to make room for another.
    /// A script names itself rather than its interpreter, while a program that only reads one keeps its own name. A
    /// client that comes back hears the program that took the script's place while no client showed the shell.
    private static func runProgram(at endpoint: URL, directory: URL) async throws {
        // The program control makes no change, so a typed space, which the terminal echoes, brings in what came before.
        func expectProgram(_ client: TerminalClient, _ program: String?, _ context: String) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while await client.program != program, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                try await client.actor.send(.text(" "))
                while try await client.actor.nextChange() != .output {}
            }
            try await expectEqual(client.program, program, "The program \(context)")
        }
        // Once it can remove `awake`, the script runs tail in its place, which only reads the script and writes nothing.
        let script = directory.appending(path: "nap"), awake = directory.appending(path: "awake")
        try "#!/bin/sh\nuntil rm awake 2>/dev/null; do sleep 0.1; done\nexec tail -n0 -f nap\n"
            .write(to: script, atomically: true, encoding: .utf8)
        guard chmod(script.path, 0o755) == 0 else { throw Failure("The script could not be made to run") }
        let id = UUID().uuidString
        let first = await TerminalClient(url: endpoint, id: id)
        guard await first.actor.attach() else { throw Failure("The first tab did not open its shell") }
        try await expectEqual(first.actor.nextChange(), .ready(resumed: false), "The first tab's first change")
        // Short commands from the script's folder keep the echo, which arrives a character at a time, brief.
        try await first.actor.send(.text("cd '\(directory.path)'\r"))
        while await first.workingDirectory?.lastPathComponent != directory.lastPathComponent {
            try await expectEqual(first.actor.nextChange(), .output, "A change before the shell reached the script's folder")
        }
        try await first.actor.send(.text("./nap\r"))
        try await expectProgram(first, "nap", "once a script runs")

        await first.actor.detach()
        // Let the server hear the first tab leave, so the shell is detached when the next tab asks for room.
        try await Task.sleep(for: .milliseconds(300))
        let other = await TerminalClient(url: endpoint, id: UUID().uuidString)
        guard await other.actor.attach() else { throw Failure("The other tab did not try to open its shell") }
        try await expectEqual(other.actor.nextChange(), .reconnecting, "The other tab's first change")
        var deadline = ContinuousClock.now + .seconds(5)
        while await other.status != .full, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await expectEqual(other.status, .full, "The other tab's status while the script runs in the only shell")
        await other.actor.detach()

        // With no client showing the shell, the script quietly runs tail in its place.
        guard FileManager.default.createFile(atPath: awake.path, contents: nil) else { throw Failure("No awake file") }
        deadline = ContinuousClock.now + .seconds(5)
        while FileManager.default.fileExists(atPath: awake.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(300))
        let second = await TerminalClient(url: endpoint, id: id)
        guard await second.actor.attach() else { throw Failure("The second client did not take the shell") }
        try await expectEqual(second.actor.nextChange(), .ready(resumed: true), "The second client's first change")
        try await expectEqual(second.actor.nextChange(), .replay, "The second client's change after ready")
        // The answer to a resize brings in the program control after the replay, with no input to make the server look.
        try await second.actor.sendResize(to: Terminal.Size(columns: 100, rows: 30))
        try await expectEqual(second.actor.nextChange(), .output, "The second client's change after it resized")
        try await expectEqual(second.program, "tail", "The program the second client hears once the script runs tail")
        try await second.actor.send(.text("\u{3}"))
        try await expectProgram(second, nil, "once tail ends")

        // A program that starts after the server last looked and writes nothing, as one can on a busy Mac, is still
        // heard. A resize doesn't make the server look, and its answer brings in what came before.
        try await second.actor.send(.text("sleep 0.3; tail -n0 -f nap\r"))
        try await Task.sleep(for: .seconds(1))
        try await second.actor.sendResize(to: Terminal.Size(columns: 90, rows: 30))
        while await second.size?.columns != 90 { _ = try await second.actor.nextChange() }
        try await expectEqual(second.program, "tail", "The program that started after the server last looked")
        await second.close()
    }

    /// A client types its command at the first prompt of the shell it starts, once the line editor reads its line, so
    /// the shell echoes it once after the prompt rather than on a stray line above it, runs it and stays. A shell whose
    /// line editor turns on bracketed paste or draws a marked prompt gets it then, and the client `waits` out one
    /// that does neither.
    private static func runCommand(at endpoint: URL, waits: Bool) async throws {
        let command = "echo ran-$((6*7))", waited = Mutex(false)
        // Where the shell should show its line editor, the client's wait outlasts any shell's start. The grid is wide
        // enough that a prompt naming a hosted runner's long hostname leaves room for the echo on its row.
        let client = await ClientActor(size: Terminal.Size(columns: 200, rows: 24), command: command, sleep: {
            try await Task.sleep(for: waits ? $0 : .seconds(30))
            waited.withLock { $0 = true }
        }, makeSocket: terminalSocket(at: endpoint, id: UUID().uuidString))
        try await expectEqual(client.nextChange(), .ready(resumed: false), "The first change")
        // The shell echoes the command as typed, so only its output reads 42.
        while !(await client.snapshot().rows.contains { $0.text == "ran-42" }) {
            try await expectEqual(client.nextChange(), .output, "A change before the shell ran its command")
        }
        let rows = await client.snapshot().rows.map(\.text)
        let echoes = rows.filter { $0.hasSuffix(command) }
        guard echoes.count == 1, echoes[0].count > command.count else {
            throw Failure("The shell didn't echo its command once, after its prompt: \(rows)")
        }
        guard waited.withLock({ $0 }) == waits else {
            throw Failure(waits ? "The client typed its command before the wait for a shell that shows nothing ended"
                : "The client waited out a shell whose line editor turned on bracketed paste or marked its prompt")
        }
        try await client.send(.text("echo stayed-$((6*7))\r"))
        while !(await client.snapshot().rows.contains { $0.text == "stayed-42" }) {
            try await expectEqual(client.nextChange(), .output, "A change before the shell ran the next command")
        }
        await client.closeShell()
    }

    /// The shell marks each command's prompt, where its output starts and how it ended with OSC 133, through the
    /// script the server gives it, so the client hears each command start and end, and a failed command's prompt says
    /// it failed. Output without a final newline keeps its row. ⌃L moves the prompt's mark to the top, where the next
    /// command's end lands. bash 3.2 shows no PS0, so it marks only its prompts, and `starts` is false.
    private static func runMarks(at endpoint: URL, starts: Bool) async throws {
        let client = await TerminalClient(url: endpoint, id: UUID().uuidString), heard = Mutex<[String]>([])
        await MainActor.run {
            client.onCommandStart = { heard.withLock { $0.append("start") } }
            client.onCommandEnd = { status in heard.withLock { $0.append("end \(status.map { String($0) } ?? "none")") } }
        }
        guard await client.actor.attach() else { throw Failure("The client did not open its shell") }
        try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change")
        // Each command goes once the line editor has drawn the prompt after the last, so the terminal won't echo it.
        func type(_ command: String, until prompts: Int) async throws -> [Terminal.Row] {
            if !command.isEmpty { try await client.actor.send(.text(command)) }
            while true {
                let terminal = await client.actor.snapshot(), rows = terminal.rows
                if rows.count(where: { $0.mark?.isPrompt == true }) == prompts, terminal.prompt != nil,
                   terminal.cursorColumn > 0 { return rows }
                try await expectEqual(client.actor.nextChange(), .output, "A change before prompt \(prompts)")
            }
        }
        _ = try await type("", until: 1)
        _ = try await type("false\r", until: 2)
        _ = try await type("true\r", until: 3)
        var rows = try await type("printf x\r", until: 4)
        let marks: [Terminal.CommandMark] = starts
            ? [.prompt(failed: true), .prompt(failed: false), .prompt(failed: false), .output, .prompt(failed: nil)]
            : Array(repeating: .prompt(failed: nil), count: 4)
        try expectEqual(rows.compactMap(\.mark), marks, "The marks after false, true and printf x in \(rows.map(\.text))")
        guard let prompt = rows.lastIndex(where: { $0.mark != nil }), rows[prompt - 1].text.hasPrefix("x"),
              !rows[prompt].text.hasPrefix("x") else {
            throw Failure("The prompt didn't start a fresh line after output without a final newline: \(rows.map(\.text))")
        }
        let events = starts ? ["start", "end 1", "start", "end 0", "start", "end 0"] : []
        let deadline = ContinuousClock.now + .seconds(5)
        while heard.withLock({ $0 }) != events, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expectEqual(heard.withLock { $0 }, events, "The commands the client heard start and end")
        _ = try await type("\u{c}", until: 1)
        rows = try await type("false\r", until: 2)
        try expectEqual(rows.first?.mark, .prompt(failed: starts ? true : nil), "The mark ⌃L moved, after false ran")
        await client.close()
    }

    /// zsh draws its whole prompt again when the grid resizes, moving up the rows it took at the old width, and its
    /// mark says so. So the prompt shows once, with the output above it intact, as the grid narrows, at a fresh
    /// client's replay and as that client widens it again.
    private static func runPromptResize(at endpoint: URL) async throws {
        let socket = terminalSocket(at: endpoint, id: UUID().uuidString)
        var client = await ClientActor(size: .init(columns: 80, rows: 24), makeSocket: socket)
        try await expectEqual(client.nextChange(), .ready(resumed: false), "The first change")
        // The prompt's first line is 53 columns, which the command's echo doesn't show.
        let line = String(repeating: "=", count: 50) + "top"
        try await client.send(.text("PROMPT=\"$(printf '=%.0s' {1..50})top\"$'\\n%# '; print -l out-{1..3}\r"))
        func shows(_ prompt: [String], at grid: Terminal.Size) async throws -> [String] {
            let actor = client
            @Sendable func rows() async -> [String] {
                await actor.snapshot().rows.map { String($0.text.reversed().drop { $0 == " " }.reversed()) }
            }
            return try await waiting(for: "the prompt \(prompt) at \(grid.columns)x\(grid.rows)",
                                     seen: { "The rows are \(await rows().filter { !$0.isEmpty })" }) {
                while true {
                    let terminal = await actor.snapshot(), rows = await rows()
                    if terminal.size == grid, terminal.prompt != nil, terminal.cursorColumn > 0,
                       let out = rows.lastIndex(of: "out-3"), out >= 2,
                       rows[(out - 2)...out] == ["out-1", "out-2", "out-3"],
                       Array(rows[(out + 1)...].prefix { !$0.isEmpty }) == prompt { return rows }
                    try await expectEqual(actor.nextChange(), .output, "A change before the prompt at \(grid.columns)x\(grid.rows)")
                }
            }
        }
        _ = try await shows([line, "%"], at: .init(columns: 80, rows: 24))
        let narrow = Terminal.Size(columns: 40, rows: 24)
        let narrowed = [String(line.prefix(40)), String(line.dropFirst(40)), "%"]
        try await client.sendResize(to: narrow)
        let rows = try await shows(narrowed, at: narrow)

        await client.detach()
        client = await ClientActor(size: narrow, makeSocket: socket)
        try await expectEqual(client.nextChange(), .ready(resumed: true), "The first change for a fresh client")
        try await expectEqual(client.nextChange(), .replay, "The change after a fresh client's ready")
        try await expectEqual(shows(narrowed, at: narrow), rows, "The replay of the narrowed rows")
        try await client.sendResize(to: .init(columns: 80, rows: 24))
        _ = try await shows([line, "%"], at: .init(columns: 80, rows: 24))
        await client.closeShell()
    }

    /// A split motion or a window drag resizes the grid every frame, and zsh draws its prompt again for each grid it
    /// hears, moving up by the rows the prompt took at the last. So the terminal must take each grid only with the
    /// program, and bursts that narrow and widen across the prompt's width, with a prompt that takes a while to draw,
    /// leave the output above it intact, with one prompt below it.
    private static func runPromptBurst(at endpoint: URL) async throws {
        let socket = terminalSocket(at: endpoint, id: UUID().uuidString)
        let client = await ClientActor(size: .init(columns: 80, rows: 24), makeSocket: socket)
        try await expectEqual(client.nextChange(), .ready(resumed: false), "The first change")
        // The prompt's first line is 53 columns, so it takes two rows below 53 and one from there.
        let line = String(repeating: "=", count: 50) + "top"
        // Drawing it takes 400 ms, as a prompt that reads a big repository's status can, longer than a rest lasts for a
        // program that may never draw, and zsh draws it again for each grid it hears.
        try await client.send(.text("setopt prompt_subst; PROMPT='$(sleep 0.4)'\"$(printf '=%.0s' {1..50})top\"$'\\n%# '; print -l out-{1..3}\r"))
        @Sendable func rows() async -> [String] {
            await client.snapshot().rows.map { String($0.text.reversed().drop { $0 == " " }.reversed()) }
        }
        func prompt(at columns: Int) -> [String] {
            columns >= line.count ? [line, "%"] : [String(line.prefix(columns)), String(line.dropFirst(columns)), "%"]
        }
        func intact(_ rows: [String], at columns: Int) -> Bool {
            guard let out = rows.lastIndex(of: "out-3"), out >= 2 else { return false }
            return rows[(out - 2)...out] == ["out-1", "out-2", "out-3"]
                && Array(rows[(out + 1)...].prefix { !$0.isEmpty }) == prompt(at: columns)
        }
        try await waiting(for: "the prompt at 80 columns", seen: { "The rows are \(await rows().filter { !$0.isEmpty })" }) {
            while true {
                if await client.snapshot().prompt != nil, intact(await rows(), at: 80) { break }
                try await expectEqual(client.nextChange(), .output, "A change before the prompt")
            }
        }
        // The view reads output and answers as they come, while the motion resizes.
        let reader = Task { while (try? await client.nextChange()) != nil {} }
        for (step, (from, to)) in [(80, 40), (40, 80), (80, 40), (40, 80)].enumerated() {
            // 0.7 s at 120 Hz, eased in and out as a split motion is.
            for frame in 1...84 {
                let t = Double(frame) / 84, eased = t * t * (3 - 2 * t)
                try await client.sendResize(to: .init(columns: from + Int((Double(to - from) * eased).rounded()), rows: 24))
                try await Task.sleep(for: .milliseconds(8))
            }
            // zsh's redraw for the last grid follows its answer, and moves up from where the one before it landed. zsh
            // echoes a key only once it has drawn for the grids it heard, so a key it echoes comes after that redraw.
            try await waiting(for: "zsh to draw at \(to) columns", seen: { "The rows are \(await rows().filter { !$0.isEmpty })" }) {
                while await client.snapshot().size.columns != to { try await Task.sleep(for: .milliseconds(20)) }
                try await client.send(.text("x"))
                while await !rows().contains("% x") { try await Task.sleep(for: .milliseconds(20)) }
                try await client.send(.text("\u{7f}"))
                while await rows().contains("% x") { try await Task.sleep(for: .milliseconds(20)) }
            }
            let shown = await rows()
            guard intact(shown, at: to) else {
                throw Failure("After burst \(step + 1), from \(from) to \(to) columns, the rows are \(shown.filter { !$0.isEmpty })")
            }
        }
        reader.cancel()
        await client.closeShell()
    }

    /// zsh ends its prompt with B through the server's script, once however many prompts it draws, and from the
    /// second prompt a theme's own precmd hook builds on. A click on the command line walks zsh's cursor there by
    /// character, past a wide one, so the next key types there.
    private static func runPromptEnd(at endpoint: URL) async throws {
        let client = await ClientActor(size: .init(columns: 80, rows: 24),
                                       makeSocket: terminalSocket(at: endpoint, id: UUID().uuidString))
        try await expectEqual(client.nextChange(), .ready(resumed: false), "The first change")
        @Sendable func line() async -> String {
            let terminal = await client.snapshot()
            return String(terminal.rows[terminal.cursorRow].text.reversed().drop { $0 == " " }.reversed())
        }
        // Types `text`, then waits for the cursor's row to read `shown` with the cursor at `column` and for the screen
        // to show `prompts` prompts, and returns where the command line starts there, or nil where the shell marked
        // none.
        func type(_ text: String, until shown: String, at column: Int, prompts: Int) async throws -> Viewport.Cell? {
            if !text.isEmpty { try await client.send(.text(text)) }
            return try await waiting(for: "the line \(shown)", seen: { "The cursor's line is \(await line())" }) {
                while true {
                    let terminal = await client.snapshot()
                    if await line() == shown, terminal.cursorColumn == column,
                       terminal.rows.count(where: { $0.mark?.isPrompt == true }) == prompts {
                        return terminal.commandLineStart.map {
                            .init(row: $0.row - terminal.history.count - terminal.cursorRow, column: $0.column)
                        }
                    }
                    try await expectEqual(client.nextChange(), .output, "A change before the line \(shown)")
                }
            }
        }
        // The cell where the command line starts, on the cursor's row.
        func start(_ column: Int) -> Viewport.Cell { .init(row: 0, column: column) }
        let marks = "print marks=$(print -rn -- $PS1 | tr -cd '\\007' | wc -c | tr -d ' ')\r"
        try await expectEqual(type("", until: "%", at: 2, prompts: 1), start(2), "The first prompt's command line")
        try await expectEqual(type("true\r", until: "%", at: 2, prompts: 2), start(2), "The second prompt's command line")
        try await expectEqual(type(marks, until: "%", at: 2, prompts: 3), start(2), "The third prompt's command line")
        @Sendable func rows() async -> [String] {
            await client.snapshot().rows.map { String($0.text.reversed().drop { $0 == " " }.reversed()) }
        }
        guard await rows().contains("marks=1") else { throw Failure("PS1 doesn't end with one B: \(await rows())") }
        // A theme's hook builds the prompt after the script's has run, until the script's runs last again.
        let theme = "__theme() { PS1='theme %# ' }; precmd_functions+=(__theme)\r"
        try await expectEqual(type(theme, until: "theme %", at: 8, prompts: 4), nil, "The theme's first prompt")
        try await expectEqual(type("true\r", until: "theme %", at: 8, prompts: 5), start(8), "The theme's second prompt")
        try await expectEqual(type("echo 界abc", until: "theme % echo 界abc", at: 18, prompts: 5), start(8),
                              "The typed command line")
        var viewport = Viewport()
        viewport.layout(height: 240, metrics: GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0),
                                                          advance: 10, ascent: 8, xHeight: 5, ascender: 7), inset: 0)
        let terminal = await client.snapshot()
        viewport.display(terminal)
        // The right half of 界.
        let point = (x: 145.0, y: Double(terminal.cursorRow * 10 + 5))
        guard let arrows = viewport.arrows(to: point), case .left = arrows.key, arrows.count == 4 else {
            throw Failure("A click on 界 walks \(String(describing: viewport.arrows(to: point))) rather than 4 to the left")
        }
        for _ in 0..<arrows.count { try await client.send(.key(arrows.key)) }
        _ = try await type("X\r", until: "theme %", at: 8, prompts: 6)
        guard await rows().contains("X界abc") else { throw Failure("X wasn't typed before 界: \(await rows())") }
        await client.closeShell()
    }

    /// A shell closes its client however it ends, whether it exits with a failure or a signal ends it.
    private static func runExit(at endpoint: URL) async throws {
        for command in ["exit 3", "kill -9 $$"] {
            let client = await TerminalClient(url: endpoint, id: UUID().uuidString)
            guard await client.actor.attach() else { throw Failure("The client for \(command) did not open its shell") }
            try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change for \(command)")
            try await client.actor.send(.text("\(command)\r"))
            while try await client.actor.nextChange() != .closed {}
            // The app hears the client closed from the main actor.
            let deadline = ContinuousClock.now + .seconds(5)
            while await client.status != .closed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try await expectEqual(client.status, .closed, "The client after \(command)")
        }
    }

    /// A server that gets SIGHUP runs its executable in its own place, and its client resumes the same shell with the
    /// screen it had, then types into it. A server that serves from `file`, whose executable was replaced, gets it from
    /// `update(file:)`, and the file names the server's process throughout.
    private static func runHandoff(at endpoint: URL, directory: URL, file: URL? = nil) async throws {
        let client = await TerminalClient(url: endpoint, id: UUID().uuidString)
        guard await client.actor.attach() else { throw Failure("The client did not open its shell") }
        try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change")
        let seen: @Sendable () async -> String = { await client.actor.snapshot().rows.map(\.text).joined(separator: "\n") }
        // Each line names the shell, its supervisor's parent, which is the server, and a mark only the output shows.
        func report(_ mark: String) async throws -> [pid_t] {
            let file = directory.appending(path: "handoff-\(mark)")
            try await client.actor.send(.text("echo $$ $(ps -o ppid= -p $PPID) > '\(file.path)'; echo \(mark)-$((6*7))\r"))
            try await waiting(for: "the shell to print \(mark)", seen: seen) {
                while !(await client.actor.snapshot().rows.contains { $0.text == "\(mark)-42" }) {
                    try await expectEqual(client.actor.nextChange(), .output, "A change before \(mark)")
                }
            }
            return try String(contentsOf: file, encoding: .utf8).split(separator: " ").compactMap {
                pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        let before = try await report("BEFORE")
        guard before.count == 2 else { throw Failure("The server's process wasn't found") }
        if let file {
            try await expectEqual(update(file), [before[1]], "The processes the file named while the server updated")
        } else if kill(before[1], SIGHUP) != 0 {
            throw Failure("The server's process wasn't found")
        }
        try await waiting(for: "the client to resume its shell", seen: seen) {
            // The prompt can follow the mark.
            var change = try await client.actor.nextChange()
            while change == .output { change = try await client.actor.nextChange() }
            try expectEqual(change, .reconnecting, "The change after SIGHUP")
            while change == .reconnecting { change = try await client.actor.nextChange() }
            try expectEqual(change, .ready(resumed: true), "The change once the client reconnects")
            try await expectEqual(client.actor.nextChange(), .replay, "The change after the resumed ready")
        }
        guard await client.actor.snapshot().rows.contains(where: { $0.text == "BEFORE-42" }) else {
            throw Failure("The replay lost the screen: \(await seen())")
        }
        try expectEqual(try await report("AFTER"), before, "The shell and the server after SIGHUP")
        await client.close()
    }

    /// Updates the server that serves from `file`, and returns every process `process(file:)` named, asked each
    /// millisecond until the update returned.
    private static func update(_ file: URL) async -> Set<pid_t?> {
        await withCheckedContinuation { continuation in
            let updating = DispatchGroup()
            DispatchQueue.global().async(group: updating) { TerminalServer.update(file: file) }
            DispatchQueue.global().async {
                var processes: Set<pid_t?> = []
                repeat { processes.insert(TerminalServer.process(file: file)) }
                while updating.wait(timeout: .now() + .milliseconds(1)) == .timedOut
                continuation.resume(returning: processes)
            }
        }
    }

    /// A client with no ID gets a shell that ends once its socket closes, long before an idle timeout would end it,
    /// and closing the client afterwards opens nothing.
    private static func runWithNoID(at endpoint: URL, token: String, directory: URL) async throws {
        let client = await TerminalClient(url: endpoint)
        guard await client.actor.attach() else { throw Failure("The client with no ID did not open its shell") }
        try await expectEqual(client.actor.nextChange(), .ready(resumed: false), "The first change")
        while !(await client.actor.snapshot().rows.contains { $0.text == "THRUSH-\(token)" }) {
            try await expectEqual(client.actor.nextChange(), .output, "A change before the shell's identity")
        }
        let file = directory.appending(path: "shell.pid")
        try await client.actor.send(.text("echo $$ > '\(file.path)'\r"))
        var pid: pid_t?
        let started = ContinuousClock.now + .seconds(5)
        while pid == nil, ContinuousClock.now < started {
            pid = (try? String(contentsOf: file, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if pid == nil { try await Task.sleep(for: .milliseconds(10)) }
        }
        guard let pid, kill(pid, 0) == 0 else { throw Failure("The shell with no ID did not report a running process") }

        await client.actor.detach()
        let ended = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0, ContinuousClock.now < ended { try await Task.sleep(for: .milliseconds(10)) }
        guard kill(pid, 0) != 0 else { throw Failure("The shell with no ID outlived its socket") }
        let attempts = await client.actor.socketAttempts
        await client.close()
        try await expectEqual(client.actor.status, .closed, "The client once it closes")
        try await expectEqual(client.actor.socketAttempts, attempts, "Sockets opened to close a shell that ended")
    }

    /// Rotates a program that paints only when asked, leaving its latest frame unread at each resize.
    /// The live screen takes each grid where the server answers, so it always equals a fresh replay, and the program
    /// paints at the last grid of each step once the PTY rests, even when it took an earlier one first.
    private static func runResize(at endpoint: URL, token: String, directory: URL) async throws {
        let socket = terminalSocket(at: endpoint, id: UUID().uuidString)
        var live = await ClientActor(size: .init(columns: 80, rows: 24), makeSocket: socket)
        func pump(_ what: String, fileID: String = #fileID, line: Int = #line, until done: () async -> Bool) async throws {
            let client = live
            try await waiting(for: what, seen: {
                let screen = await client.snapshot()
                return "The screen is \(screen.size.columns)x\(screen.size.rows): " +
                    screen.rows.map(\.text).filter { !$0.isEmpty }.joined(separator: " | ")
            }) {
                while !(await done()) {
                    try await expectEqual(client.nextChange(), .output, "The next change", fileID: fileID, line: line)
                }
            }
        }
        func shows(_ text: String, at grid: Terminal.Size? = nil) async -> Bool {
            let snapshot = await live.snapshot()
            return (grid == nil || snapshot.size == grid) && snapshot.rows.contains { $0.text.hasSuffix(text) }
        }
        try await expectEqual(live.nextChange(), .ready(resumed: false), "The first change")
        try await pump("the shell's nonce") { await shows("THRUSH-\(token)") }
        try await live.send(.text("stty -echo && exec /usr/bin/python3 producer.py paint\r"))
        try await pump("the painter's first frame") { await shows(", frame 0") }

        // The second step resizes twice before the first answer.
        let steps: [[Terminal.Size]] = [[.init(columns: 40, rows: 12)],
                                        [.init(columns: 60, rows: 30), .init(columns: 100, rows: 20)],
                                        [.init(columns: 80, rows: 10)]]
        var rows: [String] = []
        for (index, grids) in steps.enumerated() {
            // The PTY takes the last step's last grid once it rests, so the painter waits for it, up to 5 seconds.
            let painted = await live.terminal.size
            try await live.send(.text("paint \(painted.columns)x\(painted.rows)\r"))
            // Let the server parse the frame at the old grid while this client leaves it unread.
            try await Task.sleep(for: .milliseconds(300))
            for grid in grids { try await live.sendResize(to: grid) }
            try await expectEqual(live.terminal.size, painted, "The grid before the server answers")
            let expected = "of \(painted.columns)x\(painted.rows), frame \(index + 1)"
            try await pump("\"\(expected)\" on a \(grids.last!.columns)x\(grids.last!.rows) screen at resize step \(index + 1)") {
                await shows(expected, at: grids.last!)
            }
            rows = await live.snapshot().rows.map(\.text)

            await live.detach()
            live = await ClientActor(size: grids.last!, makeSocket: socket)
            try await expectEqual(live.nextChange(), .ready(resumed: true), "The first change after resize step \(index + 1)")
            try await expectEqual(live.nextChange(), .replay, "The change after ready at resize step \(index + 1)")
            try await expectEqual(live.snapshot().rows.map(\.text), rows, "The replay of the live rows at resize step \(index + 1)")
        }
        try await live.send(.text("done\r"))
        let client = live
        try await waiting(for: "the client to close once the painter ends", seen: { "The client is \(await client.status)." }) {
            while try await client.nextChange() == .output {}
        }
        try await expectEqual(live.status, .closed, "The state after the painter's last output")
        let grids = [Terminal.Size(columns: 80, rows: 24)] + steps.joined()
        try JSONEncoder().encode(["grids": grids.map { "\($0.columns)x\($0.rows)" }, "rows": rows])
            .write(to: directory.appending(path: "client.json"))
    }
}
