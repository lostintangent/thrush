import Dispatch
import ThrushCore
import ThrushFixtures

/// A person holds Backspace at a shell's prompt under the compiler-output recording, `shell-log`, played into a
/// 200 × 60 terminal until history holds 1,000 rows, with a command line of 149 letters and spaces. Each key repeat,
/// 30 ms apart as at the Mac's fastest, erases a character as bash echoes it, and the view takes the key, shows the new
/// copy of the terminal and draws the frame, while the letters erased before fade. The report gives p50 and p95 for one
/// key beside the same keys when the echo follows no delete key, so nothing fades, and the instructions a key retired,
/// on average over the pass that retired fewest.
struct BackspaceTiming: Encodable {
    let workload: String
    let grid: BenchmarkGrid
    /// The characters each pass erases.
    let keys: Int
    let measuredPasses: Int
    /// Each key with the letters it erased fading.
    let fading: Timing
    /// The same keys with nothing fading.
    let plain: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> BackspaceTiming {
        let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics
        let (width, height) = metrics.canvas(for: grid.size)
        var prompt = Terminal(size: grid.size)
        let log = try Recording.load(named: "shell-log").events.flatMap(\.bytes)
        while prompt.history.count < 1_000 { _ = prompt.write(log) }
        let line = Array(repeating: "make test", count: 15).joined(separator: " ")
        _ = prompt.write(Array(("\r\n$ " + line).utf8))
        let echo = Array("\u{8}\u{1b}[K".utf8)
        let warmups = 3, measured = 25
        var fading: [UInt64] = [], plain: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            for fades in [false, true] {
                var terminal = prompt
                var viewport = Viewport()
                viewport.layout(height: height, metrics: metrics, inset: 0)
                viewport.display(terminal.snapshot())
                _ = viewport.frame(width: width, height: height, theme: .dark)
                var retired: UInt64 = 0, faded = 0
                for key in 1...line.utf8.count {
                    _ = terminal.write(echo)
                    let snapshot = terminal.snapshot()
                    let before = instructionsRetired()
                    let start = DispatchTime.now().uptimeNanoseconds
                    viewport.prepareForInput(fades ? .key(.backspace) : nil)
                    viewport.display(snapshot)
                    let frame = viewport.frame(width: width, height: height, theme: .dark, at: Double(key) * 0.03)!
                    let time = DispatchTime.now().uptimeNanoseconds - start
                    if let before, let after = instructionsRetired() { retired += after - before }
                    if !frame.overlays.isEmpty { faded += 1 }
                    if pass >= warmups {
                        if fades { fading.append(time) } else { plain.append(time) }
                    }
                }
                // A space erases nothing to fade, but the letter before it still fades, so every frame shows one.
                guard faded == (fades ? line.utf8.count : 0) else {
                    throw BenchmarkError("Holding Backspace at \(grid) must fade something in each of its "
                                         + "\(line.utf8.count) frames and nothing without it, not in \(faded).")
                }
                if fades, pass >= warmups, retired > 0 { fewest = min(fewest, retired / UInt64(line.utf8.count)) }
            }
        }
        return BackspaceTiming(workload: "Holding Backspace", grid: grid, keys: line.utf8.count,
                               measuredPasses: measured, fading: Timing(fading), plain: Timing(plain),
                               instructions: fewest == .max ? nil : fewest)
    }
}
