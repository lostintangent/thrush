import Foundation
import ThrushCore
import ThrushFixtures

struct BulkText: Encodable {
    let grid: BenchmarkGrid
    let historyLimit: Int
    let fullHistory: Bool
    let readerCopy: Bool
    let inputSHA256: String?
    let bytesPerPass: Int
    let receiveMiBPerSecond: Double
    let chunk: Timing

    static func measure() throws -> [BulkText] {
        let line = Array(String(repeating: "abcdefghij", count: 8).utf8.prefix(78))
        let bytes = Array(repeating: line + [13, 10], count: 13_108).flatMap { $0 }, chunks = bytes.chunks
        // The runner times this workload first, and after a launch the processor can take 50 ms to raise its clock,
        // so a terminal no case times takes the output 100 times before the first case starts.
        var warmup = Terminal(size: BenchmarkGrid.desktop.size)
        for _ in 0..<100 { for chunk in chunks { _ = warmup.write(chunk) } }
        // Each pass on the first three grids starts a new terminal, which fills its history as it goes. The wide pair
        // keeps one terminal whose warmup fills its history, so every measured pass writes over a full one, and the
        // most history an app can keep outgrows the processor's caches. The last pair also writes over a full history,
        // while a view holds a copy of the terminal from before each chunk, so each write starts by copying whatever
        // it changes that the copy shares.
        let wide = BenchmarkGrid(columns: 240, rows: 60), most = Terminal.historyLimits.upperBound
        let cases: [(grid: BenchmarkGrid, historyLimit: Int, fullHistory: Bool, readerCopy: Bool)] = [
            (.desktop, 1_000, false, false), (.portrait, 1_000, false, false), (.landscape, 1_000, false, false),
            (wide, 1_000, true, false), (wide, most, true, false), (.desktop, 1_000, true, true), (.desktop, most, true, true),
        ]
        return try cases.map { grid, historyLimit, fullHistory, readerCopy in
            // The fixture generator checks these same rows, wraps, history and cursor reply.
            let wrapped = grid.columns < line.count
            let expected = String(decoding: wrapped ? line.dropFirst(grid.columns) : line[...], as: UTF8.self)
            var terminal = Terminal(size: grid.size, historyLimit: historyLimit)
            let chunk = try Timing(warmups: 1, passes: 5) { pass in
                if !fullHistory { terminal = Terminal(size: grid.size, historyLimit: historyLimit) }
                for chunk in chunks {
                    let copy = readerCopy ? terminal.snapshot() : nil
                    let reply = pass.time { terminal.write(chunk) }
                    withExtendedLifetime(copy) {}
                    guard reply.isEmpty else {
                        throw BenchmarkError("Bulk text reply at \(grid): expected none, got \(Checkpoint.printable(reply))")
                    }
                }
                let row = terminal.rows[grid.rows - 2]
                guard terminal.history.count == historyLimit, row.text == expected, row.isWrapped == wrapped,
                      terminal.text(inRow: grid.rows - 1).isEmpty,
                      terminal.write(Array("\u{1b}[6n".utf8)) == Array("\u{1b}[\(grid.rows);1R".utf8) else {
                    throw BenchmarkError("Bulk-text reference mismatch at \(grid) with \(historyLimit) rows of history.")
                }
            }
            return BulkText(grid: grid, historyLimit: historyLimit, fullHistory: fullHistory, readerCopy: readerCopy,
                            inputSHA256: Data(bytes).sha256, bytesPerPass: bytes.count,
                            receiveMiBPerSecond: chunk.mebibytesPerSecond(bytes.count), chunk: chunk)
        }
    }
}
