import ThrushCore
import ThrushFixtures

struct ShellTransitions: Encodable {
    struct Measurement: Encodable {
        let historyRowsBefore: Int
        let historyRowsAfter: Int
        let timing: Timing
    }

    private static let promptText = "thrush$ "

    let grid: BenchmarkGrid
    let promptFixtureSHA256: String?
    let startNewShell: Measurement
    let prepareForReplay: Measurement

    static func measure() throws -> Self {
        let grid = BenchmarkGrid.desktop
        let fixture = try Recording.load(named: "shell-workflow")
        guard let prompt = fixture.events.first, prompt.name == "Shell prompt" else {
            throw BenchmarkError("Missing shell-workflow PTY prompt.")
        }

        let oldLines = (1...1_016).map { "previous shell output \($0)" }
        let currentLines = (1...31).map { "current shell output \($0)" }
        let oldOutput = Array((oldLines.joined(separator: "\r\n") + "\u{1b}[?25l").utf8)
        let currentOutput = Array(("\r\n" + currentLines.joined(separator: "\r\n") + "\u{1b}[?25l").utf8)
        let retained = oldLines.suffix(1_000)
        let retainedForReplay = retained.dropFirst(8)
        let mixedHistory = Array(retainedForReplay) + [promptText] + currentLines.prefix(7)
        let passes = try (0..<26).map { _ in
            var terminal = Terminal(size: grid.size), startNewShell = Pass(), prepareForReplay = Pass()
            guard terminal.write(oldOutput).isEmpty, terminal.history.count == 992 else {
                throw BenchmarkError("Previous shell requires 992 history rows and 24 occupied screen rows.")
            }
            startNewShell.time { terminal.startNewShell(at: grid.size) }
            try verifyFreshShell(&terminal, history: retained, prompt: prompt)

            guard terminal.write(currentOutput).isEmpty,
                  terminal.history.lazy.map(\.text).elementsEqual(mixedHistory) else {
                throw BenchmarkError("Expected 992 previous-shell rows followed by eight current-shell rows before replay.")
            }
            prepareForReplay.time { terminal.prepareForReplay(at: grid.size) }
            try verifyFreshShell(&terminal, history: retainedForReplay, prompt: prompt)
            return (startNewShell: startNewShell, prepareForReplay: prepareForReplay)
        }.dropFirst()
        return Self(grid: grid, promptFixtureSHA256: fixture.sha256,
                    startNewShell: .init(historyRowsBefore: 992, historyRowsAfter: retained.count,
                                         timing: Timing(passes.map(\.startNewShell))),
                    prepareForReplay: .init(historyRowsBefore: mixedHistory.count, historyRowsAfter: retainedForReplay.count,
                                            timing: Timing(passes.map(\.prepareForReplay))))
    }

    private static func verifyFreshShell(_ terminal: inout Terminal, history: ArraySlice<String>,
                                         prompt: Recording.Event) throws {
        guard terminal.history.lazy.map(\.text).elementsEqual(history) else {
            throw BenchmarkError("Expected \(history.count) previous-shell rows in their original order.")
        }
        guard !terminal.isAlternate, terminal.cursorRow == 0, terminal.cursorColumn == 0, terminal.modes.cursorVisible,
              !terminal.modes.bracketedPaste, terminal.rows.allSatisfy({ $0.text.isEmpty }) else {
            throw BenchmarkError("Shell transition did not restore a fresh screen, cursor and input modes.")
        }
        let reply = terminal.write(prompt.bytes)
        guard reply == prompt.reply else {
            throw BenchmarkError("Shell prompt reply: expected \(Checkpoint.printable(prompt.reply)), "
                                 + "got \(Checkpoint.printable(reply))")
        }
        let drawn = terminal.rows
        guard drawn[0].text == promptText, drawn.dropFirst().allSatisfy({ $0.text.isEmpty }), terminal.cursorRow == 0,
              terminal.cursorColumn == promptText.utf8.count, terminal.modes.bracketedPaste,
              terminal.history.count == history.count else {
            throw BenchmarkError("Recorded shell prompt or its bracketed-paste mode failed after a shell transition.")
        }
    }
}
