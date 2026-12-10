import Dispatch
import ThrushCore
import ThrushFixtures

/// The replay a reader gets when it attaches, reconnects or falls behind, timed on screens with history.
///
/// A replay takes milliseconds, and a shared Mac moves that by several percent, so each screen also reports
/// the fewest instructions one replay retired, which stays within 0.02% from run to run.
struct ReplayTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let historyRows: Int
    let replayBytes: Int
    let measuredPasses: Int
    let timing: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> [ReplayTiming] {
        let output = linkedOutput()
        let links = try [BenchmarkGrid.desktop, .portrait].map { grid in
            var terminal = Terminal(size: grid.size)
            guard terminal.write(output).isEmpty, terminal.history.count == 1_000 else {
                throw BenchmarkError("The links screen at \(grid) must fill 1000 history rows without a reply.")
            }
            return try measure(terminal, screen: "links")
        }
        var client = Terminal(size: BenchmarkGrid.desktop.size)
        guard client.write(CommandTiming.markedSession()).isEmpty, client.history.count == 1_000 else {
            throw BenchmarkError("The marked session at \(BenchmarkGrid.desktop) must fill 1000 history rows without a reply.")
        }
        let marked = try measure(client, screen: "marked session")
        let log = try measure(finalScreen(of: Recording.load(named: "shell-log")), screen: "shell-log")
        let limit = Terminal.historyLimits.upperBound
        var build = Terminal(size: .init(columns: 200, rows: 50), historyLimit: limit)
        guard build.write(buildOutput()).isEmpty, build.history.count == limit else {
            throw BenchmarkError("The full history at 200×50 must fill \(limit) history rows without a reply.")
        }
        return links + [marked, log, try measure(build, screen: "full history")]
    }

    private static func measure(_ terminal: Terminal, screen: String) throws -> ReplayTiming {
        let grid = BenchmarkGrid(columns: terminal.size.columns, rows: terminal.size.rows)
        let replay = terminal.replay()
        // A terminal resumed from the replay must hold what the live one holds. The replay gives a link
        // without an id an id of its own, which the comparison allows.
        var resumed = Terminal(size: terminal.size, palette: terminal.palette, historyLimit: terminal.history.limit)
        _ = resumed.write(replay)
        let live = Checkpoint(terminal, name: screen, includesHistory: true)
        if let first = ConformanceCase.differences([Checkpoint(resumed, name: screen, includesHistory: true)],
                                                   from: [live]).first {
            throw BenchmarkError("A terminal resumed from the \(screen) replay at \(grid) differs: \(first)")
        }

        let measured = 25
        var times: [UInt64] = []
        var fewest = UInt64.max
        for _ in 0..<measured {
            let before = instructionsRetired()
            let start = DispatchTime.now().uptimeNanoseconds
            let bytes = terminal.replay()
            times.append(DispatchTime.now().uptimeNanoseconds - start)
            if let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            guard bytes == replay else { throw BenchmarkError("The \(screen) replay at \(grid) changed between passes.") }
        }
        return ReplayTiming(screen: screen, grid: grid, historyRows: terminal.history.count,
                            replayBytes: replay.count, measuredPasses: measured, timing: Timing(times),
                            instructions: fewest == .max ? nil : fewest)
    }

    /// A recording's last screen, held to the reference's last checkpoint.
    private static func finalScreen(of fixture: Recording) throws -> Terminal {
        var terminal = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
        for event in fixture.events {
            event.applyReady(to: &terminal)
            if let palette = event.palette { terminal.palette = palette }
            if let resize = event.resize { terminal.resize(to: .init(columns: resize.columns, rows: resize.rows)) }
            _ = terminal.write(event.bytes)
        }
        guard let last = fixture.events.last, last.checkpoint != nil, terminal.history.count > 0 else {
            throw BenchmarkError("\(fixture.name) must end on a checkpoint with history.")
        }
        try last.verify(terminal)
        return terminal
    }

    /// A build in color, as a wide window keeps it: compiler errors with paths, source, passing tests and the
    /// compiler's progress with wide characters, enough to fill the most history an app can keep.
    private static func buildOutput() -> [UInt8] {
        var output = ""
        for line in 0..<(Terminal.historyLimits.upperBound + 49) {
            let text = switch line % 4 {
            case 0: "\u{1b}[1m/Users/thrush/src/thrush/Sources/ThrushCore/Viewport/RowBuilder.swift:\(line % 900):"
                + "\(line % 80): \u{1b}[31merror:\u{1b}[0m\u{1b}[1m cannot find 'value\(line)' in scope\u{1b}[0m"
            case 1: "    let key = Key(generation: row.generation, columns: count, selection: range, links: marks)"
            case 2: "\u{1b}[32m✔\u{1b}[0m Test \"Draws the row \(line) as it was\" passed after 0.0\(line % 10) seconds."
            default: "[\(line)/12000] Compiling ThrushCore Replay.swift, Terminal.swift, Cell.swift, Screen.swift (中文)"
            }
            output += text + "\r\n"
        }
        return Array((output + "thrush$ ").utf8)
    }

    /// `ls --hyperlink` listings whose names link to their files, and compiler diagnostics whose links to a
    /// line run past the edge of an 80-column row. Neither tool gives its links an id.
    private static func linkedOutput() -> [UInt8] {
        let host = "file://thrush.local"
        let directory = "/Users/thrush/src/thrush/Sources/ThrushCore/"
        let names = ["Functions", "Input", "Parser", "Screen", "Replay.swift", "Terminal.swift", "Cell.swift",
                     "Resize.swift", "Rotation.swift", "Links.swift", "Palette.swift", "Pasteboard.swift"]
        func link(_ uri: String, _ text: String) -> String { "\u{1b}]8;;\(uri)\u{1b}\\\(text)\u{1b}]8;;\u{1b}\\" }
        var output = ""
        for line in 0..<1_100 {
            if line % 5 == 4 {
                let path = directory + "Functions/GraphicsRendition.swift"
                output += link(host + path, "\(path):\(line):9") + ": \u{1b}[1;35mwarning:\u{1b}[0m "
                    + "\u{1b}[1mvariable 'style' was never mutated\u{1b}[0m"
            } else {
                for entry in 0..<4 {
                    let name = names[(line * 4 + entry) % names.count]
                    let color = name.contains(".") ? "" : "\u{1b}[1;34m"
                    output += color + link(host + directory + name, name) + (color.isEmpty ? "" : "\u{1b}[0m")
                    if entry < 3 { output += String(repeating: " ", count: 20 - name.count) }
                }
            }
            output += "\r\n"
        }
        return Array((output + "thrush$ ").utf8)
    }
}
