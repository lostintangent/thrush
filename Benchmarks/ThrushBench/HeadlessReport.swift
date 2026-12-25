import Foundation

struct HeadlessReport: Encodable {
    let schemaVersion = 2
    let recordedAt = Date()
    let environment: Environment
    let bulk: [BulkText]
    let streams: [StreamTiming]
    let recordings: [RecordingTiming]
    let promptResizes: [ResizeTiming]
    let shellTransitions: ShellTransitions
    let replays: [ReplayTiming]
    let drawings: [DrawingTiming]
    let drags: [DragTiming]
    let accessibleText: AccessibleTextTiming
    let screenText: ScreenTextTiming
    let finds: [FindTiming]
    let backspace: BackspaceTiming
    let commands: CommandTiming
    let localAddresses: [LocalAddressTiming]

    init(environment: Environment) throws {
        self.environment = environment
        bulk = try BulkText.measure()
        streams = try StreamTiming.measure()
        recordings = try RecordingTiming.measure()
        let destinations: [BenchmarkGrid] = [.portrait, .landscape, .desktop]
        guard let log = recordings.first(where: { $0.name == "shell-log" }),
              let vim = recordings.first(where: { $0.name == "vim-resume" }),
              log.resizes.filter({ !$0.alternate }).allSatisfy({ $0.normalHistoryRowsBefore == 1_000 }),
              log.resizes.first(where: \.alternate)?.normalHistoryRowsBefore == 1_000,
              log.resizes.filter({ !$0.alternate }).map(\.to) == destinations,
              vim.resizes.filter(\.alternate).map(\.to) == destinations else {
            throw BenchmarkError("The resize workloads require full shell history and a Vim alternate-screen round trip.")
        }
        promptResizes = try ResizeTiming.atPrompt()
        shellTransitions = try ShellTransitions.measure()
        replays = try ReplayTiming.measure()
        drawings = try DrawingTiming.measure()
        drags = try DragTiming.measure()
        accessibleText = try AccessibleTextTiming.measure()
        screenText = try ScreenTextTiming.measure()
        finds = try FindTiming.measure()
        backspace = try BackspaceTiming.measure()
        commands = try CommandTiming.measure()
        localAddresses = try LocalAddressTiming.measure()
    }

    func printTables() {
        environment.printLoad()
        table(["Writing", "Grid", "MiB/s"] + times(), bulk.map { sample in
            let history = "full \(sample.historyLimit / 1_000)k history"
            let name = "ASCII" + (sample.fullHistory ? ", " + history : "") + (sample.readerCopy ? ", copy held" : "")
            return [name, sample.grid, rate(sample.receiveMiBPerSecond)] + cells(sample.chunk)
        } + streams.map { [$0.workload, $0.grid, rate($0.receiveMiBPerSecond)] + cells($0.chunk) }
          + recordings.map { [$0.name, $0.grid, rate($0.receiveMiBPerSecond)] + cells($0.write) })
        table(["Resize", "Screen", "From → to", "Active history", "Normal history"] + times(),
              (recordings.map { ($0.name, $0.resizes) } + [("zsh prompt", promptResizes)]).flatMap { name, resizes in
                  resizes.map { [name, $0.alternate ? "alternate" : "normal", "\($0.from) → \($0.to)", $0.historyRowsBefore,
                                 $0.normalHistoryRowsBefore] + cells($0.timing) }
              })
        table(["Shell transition", "Grid", "History"] + times(), [
            ("Start new shell", shellTransitions.startNewShell), ("Prepare for replay", shellTransitions.prepareForReplay),
        ].map { [$0, shellTransitions.grid, "\($1.historyRowsBefore) → \($1.historyRowsAfter)"] + cells($1.timing) })
        table(["Replay", "Grid", "History", "Bytes"] + times(),
              replays.map { [$0.screen, $0.grid, $0.historyRows, $0.replayBytes] + cells($0.timing) })
        table(["Drawing", "Grid", "Quads", "Glyphs", "Links"] + times("cold ") + times("warm "), drawings.map {
            [$0.screen, $0.grid, $0.quads, $0.glyphs, $0.foundLinks] + cells($0.cold) + cells($0.warm)
        })
        table(["Drag on the linked log", "Grid", "Moves", "Drawn", "Most rows built"] + times(),
              drags.map { [$0.gesture, $0.grid, $0.moves, $0.drawn, $0.mostRowsBuilt] + cells($0.move) })
        table(["Reading the screen", "Screen", "Grid", "Lines", "UTF-16 units"] + times(), [
            ["Accessible text", accessibleText.screen, accessibleText.grid, accessibleText.lines, accessibleText.units]
                + cells(accessibleText.build),
            ["Screen text", screenText.screen, screenText.grid, screenText.lines, screenText.units]
                + cells(screenText.read),
        ])
        table(["Find in shell-log", "Grid", "Matches"] + times() + times("closed "),
              finds.map { [$0.workload, $0.grid, $0.matches] + cells($0.find) + cells($0.closed) })
        table(["Erasing a command", "Grid", "Keys"] + times("fading ") + times("plain "),
              [[backspace.workload, backspace.grid, backspace.keys] + cells(backspace.fading) + cells(backspace.plain)])
        table(["Marked session", "Grid", "Count"] + times(), [
            ["Jumps", commands.grid, commands.jumps] + cells(commands.jump),
            ["Selections", commands.grid, commands.selections] + cells(commands.select),
            ["Moves beside a long build", commands.grid, commands.hovers] + cells(commands.hover),
            ["Reads of every command", commands.grid, commands.listed] + cells(commands.readSession),
            ["Reads of a long build", commands.grid, commands.buildLines] + cells(commands.readBuild),
        ])
        table(["Local addresses", "Grid", "Listed"] + times(),
              localAddresses.map { [$0.workload, $0.grid, $0.listed] + cells($0.read) })
    }

    private func rate(_ mebibytesPerSecond: Double) -> String { String(format: "%.2f", mebibytesPerSecond) }

    /// The headings of the columns `cells` fills.
    private func times(_ action: String = "") -> [String] { ["\(action)p50 µs", "\(action)p95 µs", "\(action)instructions"] }

    private func cells(_ timing: Timing?) -> [Any] {
        guard let timing else { return ["", "", ""] }
        return [timing.p50Nanoseconds, timing.p95Nanoseconds].map { String(format: "%.3f", Double($0) / 1e3) }
            + [timing.instructions.map(String.init) ?? ""]
    }

    /// Prints rows under their headings, each column as wide as its widest cell. A column with nothing in it, such as
    /// instructions the system doesn't count, is left out.
    private func table(_ headings: [String], _ rows: [[Any]]) {
        let lines = [headings] + rows.map { $0.map { "\($0)" } }
        let columns = headings.indices.filter { column in lines.dropFirst().contains { !$0[column].isEmpty } }
        let widths = columns.map { column in lines.map { $0[column].count }.max()! }
        print()
        for line in lines {
            print(zip(columns, widths).map { column, width in
                let padding = String(repeating: " ", count: width - line[column].count)
                return column == 0 ? line[column] + padding : padding + line[column]
            }.joined(separator: "   "))
        }
    }
}
