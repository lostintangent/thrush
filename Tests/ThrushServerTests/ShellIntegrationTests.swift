#if os(macOS)
import Foundation
import Synchronization
import Testing
import Thrush

/// A shell that takes the server's script, with startup files a script could trip on: ones that break autoload in zsh, or
/// set -u and take the script's working names in bash. zsh's prompt takes two lines.
struct ScriptedShell: CustomTestStringConvertible {
    let path: String
    /// A bash's version, such as 302 for the 3.2 that macOS has.
    var bash: Int?
    var testDescription: String { path }
    /// bash shows the PS0 that marks a command's start from 4.4, and its line editor turns on bracketed paste from 5.1.
    var marksCommands: Bool { bash.map { $0 >= 404 } ?? true }
    var bracketsPaste: Bool { bash.map { $0 >= 501 } ?? true }
    private var startup: [String: String] {
        bash == nil ? [".zshenv": "fpath=()\nalias autoload=false\nsetopt nounset\n", ".zshrc": "PROMPT=$'%m\\n%# '\n"]
            : [".bashrc": "set -u\nunset HOSTNAME\nreadonly s=1 p=x\ndeclare -i c=0\n"]
    }

    static let zsh = ScriptedShell(path: "/bin/zsh")
    /// zsh, the bash 3.2 that macOS has and, on a Mac that has it, Homebrew's bash.
    static let all = [zsh, .init(path: "/bin/bash", bash: 302)]
        + ["/opt/homebrew/bin/bash", "/usr/local/bin/bash"].filter(FileManager.default.isExecutableFile).prefix(1)
            .map { .init(path: $0, bash: 501) }

    /// Runs `test` on a server that keeps one of this shell.
    func serve(startup lines: String = "", _ test: (ServerProcess) async throws -> Void) async throws {
        try await ServerProcess.run("--limit", "1", shell: path) { server in
            for (file, text) in startup {
                try (text + lines).write(to: server.home.appending(path: file), atomically: true, encoding: .utf8)
            }
            try await test(server)
        }
    }
}

/// A shell reports the folder it starts in and each it moves to, even one whose name has to be percent-encoded.
@Test(arguments: ScriptedShell.all)
func aShellReportsItsFolder(shell: ScriptedShell) async throws {
    try await shell.serve { server in
        let next = server.work.appending(path: "a b%é#?")
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: false)
        let client = await server.client()
        try await client.actor.open()
        try await client.actor.read { _ in await client.workingDirectory?.path == server.work.path }
        try await client.actor.type("cd '\(next.path)'\r")
        try await client.actor.read { _ in await client.workingDirectory?.path == next.path }
        await client.close()
    }
}

/// A client hears which program its shell runs, one that comes back to it included, and when the shell is back at its
/// prompt. A script goes by its own name, and a program that only reads one by the program's. A server that's full never
/// ends a shell with a running program to make room for another.
@Test(arguments: ScriptedShell.all)
func aShellNamesItsRunningProgram(shell: ScriptedShell) async throws {
    // The program makes no change, so each look types a space, whose echo brings in what the server said before it.
    func expectProgram(_ program: String?, in client: TerminalClient, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitFor("The program must be \(program ?? "none").", sourceLocation: sourceLocation) {
            try await Task.sleep(for: .milliseconds(150))
            try await client.actor.type(" ")
            while try await client.actor.nextChange() != .output {}
            return await client.program == program
        }
    }
    try await shell.serve { server in
        // Once it can remove `awake`, the script runs tail in its place, which only reads the script and writes nothing.
        let script = server.work.appending(path: "nap"), awake = server.work.appending(path: "awake")
        try "#!/bin/bash\nuntil rm awake 2>/dev/null; do sleep 0.1; done\nexec tail -n0 -f nap\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let id = UUID().uuidString, first = await server.client(id: id)
        try await first.actor.open()
        // The subshell holds the forked shell in front before the exec, so the server sees it, and in bash the script
        // then runs as bash under the same ID.
        try await first.actor.type("(sleep 0.3; exec ./nap)\r")
        try await expectProgram("nap", in: first)

        await first.actor.detach()
        // Let the server hear the first client leave, so its shell is the one to end when another client asks for room.
        try await Task.sleep(for: .milliseconds(300))
        let other = await server.client()
        await other.actor.attach()
        #expect(try await other.actor.nextChange() == .reconnecting)
        try await waitFor("The other client must hear that the server is full.") { await other.status == .full }
        await other.actor.detach()

        try Data().write(to: awake)
        try await waitFor("The script must run tail.") { !FileManager.default.fileExists(atPath: awake.path) }
        try await Task.sleep(for: .milliseconds(300))
        let second = await server.client(id: id)
        try await second.actor.open(resumed: true)
        // The answer to a resize brings in the program after the replay, with no input to make the server look.
        try await second.actor.sendResize(to: .init(columns: 100, rows: 30))
        #expect(try await second.actor.nextChange() == .output)
        #expect(await second.program == "tail")
        try await second.actor.type("\u{3}")
        try await expectProgram(nil, in: second)

        // A program that starts after the server last looked and writes nothing, as one can on a busy Mac, is still heard.
        try await second.actor.type("sleep 0.3; tail -n0 -f nap\r")
        try await Task.sleep(for: .seconds(1))
        try await second.actor.sendResize(to: .init(columns: 90, rows: 30))
        try await second.actor.read { $0.size.columns == 90 }
        #expect(await second.program == "tail")
        await second.close()
    }
}

/// A client types its command once, at the first prompt of the shell it starts. A shell whose line editor turns on
/// bracketed paste or whose prompt has a mark gets it then, and the client waits out one that has neither.
@Test(arguments: ScriptedShell.all.map { ($0, true) } + ScriptedShell.all.dropFirst().map { ($0, false) })
func aClientsCommandRunsAtTheFirstPrompt(shell: ScriptedShell, marked: Bool) async throws {
    // A startup file of bash's can replace the PROMPT_COMMAND that marks its prompt.
    try await shell.serve(startup: marked ? "" : "PROMPT_COMMAND=true\n") { server in
        let waits = !marked && !shell.bracketsPaste, command = "echo ran-$((6*7))", waited = Mutex(false)
        let url = server.url()
        // Where the shell should show its line editor, the wait outlasts any shell's start. The grid leaves a prompt that
        // names a long host room for the command on its row.
        let client = await ClientActor(size: .init(columns: 200, rows: 24), command: command, sleep: {
            try await Task.sleep(for: waits ? $0 : .seconds(30))
            waited.withLock { $0 = true }
        }, makeSocket: { URLSession.shared.webSocketTask(with: TerminalClient.socketURL(url, id: "shell", size: $0)!) })
        try await client.open()
        let echoes = try await client.read(until: "ran-42").lines.filter { $0.hasSuffix(command) }
        #expect(echoes.count == 1 && echoes[0] != command, "The command must show once, after its prompt")
        #expect(waited.withLock { $0 } == waits)
        try await client.type("echo stayed-$((6*7))\r")
        try await client.read(until: "stayed-42")
        await client.closeShell()
    }
}

/// A shell marks each command's prompt, where its output starts and how it ended, so a failed command's prompt says so
/// and the app hears each command. Output with no newline at its end keeps its row, and ⌃L takes the prompt's mark to the
/// top with it, where the next command's end lands.
@Test(arguments: ScriptedShell.all)
func aShellMarksItsCommands(shell: ScriptedShell) async throws {
    try await shell.serve { server in
        let client = await server.client(), heard = Mutex<[String]>([])
        await MainActor.run {
            client.onCommandStart = { heard.withLock { $0.append("start") } }
            client.onCommandEnd = { status in heard.withLock { $0.append("end \(status ?? -1)") } }
        }
        try await client.actor.open()
        // Each command goes once the line editor has drawn the prompt after the last, so the terminal won't echo it.
        func type(_ command: String, until prompts: Int) async throws -> [Terminal.Row] {
            try await client.actor.type(command)
            return try await client.actor.read {
                $0.rows.count { $0.mark?.isPrompt == true } == prompts && $0.prompt != nil && $0.cursorColumn > 0
            }.rows
        }
        for (prompts, command) in ["", "false\r", "true\r"].enumerated() { _ = try await type(command, until: prompts + 1) }
        var rows = try await type("printf x\r", until: 4)
        #expect(rows.compactMap(\.mark) == (shell.marksCommands
            ? [.prompt(status: 1), .prompt(status: 0), .prompt(status: 0), .output, .prompt(status: nil)]
            : Array(repeating: .prompt(status: nil), count: 4)))
        let prompt = try #require(rows.lastIndex { $0.mark != nil })
        #expect(rows[prompt - 1].text.hasPrefix("x") && !rows[prompt].text.hasPrefix("x"))
        // The app reads the same commands back, each with its output and status.
        let read = await client.commands(last: 9)
        #expect(read.map(\.status) == (shell.marksCommands ? [1, 0, 0] : []))
        #expect(read.map { $0.output.prefix(1) } == (shell.marksCommands ? ["", "", "x"] : []))
        let events = shell.marksCommands ? ["start", "end 1", "start", "end 0", "start", "end 0"] : []
        try await waitFor("The app must hear \(events).") { heard.withLock { $0 } == events }
        // The client says the shell waits at its prompt only where it marks its commands, and not while one runs. The
        // client reads no more output until the next read, so sleep's end can't overtake the check.
        try await waitFor("The client must say whether the shell waits at its prompt.") {
            await MainActor.run { client.isAtPrompt } == shell.marksCommands
        }
        try await client.actor.type("sleep 1\r")
        if shell.marksCommands {
            _ = try await client.actor.read { $0.commandRunning }
            try await waitFor("The client must say the shell doesn't wait at its prompt while sleep runs.") {
                await MainActor.run { !client.isAtPrompt }
            }
        }
        _ = try await type("", until: 5)
        try await waitFor("The client must say whether the shell waits at its prompt again.") {
            await MainActor.run { client.isAtPrompt } == shell.marksCommands
        }
        _ = try await type("\u{c}", until: 1)
        rows = try await type("false\r", until: 2)
        #expect(rows[0].mark == .prompt(status: shell.marksCommands ? 1 : nil))
        await client.close()
    }
}

/// A zsh prompt of two lines, the first 53 columns wide, under three lines of output that must stay as they are while zsh
/// draws the prompt again for each new width.
private enum WidePrompt {
    static let line = String(repeating: "=", count: 50) + "top"

    /// The command that sets the prompt, which runs `before` each time it draws, and prints the output.
    static func command(before: String = "") -> String {
        "setopt prompt_subst; PROMPT='\(before)'\"$(printf '=%.0s' {1..50})top\"$'\\n%# '; print -l out-{1..3}\r"
    }

    /// Whether `terminal` shows the output once, with one whole prompt below it.
    static func isWhole(in terminal: Terminal) -> Bool {
        let lines = terminal.lines, columns = terminal.size.columns
        let prompt = columns < line.count ? [String(line.prefix(columns)), String(line.dropFirst(columns)), "%"] : [line, "%"]
        guard let first = lines.lastIndex(of: "out-1") else { return false }
        return terminal.prompt != nil && terminal.cursorColumn > 0
            && lines[first...].prefix { !$0.isEmpty } == ["out-1", "out-2", "out-3"] + prompt
    }
}

/// zsh draws its whole prompt again when the grid resizes, moving up the rows it took at the old width. It still shows
/// once, as the grid narrows, in a fresh client's replay and as that client widens it.
@Test func aPromptShowsOnceAsTheGridResizes() async throws {
    try await ScriptedShell.zsh.serve { server in
        let id = UUID().uuidString, first = await ClientActor(url: server.url(), id: id)
        try await first.open()
        try await first.type(WidePrompt.command())
        try await first.read(until: WidePrompt.isWhole)
        let narrow = Terminal.Size(columns: 40, rows: 24)
        try await first.sendResize(to: narrow)
        let screen = try await first.read { $0.size == narrow && WidePrompt.isWhole(in: $0) }
        await first.detach()

        let second = await ClientActor(url: server.url(), id: id)
        try await second.sendResize(to: narrow)
        try await second.open(resumed: true)
        #expect(await second.snapshot().lines == screen.lines)
        try await second.sendResize(to: .init(columns: 80, rows: 24))
        try await second.read { $0.size.columns == 80 && WidePrompt.isWhole(in: $0) }
        await second.closeShell()
    }
}

/// A split's motion resizes the grid every frame, and zsh moves up by the rows its prompt took at the last grid it heard.
/// So the terminal takes a grid only with the program, and the prompt still shows once after bursts of them, though it
/// takes 400 ms to draw, as one that reads a big repository can.
@Test func aPromptShowsOnceAfterBurstsOfGrids() async throws {
    try await ScriptedShell.zsh.serve { server in
        let client = await ClientActor(url: server.url())
        try await client.open()
        try await client.type(WidePrompt.command(before: "$(sleep 0.4)"))
        try await client.read(until: WidePrompt.isWhole)
        // The view reads output as it comes, while the motion resizes.
        let reader = Task { while (try? await client.nextChange()) != nil {} }
        for (from, to) in [(80, 40), (40, 80), (80, 40), (40, 80)] {
            // 0.7 s at 120 Hz, eased in and out as a split's motion is.
            for frame in 1...84 {
                let t = Double(frame) / 84, eased = t * t * (3 - 2 * t)
                try await client.sendResize(to: .init(columns: from + Int((Double(to - from) * eased).rounded()), rows: 24))
                try await Task.sleep(for: .milliseconds(8))
            }
            try await waitFor("The grid must be \(to) columns wide.") { await client.terminal.size.columns == to }
            // zsh echoes a key only once it has drawn for each grid it heard.
            for (key, line) in [("x", "% x"), ("\u{7f}", "%")] {
                try await client.type(key)
                try await waitFor("zsh must draw for the last grid.") { await client.terminal.lines.last { !$0.isEmpty } == line }
            }
            let terminal = await client.terminal
            #expect(WidePrompt.isWhole(in: terminal), "From \(from) to \(to) columns the screen shows \(terminal.lines)")
        }
        reader.cancel()
        await client.closeShell()
    }
}

/// zsh marks where its command line starts, once in each prompt and in one a theme's own hook builds. So a click there
/// walks its cursor by character, past a wide one, and the next key types there.
@Test func aClickWalksToACharacterOnTheCommandLine() async throws {
    try await ScriptedShell.zsh.serve { server in
        let client = await ClientActor(url: server.url())
        try await client.open()
        // Types `text`, then returns the column the command line starts in once `prompts` prompts show and the cursor's row
        // reads `line` with the cursor at `column`. It's nil where the shell marked no start on that row.
        func type(_ text: String, until line: String, at column: Int, prompts: Int) async throws -> Int? {
            try await client.type(text)
            let terminal = try await client.read {
                $0.lines[$0.cursorRow] == line && $0.cursorColumn == column
                    && $0.rows.count { $0.mark?.isPrompt == true } == prompts
            }
            return terminal.commandLineStart.flatMap {
                $0.row == terminal.history.count + terminal.cursorRow ? $0.column : nil
            }
        }
        let count = "print marks=$(print -rn -- $PS1 | tr -cd '\\007' | wc -c | tr -d ' ')\r"
        for (prompts, command) in ["", "true\r", count].enumerated() {
            #expect(try await type(command, until: "%", at: 2, prompts: prompts + 1) == 2)
        }
        #expect(await client.terminal.lines.contains("marks=1"))
        // A theme's hook builds the prompt after the script's has run, until the script's runs last again.
        let theme = "__theme() { PS1='theme %# ' }; precmd_functions+=(__theme)\r"
        #expect(try await type(theme, until: "theme %", at: 8, prompts: 4) == nil)
        #expect(try await type("true\r", until: "theme %", at: 8, prompts: 5) == 8)
        #expect(try await type("echo 界abc", until: "theme % echo 界abc", at: 18, prompts: 5) == 8)

        var viewport = Viewport()
        viewport.layout(height: 240, metrics: GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0),
                                                          advance: 10, ascent: 8, xHeight: 5, ascender: 7), inset: 0)
        let terminal = await client.snapshot()
        viewport.display(terminal)
        // The right half of 界, four characters back.
        let arrows = try #require(viewport.arrows(to: (x: 145, y: Double(terminal.cursorRow * 10 + 5))))
        #expect(arrows.count == 4)
        for _ in 0..<arrows.count { try await client.send(.key(arrows.key)) }
        _ = try await type("X\r", until: "theme %", at: 8, prompts: 6)
        #expect(await client.terminal.lines.contains("X界abc"))
        await client.closeShell()
    }
}
#endif
