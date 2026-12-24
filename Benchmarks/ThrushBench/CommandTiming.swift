import ThrushCore

/// A person reads back through a shell session whose shell marks each command's prompt, output and exit status, at
/// 200 × 60 with 1,000 rows of history. They jump from the latest command to the oldest and back to the latest, and
/// at each command on the way back they select its output. Each jump and each selection draws the frame. Then a build
/// prints 9,990 lines, and they move the pointer down the padding beside the middle of its output, a row each move,
/// where its bar shows. Each move draws the frame. Last, an app reads every command the session left, with its output
/// and exit status, then the build's.
struct CommandTiming: Encodable {
    let grid = BenchmarkGrid.window
    let commands: Int
    let jumps: Int
    let selections: Int
    let jump: Timing
    let select: Timing
    let buildLines: Int
    let hovers: Int
    let hover: Timing
    let listed: Int
    let readSession: Timing
    let readBuild: Timing

    static func measure() throws -> CommandTiming {
        var client = Terminal(size: BenchmarkGrid.window.size)
        guard client.write(markedSession()).isEmpty, client.history.count == 1_000 else {
            throw BenchmarkError("The marked session must fill 1000 history rows without a reply.")
        }
        let snapshot = client.snapshot()
        let commands = (0..<snapshot.rowCount).filter { snapshot.row(atAbsoluteIndex: $0).mark?.isPrompt == true }
        // Going up stops at every command above the screen. Going down stops at each again but the oldest, then at
        // the latest screen, and every stop selects the output of the command at the top.
        let above = commands.filter { $0 < snapshot.history.count }.count
        let top = GridMetrics.window.point(0, 0, across: 0.5)
        let passes = try (0..<28).map { _ in
            var viewport = Viewport(showing: snapshot), jumps = Pass(), selections = Pass()
            viewport.draw()
            // A jump with Reduce Motion goes straight to where the command lands.
            func jump(older: Bool) throws {
                try jumps.time {
                    guard let target = viewport.landOnCommand(older: older) else {
                        throw BenchmarkError("A pass through the marked session must stop at \(above) commands each way.")
                    }
                    viewport.scroll(to: target)
                    viewport.land()
                    viewport.draw()
                }
            }
            func select() throws {
                try selections.time {
                    viewport.selection = viewport.output(at: top)
                    guard viewport.selection != nil else {
                        throw BenchmarkError("Each stop on the way back must select its command's output.")
                    }
                    viewport.draw()
                }
            }
            for _ in 0..<above { try jump(older: true) }
            guard above > 100, viewport.landOnCommand(older: true) == nil else {
                throw BenchmarkError("The way up must end at the oldest of the marked session's \(above) commands.")
            }
            try select()
            for _ in 0..<above {
                try jump(older: false)
                try select()
            }
            guard viewport.landOnCommand(older: false) == nil else {
                throw BenchmarkError("The way back must end at the latest screen.")
            }
            return (jumps: jumps, selections: selections)
        }.dropFirst(3)
        let build = buildLog(), hover = try hoverBuild(build)
        // The prompt the shell waits at isn't a command.
        let listed = commands.count - 1
        let readSession = try Timing(warmups: 3, passes: 25) { pass in
            let read = pass.time { snapshot.commands(last: listed) }
            guard read.count == listed, read.last?.output.hasSuffix("seconds.") == true,
                  read.allSatisfy({ $0.status != nil && !$0.output.isEmpty }) else {
                throw BenchmarkError("The read must list each of the marked session's \(listed) commands as it ended.")
            }
        }
        let readBuild = try Timing(warmups: 3, passes: 25) { pass in
            let read = pass.time { build.commands(last: 1) }
            guard read.first?.status == 2, read.first?.output.count(where: { $0 == "\n" }) == buildLines - 1 else {
                throw BenchmarkError("The read must give the build's status and all its lines.")
            }
        }
        return CommandTiming(commands: commands.count, jumps: 2 * above, selections: above + 1,
                             jump: Timing(passes.map(\.jumps)), select: Timing(passes.map(\.selections)),
                             buildLines: buildLines, hovers: BenchmarkGrid.window.rows, hover: hover, listed: listed,
                             readSession: readSession, readBuild: readBuild)
    }

    private static let buildLines = 9_990

    /// A build that printed 9,990 lines under one prompt and failed.
    private static func buildLog() -> Terminal {
        var build = Terminal(size: BenchmarkGrid.window.size, historyLimit: Terminal.historyLimits.upperBound)
        var log = "\u{1b}]133;A\u{7}$ make\r\n\u{1b}]133;C\u{7}"
        for line in 0..<buildLines { log += "cc -c Sources/module\(line).c -o .build/module\(line).o\r\n" }
        _ = build.write(Array((log + "\u{1b}]133;D;2\u{7}\u{1b}]133;A\u{7}$ ").utf8))
        return build.snapshot()
    }

    /// The pointer moves down the padding beside the middle of a long build's output, in the Mac's padding, where the
    /// bar fits. Every move must find the build.
    private static func hoverBuild(_ build: Terminal) throws -> Timing {
        let grid = BenchmarkGrid.window, metrics = GridMetrics.macWindow
        let (width, height) = metrics.canvas(for: grid.size)
        return try Timing(warmups: 3, passes: 25) { pass in
            var viewport = Viewport()
            viewport.layout(height: height, metrics: metrics, inset: 0)
            viewport.display(build)
            viewport.scroll(by: buildLines / 2 * metrics.rowHeightPixels - viewport.position)
            _ = viewport.frame(width: width, height: height, theme: .dark)
            for row in 0..<grid.rows {
                let point = (x: Double(metrics.x(0)) / 2, y: metrics.point(row, 0, across: 0).y)
                let found = pass.time {
                    let found = viewport.hoverCommand(at: point)
                    _ = viewport.frame(width: width, height: height, theme: .dark)
                    return found
                }
                guard found else {
                    throw BenchmarkError("A move beside row \(row) of the build's output must find the build.")
                }
            }
        }
    }

    /// `swift test` runs from a shell whose integration marks them, unless not `marked`, with one to eleven lines of
    /// output each, and every seventh failing.
    static func markedSession(marked: Bool = true) -> [UInt8] {
        func mark(_ code: String) -> String { marked ? "\u{1b}]133;\(code)\u{7}" : "" }
        let prompt = mark("A") + "\u{1b}[34m~/thrush\u{1b}[0m \u{1b}[32m❯\u{1b}[0m " + mark("B")
        var output = ""
        for command in 0..<300 {
            output += prompt + "swift test --filter Case\(command)\r\n" + mark("C")
            for line in 0...(command % 11) {
                output += "Test Case\(command).test\(line)() passed after 0.\(line)01 seconds.\r\n"
            }
            output += mark("D;\(command % 7 == 6 ? 1 : 0)")
        }
        return Array((output + prompt).utf8)
    }
}
