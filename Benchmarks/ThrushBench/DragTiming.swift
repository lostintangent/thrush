import Dispatch
import ThrushCore

/// A reader double-clicks the linked log's first word and drags by word to its last cell, as a pointer reports a move
/// every few columns. Each move extends the selection to the word under the pointer, and a move that changes it
/// draws, as every view does. The report gives p50 and p95 for one move with its drawing, over every move of every
/// measured pass.
struct DragTiming: Encodable {
    let grid: BenchmarkGrid
    let moves: Int
    /// The moves that changed the selection and so drew.
    let drawn: Int
    /// The most rows one move's drawing rebuilt.
    let mostRowsBuilt: Int
    let measuredPasses: Int
    let move: Timing

    static func measure() throws -> DragTiming {
        let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics
        let (width, height) = metrics.canvas(for: grid.size)
        let log = DrawingTiming.linkedLog(grid).0.snapshot()
        // Every eighth column of every row, then the last cell.
        let points = (0..<grid.rows).flatMap { row in
            stride(from: 0, to: grid.columns, by: 8).map { (row, $0) }
        } + [(grid.rows - 1, grid.columns - 1)]
        func point(_ cell: (row: Int, column: Int)) -> (x: Double, y: Double) {
            (Double(metrics.x(cell.column)) + metrics.advancePixels / 2,
             Double(metrics.y(cell.row)) + Double(metrics.rowHeightPixels) / 2)
        }

        let warmups = 2, measured = 10
        var samples: [UInt64] = [], drawn = 0, mostRowsBuilt = 0
        for pass in 0..<(warmups + measured) {
            var viewport = Viewport()
            viewport.layout(height: height, metrics: metrics, inset: 0)
            viewport.display(log)
            _ = viewport.draw(width: width, height: height, theme: .dark)
            guard case .select = viewport.press(.left, clicks: 2, modifiers: [], linkModifier: false, at: point((0, 0))),
                  viewport.selection == Selection(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 3) else {
                throw BenchmarkError("A double click on the linked \(grid) log must select its first word.")
            }
            _ = viewport.draw(width: width, height: height, theme: .dark)
            var passDrawn = 0
            for cell in points {
                let start = DispatchTime.now().uptimeNanoseconds
                let outcome = viewport.drag(.left, modifiers: [], at: point(cell))
                var built = 0
                if case .select = outcome {
                    built = viewport.draw(width: width, height: height, theme: .dark)!.rowsBuilt
                    passDrawn += 1
                }
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass >= warmups {
                    samples.append(time)
                    mostRowsBuilt = max(mostRowsBuilt, built)
                }
            }
            drawn = passDrawn
            let last = Selection(anchorRow: 0, anchorColumn: 0, headRow: grid.rows - 1, headColumn: grid.columns - 1)
            guard viewport.selection == last,
                  case .none = viewport.release(.left, modifiers: [], linkModifier: false, at: point(points.last!)) else {
                throw BenchmarkError("A drag by word to the linked \(grid) log's last cell must select all of it.")
            }
        }
        // A move draws only the rows whose selection it changed: the row the head left and the rows it reached.
        guard drawn > grid.rows, mostRowsBuilt <= 2 else {
            throw BenchmarkError("A drag by word down the linked \(grid) log must draw each row it reaches and no "
                                 + "more than the two its head moves between, not \(mostRowsBuilt) in \(drawn) moves.")
        }
        return DragTiming(grid: grid, moves: points.count, drawn: drawn, mostRowsBuilt: mostRowsBuilt,
                          measuredPasses: measured, move: Timing(samples))
    }
}
