import Dispatch
import ThrushCore

/// A full screen of styled text drawn as a renderer asks for it. Cold, every row builds its quads and every glyph
/// takes a number, as after a resize or a new font. Warm, nothing changed, as when the cursor blinks, so the
/// drawing only lists the rows a renderer kept. The report also gives the fewest instructions a cold drawing retired.
struct DrawingTiming: Encodable {
    let grid: BenchmarkGrid
    let quads: Int
    let glyphs: Int
    let measuredPasses: Int
    let cold: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let coldInstructions: UInt64?
    let warm: Timing

    static func measure() throws -> DrawingTiming {
        let grid = BenchmarkGrid(columns: 200, rows: 60)
        let snapshot = styledScreen(grid).snapshot()
        let metrics = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (x: 6, y: 4), advance: 7.83,
                                  ascent: 12.4, xHeight: 6.8, ascender: 9.6)
        let (width, height) = metrics.canvas(for: grid.size)
        func draw(_ builder: inout RowBuilder) -> Drawing {
            builder.draw(snapshot, width: width, height: height, metrics: metrics, theme: .dark)
        }
        var builder = RowBuilder()
        let first = draw(&builder)
        let quads = first.rows.reduce(0) { $0 + ($1.quads?.count ?? 0) } + (first.cursor?.quads.count ?? 0)
        guard first.rowsBuilt == grid.rows, first.rows.count == grid.rows, draw(&builder).rowsBuilt == 0 else {
            throw BenchmarkError("A styled \(grid) screen must build every row once and then none.")
        }
        // Every row ends in a box character, so a canvas that cut the last column would leave it out.
        let right = metrics.x(grid.columns)
        guard first.rows.allSatisfy({ $0.quads?.contains { $0.material == Material.glyph && $0.x + $0.width == right } == true })
        else { throw BenchmarkError("The styled \(grid) drawing must reach its last column on every row.") }

        let warmups = 3, measured = 25
        var cold: [UInt64] = [], warm: [UInt64] = []
        var fewest = UInt64.max
        for pass in 0..<(warmups + measured) {
            var fresh = RowBuilder()
            let before = instructionsRetired()
            var start = DispatchTime.now().uptimeNanoseconds
            let built = draw(&fresh)
            let coldTime = DispatchTime.now().uptimeNanoseconds - start
            if pass >= warmups, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            start = DispatchTime.now().uptimeNanoseconds
            let kept = draw(&fresh)
            let warmTime = DispatchTime.now().uptimeNanoseconds - start
            guard built.rowsBuilt == grid.rows, built.glyphs == first.glyphs, kept.rowsBuilt == 0,
                  kept.rows.count == grid.rows else {
                throw BenchmarkError("The styled \(grid) drawing changed between passes.")
            }
            if pass >= warmups {
                cold.append(coldTime)
                warm.append(warmTime)
            }
        }
        return DrawingTiming(grid: grid, quads: quads, glyphs: first.glyphs.count, measuredPasses: measured,
                             cold: Timing(cold), coldInstructions: fewest == .max ? nil : fewest, warm: Timing(warm))
    }

    /// Source code, listings and links in every style a program sets: 16, 256 and direct colors, bold and
    /// italic faces, each underline, inverse and faint text, wide glyphs, emoji and box drawing, with a rule down
    /// the last column.
    private static func styledScreen(_ grid: BenchmarkGrid) -> Terminal {
        let styles = ["1;34", "32", "38;5;208", "38;2;180;120;255;48;2;30;30;40", "4;33", "4:3;58:5:196", "7", "2;3",
                      "9;31", "53;36", "1;3;35", "4:4", "44;97", "4:2;91", "4:5;38;5;45", "0"]
        let words = ["let", "drawing", "=", "rows.draw(snapshot,", "width:", "1024)", "翼漢字", "─┼─╮", "😀",
                     "// the viewport", "\u{1b}]8;;https://thrush.dev/x\u{1b}\\thrush.dev\u{1b}]8;;\u{1b}\\", "Résumé",
                     "▄▀█░", "func", "{", "}", "[42]", "->", "nil", "return"]
        var terminal = Terminal(size: grid.size)
        // Without autowrap, each row's overflow stays in its last column and the screen never scrolls.
        var output = "\u{1b}[?7l"
        for row in 0..<grid.rows {
            output += "\u{1b}[\(row + 1);1H"
            for index in 0..<48 {
                let pick = row * 7 + index * 3
                output += "\u{1b}[0;\(styles[pick % styles.count])m\(words[pick % words.count])\u{1b}[0m "
            }
            output += "\u{1b}[\(row + 1);\(grid.columns)H\u{1b}[1;34m│\u{1b}[0m"
        }
        _ = terminal.write(Array(output.utf8))
        return terminal
    }
}
