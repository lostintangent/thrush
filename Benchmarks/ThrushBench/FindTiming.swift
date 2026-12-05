import Dispatch
import ThrushCore
import ThrushFixtures

/// A person finds in the compiler-output recording, `shell-log`, played line by line at 200 × 60 until history holds
/// 1,000 rows, with the query "unit", which each of its compile lines holds twice. Typing finds next after each letter
/// and draws the frame, with and without Match Case, and the report gives each keystroke's p50 and p95. Then the
/// recording plays on through the full history, one frame a line, and the report gives each frame's update and
/// drawing with find open beside the same frames with find closed. Each also gives the instructions a keystroke or a
/// frame with find open retired, on average over the pass that retired fewest.
struct FindTiming: Encodable {
    let workload: String
    let grid: BenchmarkGrid
    let query: String
    let matchCase: Bool
    /// The matches after the last keystroke or frame.
    let matches: Int
    let measuredPasses: Int
    /// Each keystroke's find and drawing, or each frame's update and drawing with find open.
    let find: Timing
    /// The same frames with find closed, where output streams.
    let closed: Timing?
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> [FindTiming] {
        let lines = try recordedLines()
        var log = Terminal(size: grid.size)
        var played = 0
        while log.snapshot().history.count < 1_000 {
            _ = log.write(lines[played % lines.count])
            played += 1
        }
        let more = (0..<lines.count).map { lines[(played + $0) % lines.count] }
        return [try typing(log.snapshot(), matchCase: false), try typing(log.snapshot(), matchCase: true),
                try streaming(more, into: log)]
    }

    private static let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics, query = "unit"

    /// The recording's output cut after each line feed.
    private static func recordedLines() throws -> [[UInt8]] {
        var lines: [[UInt8]] = [], line: [UInt8] = []
        for byte in try Recording.load(named: "shell-log").events.flatMap(\.bytes) {
            line.append(byte)
            if byte == 0x0A {
                lines.append(line)
                line = []
            }
        }
        return lines + (line.isEmpty ? [] : [line])
    }

    private static func viewport(showing snapshot: Terminal.Snapshot) -> Viewport {
        let (width, height) = metrics.canvas(for: grid.size)
        var viewport = Viewport()
        viewport.layout(height: height, metrics: metrics, inset: 0)
        viewport.display(snapshot)
        _ = viewport.draw(width: width, height: height, theme: .dark)
        return viewport
    }

    private static func typing(_ log: Terminal.Snapshot, matchCase: Bool) throws -> FindTiming {
        let (width, height) = metrics.canvas(for: grid.size)
        // A copy holds each line once, so the query's count in it is what find must find.
        let text = log.text(in: Selection(anchorRow: 0, anchorColumn: 0, headRow: log.history.count + grid.rows - 1,
                                          headColumn: grid.columns - 1))
        let expected = text.split(separator: query, omittingEmptySubsequences: false).count - 1
        let warmups = 3, measured = 25
        var samples: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            var viewport = viewport(showing: log)
            let before = instructionsRetired()
            for letters in 1...query.count {
                let start = DispatchTime.now().uptimeNanoseconds
                viewport.findNext(String(query.prefix(letters)), matchCase: matchCase)
                _ = viewport.draw(width: width, height: height, theme: .dark)
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass >= warmups { samples.append(time) }
            }
            if pass >= warmups, let before, let after = instructionsRetired() {
                fewest = min(fewest, (after - before) / UInt64(query.count))
            }
            guard viewport.matches.count == expected, expected > log.history.count,
                  viewport.currentMatch == expected - 1 else {
                throw BenchmarkError("Typing \"\(query)\" in the shell-log at \(grid) must find all \(expected) "
                                     + "matches and start from the newest, not \(viewport.matches.count).")
            }
        }
        return FindTiming(workload: matchCase ? "Typing, Match Case" : "Typing", grid: grid, query: query,
                          matchCase: matchCase, matches: expected, measuredPasses: measured, find: Timing(samples),
                          closed: nil, instructions: fewest == .max ? nil : fewest)
    }

    private static func streaming(_ lines: [[UInt8]], into log: Terminal) throws -> FindTiming {
        let (width, height) = metrics.canvas(for: grid.size)
        let warmups = 1, measured = 5
        var open: [UInt64] = [], closed: [UInt64] = [], matches = 0, fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            for finding in [false, true] {
                var terminal = log
                var viewport = viewport(showing: terminal.snapshot())
                if finding { viewport.findNext(query, matchCase: false) }
                var retired: UInt64 = 0
                for line in lines {
                    _ = terminal.write(line)
                    let snapshot = terminal.snapshot()
                    let before = instructionsRetired()
                    let start = DispatchTime.now().uptimeNanoseconds
                    viewport.display(snapshot)
                    _ = viewport.draw(width: width, height: height, theme: .dark)
                    let time = DispatchTime.now().uptimeNanoseconds - start
                    if let before, let after = instructionsRetired() { retired += after - before }
                    if pass >= warmups {
                        if finding { open.append(time) } else { closed.append(time) }
                    }
                }
                guard finding else { continue }
                if pass >= warmups, retired > 0 { fewest = min(fewest, retired / UInt64(lines.count)) }
                // The matches that followed every line are the ones a new viewport finds.
                var fresh = Self.viewport(showing: terminal.snapshot())
                fresh.findNext(query, matchCase: false)
                guard viewport.matches == fresh.matches, !fresh.matches.isEmpty else {
                    throw BenchmarkError("Find's matches after the shell-log streamed at \(grid) must be the "
                                         + "\(fresh.matches.count) a new viewport finds, not \(viewport.matches.count).")
                }
                matches = fresh.matches.count
            }
        }
        return FindTiming(workload: "Output streams", grid: grid, query: query, matchCase: false, matches: matches,
                          measuredPasses: measured, find: Timing(open), closed: Timing(closed),
                          instructions: fewest == .max ? nil : fewest)
    }
}
