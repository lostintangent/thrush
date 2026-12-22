import ThrushCore
import ThrushFixtures

/// A recorded client played through a terminal as its output came, holding every reply, encoded input and checkpoint
/// to the reference. The report gives the receive rate, the p50 and p95 for one write, and each resize.
struct RecordingTiming: Encodable {
    /// The recorded clients timed as workloads. Recordings of single functions and input encodings play back in the tests.
    static let names = ["shell-log", "vim-swift-dark", "vim-swift-light", "shell-workflow", "vim-resume",
                        "codex-session", "claude-emoji"]

    let name: String
    let fixtureSHA256: String?
    let grid: BenchmarkGrid
    let bytesPerPass: Int
    let checkpointsPerPass: Int
    let receiveMiBPerSecond: Double
    let write: Timing
    let resizes: [ResizeTiming]

    static func measure() throws -> [RecordingTiming] {
        try names.map { try RecordingTiming(Recording.load(named: $0)) }
    }

    private init(_ recording: Recording) throws {
        name = recording.name
        fixtureSHA256 = recording.sha256
        grid = BenchmarkGrid(columns: recording.columns, rows: recording.rows)
        bytesPerPass = recording.events.reduce(0) { $0 + $1.bytes.count }
        checkpointsPerPass = recording.events.count { $0.checkpoint != nil }
        guard bytesPerPass > 0, checkpointsPerPass > 0 else { throw BenchmarkError("Empty recording \(name).") }
        let passes = try (0..<26).map { _ in try Self.play(recording) }.dropFirst()
        write = Timing(passes.map(\.writes))
        resizes = try ResizeTiming.timings(passes.map(\.resizes), in: name)
        receiveMiBPerSecond = Self.receiveRate(of: recording, bytes: bytesPerPass)
    }

    private static func play(_ recording: Recording) throws -> (writes: Pass, resizes: [Resize]) {
        var terminal = Terminal(size: .init(columns: recording.columns, rows: recording.rows))
        var writes = Pass(), resizes: [Resize] = []
        for event in recording.events {
            if let size = event.resize {
                guard terminal.history.count == event.historyRowsBefore,
                      terminal.normalHistory.count == event.normalHistoryRowsBefore else {
                    throw BenchmarkError("Pre-resize history differs from the reference at \(event.name).")
                }
                resizes.append(Resize(&terminal, to: BenchmarkGrid(columns: size.columns, rows: size.rows)))
            } else {
                event.applyChange(to: &terminal)
            }
            let reply = event.bytes.isEmpty ? [] : writes.time { terminal.write(event.bytes) }
            guard reply == event.reply else {
                throw BenchmarkError("\(event.name) reply in \(recording.name): expected "
                                     + "\(Checkpoint.printable(event.reply)), got \(Checkpoint.printable(reply))")
            }
            try event.verify(terminal)
        }
        return (writes, resizes)
    }

    /// The rate over spans far longer than the clock's 42 ns tick, from the median of 25 samples, which keeps a burst
    /// of host contention from moving it. Each sample plays the recording on enough fresh terminals to apply at least
    /// 8 KiB, so a recording of a few bytes is timed as accurately as a long one.
    private static func receiveRate(of recording: Recording, bytes: Int) -> Double {
        // The clock stops while every terminal applies a change, such as a resize.
        var spans: [(change: Recording.Event?, writes: [[UInt8]])] = [(nil, [])]
        for event in recording.events {
            if event.changesTerminal { spans.append((event, [])) }
            if !event.bytes.isEmpty { spans[spans.count - 1].writes.append(event.bytes) }
        }
        let count = (8 * 1024 + bytes - 1) / bytes
        let samples = (0..<25).map { _ in
            var terminals = (0..<count).map { _ in Terminal(size: .init(columns: recording.columns, rows: recording.rows)) }
            var sample = Pass()
            for (change, writes) in spans {
                for index in terminals.indices { change?.applyChange(to: &terminals[index]) }
                sample.time {
                    for index in terminals.indices {
                        for bytes in writes { _ = terminals[index].write(bytes) }
                    }
                }
            }
            return sample.times.reduce(0, +)
        }
        return mebibytesPerSecond(count * bytes, in: samples.sorted()[samples.count / 2])
    }
}
