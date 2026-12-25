import ThrushCore

/// An app reads the screen the linked log's program shows as text, one line per row, as an agent does to see what a
/// program shows.
struct ScreenTextTiming: Encodable {
    let screen = "Linked log"
    let grid = BenchmarkGrid.window
    let lines: Int
    /// The text's length in UTF-16 code units, as the accessible text counts it.
    let units: Int
    let read: Timing

    static func measure() throws -> ScreenTextTiming {
        let grid = BenchmarkGrid.window
        let log = DrawingTiming.linkedLog(grid).0.snapshot()
        let text = log.screenText()
        // Each of the log's lines wraps once, and each of its rows reads as a line of its own.
        let copy = log.text(in: Selection(anchor: .init(row: 0, column: 0),
                                          head: .init(row: grid.rows - 1, column: grid.columns - 1)))
        guard text.count(where: { $0 == "\n" }) == grid.rows,
              text.filter({ $0 != "\n" && $0 != " " }) == copy.filter({ $0 != "\n" && $0 != " " }) else {
            throw BenchmarkError("The linked \(grid) log must read as its \(grid.rows) rows, with a copy's text.")
        }
        let read = try Timing(warmups: 3, passes: 50) { pass in
            guard pass.measure({ log.screenText() }) == text else {
                throw BenchmarkError("The linked \(grid) log's screen read differently between passes.")
            }
        }
        return ScreenTextTiming(lines: grid.rows, units: text.utf16.count, read: read)
    }
}
