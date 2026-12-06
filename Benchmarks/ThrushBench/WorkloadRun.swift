import CryptoKit
import Darwin
import Foundation
import ThrushCore

/// Feeds one comparison workload to ThrushCore and prints pass times, the final screen and its replay's SHA-256
/// as one JSON line.
///
/// `Benchmarks/comparison/run.py` runs the same workload through each measured core and compares the results.
/// ThrushCore built for WebAssembly has to end on the same replay, byte for byte.
/// When the allocation counter library is inserted, each pass also reports how many allocations it made.
struct WorkloadRun: Encodable {
    struct Pass: Encodable {
        let wall: UInt64
        let allocations: UInt64?
    }

    struct State: Encodable {
        let cursor: [Int]
        let history: Int
        let alternate: Bool
        let rows: [String]
    }

    let passes: [Pass]
    let state: State
    let replay: String

    static let usage = "ThrushBench --workload PATH COLUMNS ROWS CHUNK WARMUPS PASSES HISTORY"

    static func run(arguments: [String]) throws {
        let numbers = arguments.dropFirst(2).compactMap { Int($0) }
        guard arguments.count == 8, numbers.count == 6 else { throw BenchmarkError("Usage: \(usage)") }
        let (columns, rows, chunk, warmups, passes, history) =
            (numbers[0], numbers[1], numbers[2], numbers[3], numbers[4], numbers[5])
        guard Terminal.historyLimits.contains(history) else {
            throw BenchmarkError("ThrushCore keeps 0 to 10000 history rows")
        }
        let bytes = try [UInt8](Data(contentsOf: URL(filePath: arguments[1])))
        let size = Terminal.Size(columns: columns, rows: rows)
        let allocations = allocationCounter()

        func feed(_ terminal: inout Terminal) {
            let span = bytes.span
            for offset in stride(from: 0, to: span.count, by: chunk) {
                _ = terminal.write(span.extracting(offset..<min(offset + chunk, span.count)))
            }
        }

        for _ in 0..<warmups {
            var terminal = Terminal(size: size, historyLimit: history)
            feed(&terminal)
        }
        var measured: [Pass] = []
        var terminal = Terminal(size: size, historyLimit: history)
        for _ in 0..<passes {
            terminal = Terminal(size: size, historyLimit: history)
            let allocated = allocations?()
            let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            feed(&terminal)
            let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
            let made = allocations.map { $0() - allocated! }
            measured.append(Pass(wall: wall, allocations: made))
        }
        let state = State(cursor: [terminal.cursorRow, terminal.cursorColumn], history: terminal.history.count,
                          alternate: terminal.isAlternate, rows: terminal.rows.map(\.text))
        let replay = SHA256.hash(data: Data(terminal.replay())).map { String(format: "%02x", $0) }.joined()
        let json = try JSONEncoder().encode(WorkloadRun(passes: measured, state: state, replay: replay))
        FileHandle.standardOutput.write(json + Data([0x0A]))
    }

    /// Finds the counter exported by the comparison's allocation library, when it is inserted.
    private static func allocationCounter() -> (@convention(c) () -> UInt64)? {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "comparison_allocations") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> UInt64).self)
    }
}
