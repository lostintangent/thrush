import ThrushCore

extension StreamTiming {
    /// jest's watch mode reruns a project's tests inside one `npm test`, erasing the screen and history before each run
    /// with `2J 3J H`, then printing 40 lines of results, more than the screen holds. Marked, the shell's integration
    /// has marked `npm test` as a command, so each erase moves where the command starts. Unmarked, the same output
    /// comes without marks. A client writes each run as it arrives. Marked, the running command's output must be the
    /// last run's, and unmarked there must be no command.
    static func watchReruns(marked: Bool) throws -> StreamTiming {
        var output = Array((marked ? "\u{1b}]133;A\u{7}$ npm test\r\n\u{1b}]133;C\u{7}" : "$ npm test\r\n").utf8)
        var writes: [Range<Int>] = []
        for run in 1...500 {
            var text = "\u{1b}[2J\u{1b}[3J\u{1b}[H"
            for suite in 1...38 {
                text += " \u{1b}[32mPASS\u{1b}[0m src/suite\(suite).test.ts (\(suite % 7 + 1) ms) run \(run)\r\n"
            }
            text += "\r\n\u{1b}[1mTests:\u{1b}[0m \u{1b}[32m38 passed\u{1b}[0m, 38 total, run \(run)\r\n"
            writes.append((writes.isEmpty ? 0 : output.count)..<(output.count + text.utf8.count))
            output += text.utf8
        }
        return try StreamTiming("Watch reruns, " + (marked ? "marked" : "unmarked"), output: output,
                                writes: writes.map { output[$0] }, reads: ()) { _, _ in } check: { terminal, _ in
            let commands = terminal.commands(last: 9)
            let ran = commands.count == 1 && commands[0].isRunning
                && commands[0].output.hasPrefix(" PASS src/suite1.test.ts (2 ms) run 500\n")
                && commands[0].output.hasSuffix("\nTests: 38 passed, 38 total, run 500")
            guard marked ? ran : commands.isEmpty else {
                throw BenchmarkError("A marked watch run must read as the last run's output, and an unmarked one as none.")
            }
        }
    }
}
