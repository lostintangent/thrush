import ThrushCore

/// A client lists the pages on the shell's computer that programs print, such as a dev server's
/// `http://localhost:5173/`, by reading the screen after output. Each of the linked log's 30 lines names one on
/// `localhost` among its other URLs. Cold, every row is new to the reader, as after a program redraws the screen or
/// the grid changes. As output streams, each pass prints one more line with a dev server's addresses at the bottom,
/// which scrolls the screen, and reads the rows it changed.
struct LocalAddressTiming: Encodable {
    let workload: String
    let grid = BenchmarkGrid.window
    /// The addresses listed after the last read.
    let listed: Int
    let read: Timing

    static func measure() throws -> [LocalAddressTiming] {
        [try cold(), try streaming()]
    }

    private static func cold() throws -> LocalAddressTiming {
        let grid = BenchmarkGrid.window, log = DrawingTiming.linkedLog(grid).0
        // The newest lines are lowest, so they come first.
        let newest = (0..<LocalAddresses.limit).map { "http://localhost:8080/session/\(grid.rows / 2 - 1 - $0)?attach=1" }
        let read = try Timing(warmups: 3, passes: 50) { pass in
            var addresses = LocalAddresses()
            pass.measure { addresses.read(log) }
            guard addresses.addresses == newest else {
                throw BenchmarkError("The linked \(grid) log must list its newest local addresses, not "
                                     + "\(addresses.addresses).")
            }
        }
        return LocalAddressTiming(workload: "Cold", listed: newest.count, read: read)
    }

    private static func streaming() throws -> LocalAddressTiming {
        var log = DrawingTiming.linkedLog(.window).0
        var addresses = LocalAddresses()
        addresses.read(log)
        var line = 0
        let read = try Timing(warmups: 20, passes: 500) { pass in
            let port = 5_173 + line
            _ = log.write(Array(("\r\n  \u{1b}[32m➜\u{1b}[0m  \u{1b}[1mLocal\u{1b}[0m:   http://localhost:\(port)/   "
                + "\u{1b}[2m➜  Network: http://192.168.1.20:\(port)/   docs https://vite.dev/guide/#getting-started"
                + "   ready in \(300 + line % 50) ms, watching Sources/ for changes to rebuild\u{1b}[0m").utf8))
            line += 1
            pass.measure { addresses.read(log) }
            guard addresses.addresses.first == "http://localhost:\(port)/",
                  addresses.addresses.count == LocalAddresses.limit else {
                throw BenchmarkError("Streaming output must list each new local address first, not "
                                     + "\(addresses.addresses).")
            }
        }
        return LocalAddressTiming(workload: "Output streams", listed: addresses.addresses.count, read: read)
    }
}
