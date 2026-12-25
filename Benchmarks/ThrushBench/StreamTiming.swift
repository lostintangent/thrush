import ThrushCore

/// A program's output written to a terminal in 4 KB chunks, or in the writes a workload names, with what a client or a
/// view reads after each. The report gives the receive rate over the writes and reads, the p50 and p95 for one chunk,
/// and the instructions a chunk retired, on average over the pass that retired fewest.
struct StreamTiming: Encodable {
    let workload: String
    let grid = BenchmarkGrid.desktop
    let bytesPerPass: Int
    let receiveMiBPerSecond: Double
    let chunk: Timing

    static func measure() throws -> [StreamTiming] {
        [try largeCopy(), try bellsAndNotifications(), try pointerShapes(), try imageUpload(),
         try watchReruns(marked: true), try watchReruns(marked: false)]
    }

    /// Writes `output` to a new terminal each pass, in `writes` when they're given. `read` adds what it reads after a
    /// chunk to what `check` holds to the program's output at the end of the pass.
    init<Reads>(_ workload: String, output: [UInt8], writes: [ArraySlice<UInt8>]? = nil, reads none: Reads,
                read: (Terminal, inout Reads) -> Void, check: (Terminal, Reads) throws -> Void) throws {
        self.workload = workload
        bytesPerPass = output.count
        let writes = writes ?? output.chunks
        chunk = try Timing(warmups: 1, passes: 5) { pass in
            var terminal = Terminal(size: BenchmarkGrid.desktop.size), reads = none
            pass.count { pass in
                for chunk in writes {
                    pass.time {
                        _ = terminal.write(chunk)
                        read(terminal, &reads)
                    }
                }
            }
            try check(terminal, reads)
        }
        receiveMiBPerSecond = chunk.mebibytesPerSecond(output.count)
    }
}

extension [UInt8] {
    /// The bytes 4 KB at a time, as a client reads a program's output.
    var chunks: [ArraySlice<UInt8>] {
        stride(from: 0, to: count, by: 4096).map { self[$0..<Swift.min(count, $0 + 4096)] }
    }
}
