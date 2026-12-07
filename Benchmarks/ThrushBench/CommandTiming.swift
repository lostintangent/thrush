import Dispatch
import ThrushCore

/// A person reads back through a shell session whose shell marks each command's prompt, output and exit status, at
/// 200 × 60 with 1,000 rows of history. They jump from the latest command to the oldest and back to the latest, and
/// at each command on the way back they select its output. Each jump and each selection draws the frame. The
/// report gives p50 and p95 for one jump and for one selection, over every measured pass.
struct CommandTiming: Encodable {
    let grid: BenchmarkGrid
    let commands: Int
    let jumps: Int
    let selections: Int
    let measuredPasses: Int
    let jump: Timing
    let select: Timing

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
                viewport.scroll(by: target - viewport.position)
                return true
            }
            while time(&jumpTimes, { jump(&$0, older: true) }) { jumps += 1 }
            while true {
                if time(&selectTimes, { $0.selectOutput(at: top) }) { selections += 1 }
                guard time(&jumpTimes, { jump(&$0, older: false) }) else { break }
                jumps += 1
            }
            guard above > 100, jumps == 2 * above, selections == above + 1 else {
                throw BenchmarkError("A pass through the marked session must stop at \(above) commands each way and select output at each, but jumped \(jumps) times and selected \(selections).")
            }
        }
        return CommandTiming(grid: grid, commands: commands.count, jumps: jumps, selections: selections,
                            measuredPasses: measured, jump: Timing(jumpTimes), select: Timing(selectTimes))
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
