import Dispatch
import ThrushCore

/// A screen reader reads the linked log. The viewport lays out the rows on the canvas as one text, with where each
/// cell's text lies in it, as VoiceOver asks for after each change it hears about. The report gives p50 and p95 for
/// building the text, and the fewest instructions one build retired.
struct AccessibleTextTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let lines: Int
    /// The text's length in UTF-16 code units, as a screen reader counts it.
    let units: Int
    let measuredPasses: Int
    let build: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> AccessibleTextTiming {
        let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics
        let log = DrawingTiming.linkedLog(grid).0.snapshot()
        var viewport = Viewport()
        viewport.layout(height: metrics.canvas(for: grid.size).height, metrics: metrics, inset: 0)
        viewport.display(log)
        let text = viewport.accessibleText()
        // Each line wraps once, so it reads as one, just as a copy of the whole screen joins it.
        let copy = log.text(in: Selection(anchor: .init(row: 0, column: 0),
                                          head: .init(row: grid.rows - 1, column: grid.columns - 1)))
        guard text.lines.count == grid.rows / 2, text.text == copy else {
            throw BenchmarkError("The linked \(grid) log must read as its \(grid.rows / 2) lines, as a copy of the "
                                 + "whole screen does.")
        }

        let warmups = 3, measured = 50
        var samples: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            let before = instructionsRetired()
            let start = DispatchTime.now().uptimeNanoseconds
            let built = viewport.accessibleText()
            let time = DispatchTime.now().uptimeNanoseconds - start
            guard built.count == text.count, built.lines == text.lines else {
                throw BenchmarkError("The linked \(grid) log read differently between passes.")
            }
            if pass >= warmups {
                samples.append(time)
                if let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            }
        }
        return AccessibleTextTiming(screen: "Linked log", grid: grid, lines: text.lines.count, units: text.count,
                                    measuredPasses: measured, build: Timing(samples),
                                    instructions: fewest == .max ? nil : fewest)
    }
}
