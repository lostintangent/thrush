import Dispatch
import ThrushCore

/// A build streams its log, rings the bell after every eighth step and posts a notification after every 64th, with
/// OSC 9 and OSC 777 by turns. The runner writes it to a terminal in 4 KB chunks and reads what each write rang and
/// posted, as the client does. Every bell and notification must reach the app in order. The report gives the receive
/// rate over the writes and reads, the p50 and p95 for one chunk, and the fewest instructions a pass retired.
struct BellsAndNotifications: Encodable {
    let grid: BenchmarkGrid
    let bytesPerPass: Int
    let chunkBytes: Int
    let measuredPasses: Int
    let bells: Int
    let notifications: Int
    let receiveMiBPerSecond: Double
    let chunkTime: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> Self {
        let grid = BenchmarkGrid.desktop
        var log = "", bells = 0, expected: [TerminalNotification] = []
        for step in 1...20_000 {
            log += "\u{1b}[1;32m   Compiling\u{1b}[0m module\(step) v0.\(step % 10).0 (/work/build/module\(step))\r\n"
            if step % 8 == 0 {
                log += "\u{7}"
                bells += 1
            }
            if step % 64 == 0 {
                let notification = TerminalNotification(title: step % 128 == 0 ? "" : "Build", body: "Built module\(step)")
                log += notification.title.isEmpty ? "\u{1b}]9;\(notification.body)\u{7}"
                    : "\u{1b}]777;notify;\(notification.title);\(notification.body)\u{1b}\\"
                expected.append(notification)
            }
        }
        let bytes = Array(log.utf8), chunkSize = 4096
        let chunks = stride(from: 0, to: bytes.count, by: chunkSize).map {
            bytes[$0..<min(bytes.count, $0 + chunkSize)]
        }

        let measured = 5
        var samples: [UInt64] = [], elapsed: UInt64 = 0, fewest = UInt64.max
        for pass in 0...measured {
            var terminal = Terminal(size: grid.size)
            var rang = 0, posted: [TerminalNotification] = []
            let before = instructionsRetired()
            for chunk in chunks {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = terminal.write(chunk)
                rang += terminal.events.bells
                posted += terminal.events.notifications
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass > 0 {
                    samples.append(time)
                    elapsed += time
                }
            }
            if pass > 0, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            guard rang == bells, posted.count == expected.count,
                  zip(posted, expected).allSatisfy({ $0.title == $1.title && $0.body == $1.body }),
                  terminal.text(inRow: grid.rows - 2).hasSuffix("(/work/build/module20000)") else {
                throw BenchmarkError("Every bell and notification in the build log must reach the app in order.")
            }
        }
        return Self(grid: grid, bytesPerPass: bytes.count, chunkBytes: chunkSize, measuredPasses: measured, bells: bells,
                    notifications: expected.count, receiveMiBPerSecond: mebibytesPerSecond(bytes.count * measured, in: elapsed),
                    chunkTime: Timing(samples), instructions: fewest == .max ? nil : fewest)
    }
}
