import CryptoKit
import Dispatch
import Foundation
import ThrushCore
import ThrushFixtures

struct BenchmarkGrid: Hashable, Encodable, CustomStringConvertible {
    let columns: Int
    let rows: Int

    var size: Terminal.Size { .init(columns: columns, rows: rows) }
    var description: String { "\(columns)×\(rows)" }

    static let desktop = Self(columns: 80, rows: 24)
    static let portrait = Self(columns: 40, rows: 32)
    static let landscape = Self(columns: 80, rows: 14)
}

struct BulkText: Encodable {
    let grid: BenchmarkGrid
    let historyLimit: Int
    let fullHistory: Bool
    let readerCopy: Bool
    let inputSHA256: String
    let bytesPerPass: Int
    let chunkBytes: Int
    let measuredPasses: Int
    let receivedBytes: Int
    let appliedBytes: Int
    let receiveMiBPerSecond: Double
    let chunkTime: Timing

    static func measure() throws -> [BulkText] {
        let line = Array(String(repeating: "abcdefghij", count: 8).utf8.prefix(78))
        let bytes = Array(repeating: line + [13, 10], count: 13_108).flatMap { $0 }
        let chunkSize = 4096
        let chunks = stride(from: 0, to: bytes.count, by: chunkSize).map {
            Array(bytes[$0..<min(bytes.count, $0 + chunkSize)])
        }
        let digest = SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        let measured = 5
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
            var samples = [UInt64]()
            var received = 0, applied = 0
            var terminal = Terminal(size: grid.size, historyLimit: historyLimit)
            for pass in 0...measured {
                if pass > 0, !fullHistory { terminal = Terminal(size: grid.size, historyLimit: historyLimit) }
                for chunk in chunks {
                    if pass > 0 { received += chunk.count }
                    let copy = readerCopy ? terminal.snapshot() : nil
                    let start = DispatchTime.now().uptimeNanoseconds
                    let reply = terminal.write(chunk)
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    withExtendedLifetime(copy) {}
                    guard reply.isEmpty else {
                        throw BenchmarkError("Bulk text reply at \(grid): expected none, got \(Checkpoint.printable(reply))")
                    }
                    if pass > 0 {
                        samples.append(elapsed)
                        applied += chunk.count
                    }
                }
                // The fixture generator checks these same rows, wraps, history and cursor reply.
                let wrapped = grid.columns < line.count
                let expected = String(decoding: wrapped ? line.dropFirst(grid.columns) : line[...], as: UTF8.self)
                let row = terminal.rows[grid.rows - 2]
                guard terminal.history.count == historyLimit, row.text == expected, row.isWrapped == wrapped, terminal.text(inRow: grid.rows - 1).isEmpty,
                      terminal.write(Array("\u{1b}[6n".utf8)) == Array("\u{1b}[\(grid.rows);1R".utf8) else {
                    throw BenchmarkError("Bulk-text reference mismatch at \(grid) with \(historyLimit) rows of history.")
                }
            }
            guard received == bytes.count * measured, applied == received else {
                throw BenchmarkError("Incomplete bulk-text pass at \(grid).")
            }
            return BulkText(grid: grid, historyLimit: historyLimit, fullHistory: fullHistory, readerCopy: readerCopy,
                            inputSHA256: digest,
                            bytesPerPass: bytes.count, chunkBytes: chunkSize, measuredPasses: measured, receivedBytes: received, appliedBytes: applied,
                            receiveMiBPerSecond: mebibytesPerSecond(applied, in: samples.reduce(0, +)),
                            chunkTime: Timing(samples))
        }
    }
}

func mebibytesPerSecond(_ bytes: Int, in nanoseconds: UInt64) -> Double {
    Double(bytes) * 1e9 / Double(nanoseconds) / 1_048_576
}
