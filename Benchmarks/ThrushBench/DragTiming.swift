import Dispatch
import ThrushCore

/// A reader drags a selection over the linked log, as a pointer or finger reports a move every few columns, and a
/// move that changes the selection draws, as every view does. A double click drags by word from the log's first word
/// to its last cell. A long press holds the first word and drags by cell to the last cell while the program prints a
/// line as wide as the grid each time the finger reaches another row. History is full, so each line drops the oldest
/// row and the press moves up with its word. Then the selection's end handle drags back to the first cell. Past the
/// edge, a drag held 30 rows above the full log's top scrolls history to its oldest line a refresh at a time at
/// 120 Hz, and held 30 rows below its bottom scrolls back to the latest. The report gives p50 and p95 for one move or
/// step with its frame, over every move of every measured pass.
struct DragTiming: Encodable {
    let gesture: String
    let grid: BenchmarkGrid
    let moves: Int
    /// The moves that changed the selection and so drew.
    let drawn: Int
    /// The most rows one move's frame rebuilt.
    let mostRowsBuilt: Int
    let measuredPasses: Int
    let move: Timing

    static func measure() throws -> [DragTiming] { [try byWord(), try longPress(), try pastTheEdge()] }

    private static let grid = DrawingTiming.grid, metrics = DrawingTiming.metrics
    private static let warmups = 2, measured = 10
    /// Every eighth column of every row, then the last cell.
    private static let points = (0..<grid.rows).flatMap { row in
        stride(from: 0, to: grid.columns, by: 8).map { (row: row, column: $0) }
    } + [(row: grid.rows - 1, column: grid.columns - 1)]

    /// Three quarters across a cell, so the edge nearest it is the one after the cell and a drag takes the cell.
    private static func point(_ cell: (row: Int, column: Int)) -> (x: Double, y: Double) {
        (Double(metrics.x(cell.column)) + metrics.advancePixels * 3 / 4,
         Double(metrics.y(cell.row)) + Double(metrics.rowHeightPixels) / 2)
    }

    /// The moves of every pass: their times while measuring, and how many drew and the most rows one built.
    private struct Moves {
        var samples: [UInt64] = [], drawn = 0, mostRowsBuilt = 0
        let measuring: Bool

        /// Times one move and the frame it asks for.
        mutating func time(_ viewport: inout Viewport, _ move: (inout Viewport) -> Bool) {
            let (width, height) = metrics.canvas(for: grid.size)
            let start = DispatchTime.now().uptimeNanoseconds
            var built = 0
            if move(&viewport) {
                built = viewport.frame(width: width, height: height, theme: .dark)!.rowsBuilt
                drawn += 1
            }
            let time = DispatchTime.now().uptimeNanoseconds - start
            if measuring {
                samples.append(time)
                mostRowsBuilt = max(mostRowsBuilt, built)
            }
        }
    }

    private static func viewport(showing log: Terminal) -> Viewport {
        let (width, height) = metrics.canvas(for: grid.size)
        var viewport = Viewport()
        viewport.layout(height: height, metrics: metrics, inset: 0)
        viewport.display(log)
        _ = viewport.frame(width: width, height: height, theme: .dark)
        return viewport
    }

    private static func byWord() throws -> DragTiming {
        let (width, height) = metrics.canvas(for: grid.size)
        let log = DrawingTiming.linkedLog(grid).0.snapshot()
        var samples: [UInt64] = [], drawn = 0, mostRowsBuilt = 0
        for pass in 0..<(warmups + measured) {
            var viewport = viewport(showing: log)
            guard case .select = viewport.press(.left, clicks: 2, modifiers: [], linkModifier: false, at: point((0, 0))),
                  viewport.selection == Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 3)) else {
                throw BenchmarkError("A double click on the linked \(grid) log must select its first word.")
            }
            _ = viewport.frame(width: width, height: height, theme: .dark)
            var moves = Moves(measuring: pass >= warmups)
            for cell in points {
                moves.time(&viewport) {
                    if case .select = $0.drag(.left, modifiers: [], at: point(cell)) { true } else { false }
                }
            }
            (samples, drawn, mostRowsBuilt) = (samples + moves.samples, moves.drawn, max(mostRowsBuilt, moves.mostRowsBuilt))
            let last = Selection(anchor: .init(row: 0, column: 0), head: .init(row: grid.rows - 1, column: grid.columns - 1))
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
        return DragTiming(gesture: "Double click", grid: grid, moves: points.count, drawn: drawn,
                          mostRowsBuilt: mostRowsBuilt, measuredPasses: measured, move: Timing(samples))
    }

    private static func longPress() throws -> DragTiming {
        let (width, height) = metrics.canvas(for: grid.size)
        let log = DrawingTiming.linkedLog(grid, fullHistory: true).0
        var samples: [UInt64] = [], drawn = 0, mostRowsBuilt = 0
        for pass in 0..<(warmups + measured) {
            var terminal = log
            var viewport = viewport(showing: terminal.snapshot())
            let top = viewport.top
            guard viewport.pressWord(at: point((0, 0))),
                  viewport.selection == Selection(anchor: .init(row: top, column: 0), head: .init(row: top, column: 3)) else {
                throw BenchmarkError("A long press on the linked \(grid) log must select its first word.")
            }
            _ = viewport.frame(width: width, height: height, theme: .dark)
            var moves = Moves(measuring: pass >= warmups)
            for cell in points {
                if cell.row > 0, cell.column == 0 {
                    let line = "output \(cell.row) "
                    _ = terminal.write(Array("\r\n\(line)\(String(repeating: "-", count: grid.columns - line.count))".utf8))
                    viewport.display(terminal.snapshot())
                    _ = viewport.frame(width: width, height: height, theme: .dark)
                }
                moves.time(&viewport) {
                    if case .select = $0.drag(.left, modifiers: [], at: point(cell)) { true } else { false }
                }
            }
            viewport.endPress()
            let word = top - (grid.rows - 1)
            let last = Selection(anchor: .init(row: word, column: 0),
                                 head: .init(row: top + grid.rows - 1, column: grid.columns - 1))
            guard viewport.top == top, viewport.selection == last else {
                throw BenchmarkError("A long press on the linked \(grid) log must keep its word as output drops history, "
                                     + "and a drag to the last cell must select through it.")
            }
            for cell in points.reversed() {
                moves.time(&viewport) { viewport in
                    let before = viewport.selection
                    _ = viewport.moveSelectionEnd(movingStart: false, to: point(cell))
                    return viewport.selection != before
                }
            }
            guard viewport.selection == Selection(anchor: .init(row: word, column: 0), head: .init(row: top, column: 0)) else {
                throw BenchmarkError("The end handle dragged back to the linked \(grid) log's first cell must end there.")
            }
            (samples, drawn, mostRowsBuilt) = (samples + moves.samples, moves.drawn, max(mostRowsBuilt, moves.mostRowsBuilt))
        }
        // Output moves the head up a row before the finger reaches the next, so a move can change three rows.
        guard drawn > 2 * grid.rows, mostRowsBuilt <= 3 else {
            throw BenchmarkError("A long press down the linked \(grid) log and a handle back must draw each row they "
                                 + "reach and no more than the three a head moves across, not \(mostRowsBuilt) in "
                                 + "\(drawn) moves.")
        }
        return DragTiming(gesture: "Long press", grid: grid, moves: 2 * points.count, drawn: drawn,
                          mostRowsBuilt: mostRowsBuilt, measuredPasses: measured, move: Timing(samples))
    }

    private static func pastTheEdge() throws -> DragTiming {
        let (width, height) = metrics.canvas(for: grid.size)
        let log = DrawingTiming.linkedLog(grid, fullHistory: true).0.snapshot()
        let rowHeight = Double(metrics.rowHeightPixels), refresh = 1.0 / 120
        let past = [-30 * rowHeight, Double(height) + 30 * rowHeight]
        var samples: [UInt64] = [], drawn = 0, mostRowsBuilt = 0, steps = 0
        for pass in 0..<(warmups + measured) {
            var viewport = viewport(showing: log)
            let (latest, top) = (viewport.position, viewport.top)
            // The press takes the edge after its cell, and history's blank oldest row ends at its start.
            let anchor = Viewport.Cell(row: top + grid.rows / 2, column: 1)
            guard case .select = viewport.press(.left, clicks: 1, modifiers: [], linkModifier: false,
                                                at: point((grid.rows / 2, 0))) else {
                throw BenchmarkError("A press on the linked \(grid) log must select.")
            }
            var moves = Moves(measuring: pass >= warmups), time = 0.0
            steps = 0
            for (y, end) in zip(past, [Viewport.Cell(row: 0, column: 0), .init(row: top + grid.rows - 1, column: 5)]) {
                _ = viewport.drag(.left, modifiers: [], at: (point((0, 4)).x, y))
                _ = viewport.frame(width: width, height: height, theme: .dark)
                while viewport.scrollsSelection {
                    time += refresh
                    steps += 1
                    moves.time(&viewport) { $0.scrollSelection(at: time) }
                }
                guard viewport.position == (end.row == 0 ? 0 : latest),
                      viewport.selection == Selection(from: anchor, to: end) else {
                    throw BenchmarkError("A selection dragged past the linked \(grid) log's top must scroll to its "
                                         + "oldest line and select through it, and past its bottom back to the latest.")
                }
            }
            (samples, drawn, mostRowsBuilt) = (samples + moves.samples, moves.drawn, max(mostRowsBuilt, moves.mostRowsBuilt))
        }
        // A step 31 rows' height past either edge owes 2.6 rows at 120 Hz, so its frame builds the three whole rows at
        // most that it scrolls in and the row the selection's head left.
        let scrolled = Int((31 * 10 * refresh).rounded(.up))
        guard mostRowsBuilt <= scrolled + 1 else {
            throw BenchmarkError("A selection dragged past the linked \(grid) log's edges must build only the rows "
                                 + "each step scrolls in and the row its head left, not \(mostRowsBuilt).")
        }
        return DragTiming(gesture: "Past the edge", grid: grid, moves: steps, drawn: drawn, mostRowsBuilt: mostRowsBuilt,
                          measuredPasses: measured, move: Timing(samples))
    }
}
