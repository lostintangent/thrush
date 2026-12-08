import Dispatch
import ThrushCore

/// A hidden view's client tells a program that wrote new text from one that only drew its screen again, as lazygit
/// does every 10 seconds, by hashing the screen's text after a write. The runner hashes the styled screen, whose every
/// row is full. Each pass must hash as the first did, and one changed character must change the hash. The report
/// gives p50 and p95 for one hash, and the fewest instructions one retired.
struct TextHashTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let measuredPasses: Int
    let hash: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> TextHashTiming {
        let grid = DrawingTiming.grid
        var terminal = DrawingTiming.styledScreen(grid)
        let drawn = terminal.textHash
        let warmups = 3, measured = 50
        var samples: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            let before = instructionsRetired()
            let start = DispatchTime.now().uptimeNanoseconds
            let hash = terminal.textHash
            let time = DispatchTime.now().uptimeNanoseconds - start
            guard hash == drawn else {
                throw BenchmarkError("The styled \(grid) screen hashed differently between passes.")
            }
            if pass >= warmups {
                samples.append(time)
                if let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            }
        }
        _ = terminal.write(Array("\u{1b}[\(grid.rows);\(grid.columns / 2)H#".utf8))
        guard terminal.textHash != drawn else {
            throw BenchmarkError("A changed character must change the styled \(grid) screen's hash.")
        }
        return TextHashTiming(screen: "Styled screen", grid: grid, measuredPasses: measured, hash: Timing(samples),
                              instructions: fewest == .max ? nil : fewest)
    }
}
