import ThrushCore
import ThrushFixtures

/// A person finds in the compiler-output recording, `shell-log`, played line by line at 200 × 60 until history holds
/// 1,000 rows, with the query "unit", which each of its compile lines holds twice. Typing finds next after each letter
/// and draws the frame, and the report gives each keystroke. Then the recording plays on through the full history, one
/// frame a line, and the report gives each frame's update and drawing with find open beside the same frames with find
/// closed.
struct FindTiming: Encodable {
    let workload: String
    let grid = BenchmarkGrid.window
    /// The matches after the last keystroke or frame.
    let matches: Int
    /// Each keystroke's find and drawing, or each frame's update and drawing with find open.
    let find: Timing
    /// The same frames with find closed, where output streams.
    let closed: Timing?

    static func measure() throws -> [FindTiming] {
        let lines = try recordedLines()
        var log = Terminal(size: BenchmarkGrid.window.size)
        var played = 0
        while log.history.count < 1_000 {
            _ = log.write(lines[played % lines.count])
            played += 1
        }
        let more = (0..<lines.count).map { lines[(played + $0) % lines.count] }
        return [try typing(log.snapshot()), try streaming(more, into: log)]
    }

    private static let query = "unit"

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

    private static func typing(_ log: Terminal) throws -> FindTiming {
        // A copy holds each line once, so the query's count in it is what find must find.
        let text = log.text(in: Selection(anchor: .init(row: 0, column: 0),
                                          head: .init(row: log.rowCount - 1, column: log.size.columns - 1)))
        let expected = text.split(separator: query, omittingEmptySubsequences: false).count - 1
        let find = try Timing(warmups: 3, passes: 25) { pass in
            var viewport = Viewport(showing: log)
            viewport.draw()
            for letters in 1...query.count {
                pass.measure {
                    viewport.find(String(query.prefix(letters)), matchCase: false, next: true)
                    viewport.draw()
                }
            }
            guard viewport.matches.count == expected, expected > log.history.count,
                  viewport.currentMatch == expected - 1 else {
                throw BenchmarkError("Typing \"\(query)\" in the shell-log must find all \(expected) matches and start "
                                     + "from the newest, not \(viewport.matches.count).")
            }
        }
        return FindTiming(workload: "Typing", matches: expected, find: find, closed: nil)
    }

    private static func streaming(_ lines: [[UInt8]], into log: Terminal) throws -> FindTiming {
        var matches = 0
        func stream(finding: Bool) throws -> Pass {
            var terminal = log, viewport = Viewport(showing: log.snapshot()), pass = Pass()
            viewport.draw()
            if finding { viewport.find(query, matchCase: false, next: true) }
            for line in lines {
                _ = terminal.write(line)
                let snapshot = terminal.snapshot()
                pass.measure {
                    viewport.display(snapshot)
                    viewport.draw()
                }
            }
            guard finding else { return pass }
            // The matches that followed every line are the ones a new viewport finds.
            var fresh = Viewport(showing: terminal.snapshot())
            fresh.find(query, matchCase: false, next: true)
            guard viewport.matches == fresh.matches, !fresh.matches.isEmpty else {
                throw BenchmarkError("Find's matches after the shell-log streamed must be the \(fresh.matches.count) a new "
                                     + "viewport finds, not \(viewport.matches.count).")
            }
            matches = fresh.matches.count
            return pass
        }
        // The two take turns, so both meet the same load.
        let passes = try (0..<6).map { _ in
            (closed: try stream(finding: false), open: try stream(finding: true))
        }.dropFirst()
        return FindTiming(workload: "Output streams", matches: matches, find: Timing(passes.map(\.open)),
                          closed: Timing(passes.map(\.closed)))
    }
}
