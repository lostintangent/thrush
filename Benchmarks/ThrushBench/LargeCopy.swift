import Dispatch
import Foundation
import Synchronization
import ThrushCore

/// A program copies 10 MB to the clipboard with OSC 52, the most a copy can hold, and the client takes a reader's
/// copy of the terminal after every 4 KB, as it does for each read it hands a view. A mailbox holds the latest until the
/// next replaces it, as the view's does, so the terminal goes on writing while a reader holds a copy. The
/// text must reach the app whole. The report gives the receive rate over the writes and copies, the p50 and p95 for
/// one chunk, and the fewest instructions a pass retired.
struct LargeCopy: Encodable {
    let grid: BenchmarkGrid
    let copyBytes: Int
    let chunkBytes: Int
    let measuredPasses: Int
    let receiveMiBPerSecond: Double
    let chunkTime: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> LargeCopy {
        let grid = BenchmarkGrid.desktop
        // Base64 of 7,499,997 bytes is 9,999,996 characters, and with the selection the payload stays within the
        // 10,000,000 a copy can hold.
        let line = Array(String(repeating: "copied text ", count: 7).utf8.prefix(79)) + [10]
        let text = Array(repeating: line, count: 7_499_997 / line.count + 1).flatMap { $0 }.prefix(7_499_997)
        let bytes = Array("\u{1b}]52;c;\(Data(text).base64EncodedString())\u{7}".utf8)
        let chunkSize = 4096
        let chunks = stride(from: 0, to: bytes.count, by: chunkSize).map {
            bytes[$0..<min(bytes.count, $0 + chunkSize)]
        }
        let expected = String(decoding: text, as: UTF8.self)

        let measured = 5
        var samples: [UInt64] = [], elapsed: UInt64 = 0, fewest = UInt64.max
        for pass in 0...measured {
            var terminal = Terminal(size: grid.size)
            let mailbox = Mutex<Terminal?>(nil)
            let before = instructionsRetired()
            for chunk in chunks {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = terminal.write(chunk)
                mailbox.withLock { $0 = terminal.snapshot() }
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass > 0 {
                    samples.append(time)
                    elapsed += time
                }
            }
            if pass > 0, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            guard terminal.events.copiedText == expected, mailbox.withLock({ $0?.generation }) == terminal.generation else {
                throw BenchmarkError("The \(bytes.count)-byte OSC 52 copy must reach the app whole.")
            }
        }
        return LargeCopy(grid: grid, copyBytes: bytes.count, chunkBytes: chunkSize, measuredPasses: measured,
                         receiveMiBPerSecond: mebibytesPerSecond(bytes.count * measured, in: elapsed),
                         chunkTime: Timing(samples), instructions: fewest == .max ? nil : fewest)
    }
}
