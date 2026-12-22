import Dispatch
import ThrushCore

/// A person reads back through a shell session whose shell marks each command's prompt, output and exit status, at
/// 200 × 60 with 1,000 rows of history. They jump from the latest command to the oldest and back to the latest, and
/// at each command on the way back they select its output. Each jump and each selection draws the frame. Then a build
/// prints 9,990 lines, and they move the pointer down the padding beside the middle of its output, a row each move,
/// where its bar shows. Each move draws the frame. The report gives p50 and p95 for one jump, one selection and one
/// move, over every measured pass.
struct CommandTiming: Encodable {
    let grid: BenchmarkGrid
    let commands: Int
    let jumps: Int
    let selections: Int
    let measuredPasses: Int
    let jump: Timing
    let select: Timing
    let buildLines: Int
    let hovers: Int
    let hover: Timing

    private static let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics
    private static let warmups = 3, measured = 25

    static func measure() throws -> CommandTiming {
        var client = Terminal(size: grid.size)
        guard client.write(markedSession()).isEmpty, client.history.count == 1_000 else {
            throw BenchmarkError("The marked session at \(grid) must fill 1000 history rows without a reply.")
        }
        let snapshot = client.snapshot()
        let commands = (0..<snapshot.rowCount).filter { snapshot.row(atAbsoluteIndex: $0).mark?.isPrompt == true }
        // Going up stops at every command above the screen. Going down stops at each again but the oldest, then at
        // the latest screen, and every stop selects the output of the command at the top.
        let above = commands.filter { $0 < snapshot.history.count }.count
        let (width, height) = metrics.canvas(for: grid.size)
        let top = (Double(metrics.x(0)) + metrics.advancePixels / 2, Double(metrics.y(0)) + Double(metrics.rowHeightPixels) / 2)
        var jumpTimes: [UInt64] = [], selectTimes: [UInt64] = [], jumps = 0, selections = 0
        for pass in 0..<(warmups + measured) {
            var viewport = Viewport()
            viewport.layout(height: height, metrics: metrics, inset: 0)
            viewport.display(snapshot)
            _ = viewport.frame(width: width, height: height, theme: .dark)
            (jumps, selections) = (0, 0)
            func time(_ samples: inout [UInt64], _ action: (inout Viewport) -> Bool) -> Bool {
                let start = DispatchTime.now().uptimeNanoseconds
                guard action(&viewport) else { return false }
                _ = viewport.frame(width: width, height: height, theme: .dark)
                if pass >= warmups { samples.append(DispatchTime.now().uptimeNanoseconds - start) }
                return true
            }
            // A jump with Reduce Motion goes straight to where the command lands.
            func jump(_ viewport: inout Viewport, older: Bool) -> Bool {
                guard let target = viewport.landOnCommand(older: older) else { return false }
                viewport.scroll(to: target)
                viewport.land()
                return true
            }
            while time(&jumpTimes, { jump(&$0, older: true) }) { jumps += 1 }
            while true {
                if time(&selectTimes, { viewport in
                    viewport.selection = viewport.output(at: top)
                    return viewport.selection != nil
                }) { selections += 1 }
                guard time(&jumpTimes, { jump(&$0, older: false) }) else { break }
                jumps += 1
            }
            guard above > 100, jumps == 2 * above, selections == above + 1 else {
                throw BenchmarkError("A pass through the marked session must stop at \(above) commands each way and select output at each, but jumped \(jumps) times and selected \(selections).")
            }
        }
        let (buildLines, hoverTimes) = try measureHover()
        return CommandTiming(grid: grid, commands: commands.count, jumps: jumps, selections: selections,
                             measuredPasses: measured, jump: Timing(jumpTimes), select: Timing(selectTimes),
                             buildLines: buildLines, hovers: hoverTimes.count / measured, hover: Timing(hoverTimes))
    }

    /// The pointer moves down the padding beside the middle of a long build's output, in the Mac's padding, where the
    /// bar fits. Every move must find the build.
    private static func measureHover() throws -> (lines: Int, samples: [UInt64]) {
        let lines = 9_990
        var build = Terminal(size: grid.size, historyLimit: Terminal.historyLimits.upperBound)
        var log = "\u{1b}]133;A\u{7}$ make\r\n\u{1b}]133;C\u{7}"
        for line in 0..<lines { log += "cc -c Sources/module\(line).c -o .build/module\(line).o\r\n" }
        _ = build.write(Array((log + "\u{1b}]133;D;2\u{7}\u{1b}]133;A\u{7}$ ").utf8))
        let snapshot = build.snapshot()
        let padded = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (4, 6, 4, 12), advance: 7.83,
                                 ascent: 12.4, xHeight: 6.8, ascender: 9.6)
        let (width, height) = padded.canvas(for: grid.size)
        let x = Double(padded.x(0)) / 2
        var samples: [UInt64] = []
        for pass in 0..<(warmups + measured) {
            var viewport = Viewport()
            viewport.layout(height: height, metrics: padded, inset: 0)
            viewport.display(snapshot)
            viewport.scroll(by: lines / 2 * padded.rowHeightPixels - viewport.position)
            _ = viewport.frame(width: width, height: height, theme: .dark)
            for row in 0..<grid.rows {
                let start = DispatchTime.now().uptimeNanoseconds
                guard viewport.hoverCommand(at: (x, Double(padded.y(row)) + Double(padded.rowHeightPixels) / 2)) else {
                    throw BenchmarkError("A move beside row \(row) of the build's output must find the build.")
                }
                _ = viewport.frame(width: width, height: height, theme: .dark)
                if pass >= warmups { samples.append(DispatchTime.now().uptimeNanoseconds - start) }
            }
        }
        return (lines, samples)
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
