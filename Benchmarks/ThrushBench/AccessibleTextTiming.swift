import ThrushCore

/// A screen reader reads the linked log. The viewport lays out the rows on the canvas as one text, with where each
/// cell's text lies in it, as VoiceOver asks for after each change it hears about.
struct AccessibleTextTiming: Encodable {
    let screen: String
    let grid: BenchmarkGrid
    let lines: Int
    /// The text's length in UTF-16 code units, as a screen reader counts it.
    let units: Int
    let build: Timing

    static func measure() throws -> AccessibleTextTiming {
        let grid = BenchmarkGrid.window
        let log = DrawingTiming.linkedLog(grid).0.snapshot()
        let viewport = Viewport(showing: log)
        let text = viewport.accessibleText()
        // Each line wraps once, so it reads as one, just as a copy of the whole screen joins it.
        let copy = log.text(in: Selection(anchor: .init(row: 0, column: 0),
                                          head: .init(row: grid.rows - 1, column: grid.columns - 1)))
        guard text.lines.count == grid.rows / 2, text.text == copy else {
            throw BenchmarkError("The linked \(grid) log must read as its \(grid.rows / 2) lines, as a copy of the "
                                 + "whole screen does.")
        }
        let build = try Timing(warmups: 3, passes: 50) { pass in
            let built = pass.measure { viewport.accessibleText() }
            guard built.text == text.text, built.lines == text.lines else {
                throw BenchmarkError("The linked \(grid) log read differently between passes.")
            }
        }
        return AccessibleTextTiming(screen: "Linked log", grid: grid, lines: text.lines.count, units: text.text.utf16.count,
                                    build: build)
    }
}
