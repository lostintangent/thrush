import Dispatch
import ThrushCore

/// A client lists the pages on the shell's computer that programs print, such as a dev server's
/// `http://localhost:5173/`, by reading the screen after output. Each of the linked log's 30 lines names one on
/// `localhost` among its other URLs. Cold, every row is new to the reader, as after a program redraws the screen or
/// the grid changes. As output streams, each pass prints one more line with a dev server's addresses at the bottom,
/// which scrolls the screen, and reads the rows it changed. The report gives p50 and p95 for one read, and the fewest
/// instructions one retired.
struct LocalAddressTiming: Encodable {
    let workload: String
    let grid: BenchmarkGrid
    /// The addresses listed after the last read.
    let listed: Int
    let measuredPasses: Int
    let read: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> [LocalAddressTiming] {
        [try cold(), try streaming()]
    }

    private static let grid = DrawingTiming.grid

    private static func cold() throws -> LocalAddressTiming {
        let log = DrawingTiming.linkedLog(grid).0
        // The newest lines are lowest, so they come first.
        let newest = (0..<LocalAddresses.limit).map { "http://localhost:8080/session/\(grid.rows / 2 - 1 - $0)?attach=1" }
        let warmups = 3, measured = 50
        var samples: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            var addresses = LocalAddresses()
            let before = instructionsRetired()
            let start = DispatchTime.now().uptimeNanoseconds
            addresses.read(log)
            let time = DispatchTime.now().uptimeNanoseconds - start
            guard addresses.addresses == newest else {
                throw BenchmarkError("The linked \(grid) log must list its newest local addresses, not "
                                     + "\(addresses.addresses).")
            }
            if pass >= warmups {
                samples.append(time)
                if let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            }
        }
        return LocalAddressTiming(workload: "Cold", grid: grid, listed: newest.count, measuredPasses: measured,
                                  read: Timing(samples), instructions: fewest == .max ? nil : fewest)
    }

    private static func streaming() throws -> LocalAddressTiming {
        var log = DrawingTiming.linkedLog(grid).0
        var addresses = LocalAddresses()
        addresses.read(log)
        let warmups = 20, measured = 500
        var samples: [UInt64] = [], fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            let port = 5_173 + pass
            let line = "\r\n  \u{1b}[32m➜\u{1b}[0m  \u{1b}[1mLocal\u{1b}[0m:   http://localhost:\(port)/   "
                + "\u{1b}[2m➜  Network: http://192.168.1.20:\(port)/   docs https://vite.dev/guide/#getting-started"
                + "   ready in \(300 + pass % 50) ms, watching Sources/ for changes to rebuild\u{1b}[0m"
            _ = log.write(Array(line.utf8))
            let before = instructionsRetired()
            let start = DispatchTime.now().uptimeNanoseconds
            addresses.read(log)
            let time = DispatchTime.now().uptimeNanoseconds - start
            guard addresses.addresses.first == "http://localhost:\(port)/",
                  addresses.addresses.count == LocalAddresses.limit else {
                throw BenchmarkError("Streaming output must list each new local address first, not "
                                     + "\(addresses.addresses).")
            }
            if pass >= warmups {
                samples.append(time)
                if let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            }
        }
        return LocalAddressTiming(workload: "Output streams", grid: grid, listed: addresses.addresses.count,
                                  measuredPasses: measured, read: Timing(samples),
                                  instructions: fewest == .max ? nil : fewest)
    }
}
