import ThrushCore

/// A person drags a selection over the linked log, as a pointer or finger reports a move every few columns, and a
/// move that changes the selection draws, as every view does. A double click drags by word from the log's first word
/// to its last cell. A long press holds the first word and drags by cell to the last cell while the program prints a
/// line as wide as the grid each time the finger reaches another row. History is full, so each line drops the oldest
/// row and the press moves up with its word. Then the selection's end handle drags back to the first cell. Past the
/// edge, a drag held 30 rows above the full log's top scrolls history to its oldest line a refresh at a time at
/// 120 Hz, and held 30 rows below its bottom scrolls back to the latest. The report gives one move or step with its
/// frame.
struct DragTiming: Encodable {
    let gesture: String
    let grid = BenchmarkGrid.window
    let moves: Int
    /// The moves that changed the selection and so drew.
    let drawn: Int
    /// The most rows one move's frame rebuilt.
    let mostRowsBuilt: Int
    let move: Timing

    static func measure() throws -> [DragTiming] {
        let log = DrawingTiming.linkedLog(grid).0.snapshot(), full = DrawingTiming.linkedLog(grid, fullHistory: true).0
        return [try .init("Double click") { try byWord(log) }, try .init("Long press") { try longPress(full) },
                try .init("Past the edge") { try pastTheEdge(full.snapshot()) }]
    }

    private init(_ gesture: String, drag: () throws -> Drag) throws {
        let passes = try (0..<12).map { _ in try drag() }.dropFirst(2)
        self.gesture = gesture
        (moves, drawn) = (passes.last!.moves.times.count, passes.last!.drawn)
        mostRowsBuilt = passes.map(\.mostRowsBuilt).max()!
        move = Timing(passes.map(\.moves))
    }

    /// One drag's moves, how many of them drew, and the most rows one built.
    private struct Drag {
        var viewport: Viewport
        private(set) var moves = Pass(), drawn = 0, mostRowsBuilt = 0

        init(over log: Terminal) {
            viewport = Viewport(showing: log)
            viewport.draw()
        }

        /// Times one move and the frame it asks for.
        mutating func time(_ move: (inout Viewport) -> Bool) {
            let built = moves.time { move(&viewport) ? viewport.draw().rowsBuilt : nil }
            if built != nil { drawn += 1 }
            mostRowsBuilt = max(mostRowsBuilt, built ?? 0)
        }

        mutating func time(to cell: (row: Int, column: Int)) {
            time { if case .select = $0.drag(.left, modifiers: [], at: point(cell)) { true } else { false } }
        }
    }

    private static let grid = BenchmarkGrid.window
    /// Every eighth column of every row, then the last cell.
    private static let points = (0..<grid.rows).flatMap { row in
        stride(from: 0, to: grid.columns, by: 8).map { (row: row, column: $0) }
    } + [(row: grid.rows - 1, column: grid.columns - 1)]

    /// Three quarters across a cell, so the edge nearest it is the one after the cell and a drag takes the cell.
    private static func point(_ cell: (row: Int, column: Int)) -> (x: Double, y: Double) {
        GridMetrics.window.point(cell.row, cell.column, across: 0.75)
    }

    private static func byWord(_ log: Terminal) throws -> Drag {
        var drag = Drag(over: log)
        guard case .select = drag.viewport.press(.left, clicks: 2, modifiers: [], linkModifier: false, at: point((0, 0))),
              drag.viewport.selection == Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 3)) else {
            throw BenchmarkError("A double click on the linked \(grid) log must select its first word.")
        }
        drag.viewport.draw()
        for cell in points { drag.time(to: cell) }
        let last = Selection(anchor: .init(row: 0, column: 0), head: .init(row: grid.rows - 1, column: grid.columns - 1))
        guard drag.viewport.selection == last,
              case .none = drag.viewport.release(.left, modifiers: [], linkModifier: false, at: point(points.last!)) else {
            throw BenchmarkError("A drag by word to the linked \(grid) log's last cell must select all of it.")
        }
        // A move draws only the rows whose selection it changed: the row the head left and the rows it reached.
        guard drag.drawn > grid.rows, drag.mostRowsBuilt <= 2 else {
            throw BenchmarkError("A drag by word down the linked \(grid) log must draw each row it reaches and no "
                                 + "more than the two its head moves between, not \(drag.mostRowsBuilt) in "
                                 + "\(drag.drawn) moves.")
        }
        return drag
    }

    private static func longPress(_ log: Terminal) throws -> Drag {
        var terminal = log, drag = Drag(over: log.snapshot())
        let top = drag.viewport.top
        guard drag.viewport.pressWord(at: point((0, 0))),
              drag.viewport.selection == Selection(anchor: .init(row: top, column: 0), head: .init(row: top, column: 3)) else {
            throw BenchmarkError("A long press on the linked \(grid) log must select its first word.")
        }
        drag.viewport.draw()
        for cell in points {
            if cell.row > 0, cell.column == 0 {
                let line = "output \(cell.row) "
                _ = terminal.write(Array("\r\n\(line)\(String(repeating: "-", count: grid.columns - line.count))".utf8))
                drag.viewport.display(terminal.snapshot())
                drag.viewport.draw()
            }
            drag.time(to: cell)
        }
        drag.viewport.endPress()
        let word = top - (grid.rows - 1)
        let last = Selection(anchor: .init(row: word, column: 0),
                             head: .init(row: top + grid.rows - 1, column: grid.columns - 1))
        guard drag.viewport.top == top, drag.viewport.selection == last else {
            throw BenchmarkError("A long press on the linked \(grid) log must keep its word as output drops history, "
                                 + "and a drag to the last cell must select through it.")
        }
        for cell in points.reversed() {
            drag.time { viewport in
                let before = viewport.selection
                _ = viewport.moveSelectionEnd(movingStart: false, to: point(cell))
                return viewport.selection != before
            }
        }
        guard drag.viewport.selection == Selection(anchor: .init(row: word, column: 0), head: .init(row: top, column: 0)) else {
            throw BenchmarkError("The end handle dragged back to the linked \(grid) log's first cell must end there.")
        }
        // Output moves the head up a row before the finger reaches the next, so a move can change three rows.
        guard drag.drawn > 2 * grid.rows, drag.mostRowsBuilt <= 3 else {
            throw BenchmarkError("A long press down the linked \(grid) log and a handle back must draw each row they "
                                 + "reach and no more than the three a head moves across, not \(drag.mostRowsBuilt) in "
                                 + "\(drag.drawn) moves.")
        }
        return drag
    }

    private static func pastTheEdge(_ log: Terminal) throws -> Drag {
        var drag = Drag(over: log), time = 0.0
        let (latest, top) = (drag.viewport.position, drag.viewport.top)
        let height = Double(GridMetrics.window.canvas(for: grid.size).height)
        let past = 30 * Double(GridMetrics.window.rowHeightPixels), refresh = 1.0 / 120
        // The press takes the edge after its cell, and history's blank oldest row ends at its start.
        let anchor = Viewport.Cell(row: top + grid.rows / 2, column: 1)
        guard case .select = drag.viewport.press(.left, clicks: 1, modifiers: [], linkModifier: false,
                                                 at: point((grid.rows / 2, 0))) else {
            throw BenchmarkError("A press on the linked \(grid) log must select.")
        }
        for (y, end) in [(-past, Viewport.Cell(row: 0, column: 0)), (height + past, .init(row: top + grid.rows - 1, column: 5))] {
            _ = drag.viewport.drag(.left, modifiers: [], at: (point((0, 4)).x, y))
            drag.viewport.draw()
            while drag.viewport.scrollsSelection {
                time += refresh
                drag.time {
                    $0.scrollSelection(at: time)
                    return true
                }
            }
            guard drag.viewport.position == (end.row == 0 ? 0 : latest),
                  drag.viewport.selection == Selection(from: anchor, to: end) else {
                throw BenchmarkError("A selection dragged past the linked \(grid) log's top must scroll to its "
                                     + "oldest line and select through it, and past its bottom back to the latest.")
            }
        }
        // A step 31 rows' height past either edge owes 2.6 rows at 120 Hz, so its frame builds the three whole rows at
        // most that it scrolls in and the row the selection's head left.
        guard drag.mostRowsBuilt <= Int((31 * 10 * refresh).rounded(.up)) + 1 else {
            throw BenchmarkError("A selection dragged past the linked \(grid) log's edges must build only the rows "
                                 + "each step scrolls in and the row its head left, not \(drag.mostRowsBuilt).")
        }
        return drag
    }
}
