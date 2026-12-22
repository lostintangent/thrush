import ThrushCore
import ThrushFixtures

/// A person holds Backspace at a shell's prompt under the compiler-output recording, `shell-log`, played into a
/// 200 × 60 terminal until history holds 1,000 rows, with a command line of 149 letters and spaces. Each key repeat,
/// 30 ms apart as at the Mac's fastest, erases a character as bash echoes it, and the view takes the key, shows the new
/// copy of the terminal and draws the frame, while the letters erased before fade. The report gives one key beside the
/// same keys when the echo follows no delete key, so nothing fades.
struct BackspaceTiming: Encodable {
    let workload: String
    let grid: BenchmarkGrid
    /// The characters each pass erases.
    let keys: Int
    /// Each key with the letters it erased fading.
    let fading: Timing
    /// The same keys with nothing fading.
    let plain: Timing

    static func measure() throws -> BackspaceTiming {
        var prompt = Terminal(size: BenchmarkGrid.window.size)
        let log = try Recording.load(named: "shell-log").events.flatMap(\.bytes)
        while prompt.history.count < 1_000 { _ = prompt.write(log) }
        let line = Array(repeating: "make test", count: 15).joined(separator: " "), keys = line.utf8.count
        _ = prompt.write(Array(("\r\n$ " + line).utf8))
        let echo = Array("\u{8}\u{1b}[K".utf8)

        func hold(fades: Bool) throws -> Pass {
            var terminal = prompt, viewport = Viewport(showing: prompt.snapshot()), pass = Pass(), faded = 0
            viewport.draw()
            for key in 1...keys {
                _ = terminal.write(echo)
                let snapshot = terminal.snapshot()
                let frame = pass.measure {
                    viewport.prepareForInput(fades ? .key(.backspace) : nil)
                    viewport.display(snapshot)
                    return viewport.draw(at: Double(key) * 0.03)
                }
                if !frame.overlays.isEmpty { faded += 1 }
            }
            // A space erases nothing to fade, but the letter before it still fades, so every frame shows one.
            guard faded == (fades ? keys : 0) else {
                throw BenchmarkError("Holding Backspace must fade something in each of its \(keys) frames and nothing "
                                     + "without it, not in \(faded).")
            }
            return pass
        }
        // The two take turns, so both meet the same load.
        let passes = try (0..<28).map { _ in
            (plain: try hold(fades: false), fading: try hold(fades: true))
        }.dropFirst(3)
        return BackspaceTiming(workload: "Holding Backspace", grid: .window, keys: keys,
                               fading: Timing(passes.map(\.fading)), plain: Timing(passes.map(\.plain)))
    }
}
