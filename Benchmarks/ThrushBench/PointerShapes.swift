import ThrushCore

extension StreamTiming {
    /// Toy splits its screen into panes whose edges a person drags. As the pointer moves, toy redraws the line it's
    /// over and its status, and as the pointer reaches an edge it shapes the pointer with OSC 22 `ew-resize`, then
    /// gives it back with an empty one as it leaves. The pointer sweeps across the screen and back, and a view reads
    /// its shape after each frame. The shape must be the last one the program set by the end of the chunk.
    static func pointerShapes() throws -> StreamTiming {
        let grid = BenchmarkGrid.desktop, edge = grid.columns / 2
        let left = String(repeating: "─", count: edge), right = String(repeating: "─", count: grid.columns - edge - 1)
        var output = "\u{1b}[?1049h\u{1b}[?1003h\u{1b}[?1006h", shapes: [(end: Int, name: String)] = []
        var onEdge = false
        let moves = 12_000
        for move in 0..<moves {
            let sweep = move % (2 * grid.columns), column = sweep < grid.columns ? sweep : 2 * grid.columns - 1 - sweep
            let row = 2 + move % (grid.rows - 3)
            output += "\u{1b}[?2026h\u{1b}[\(row);1H\u{1b}[2m\(left)\u{1b}[22;\(column == edge ? 7 : 2)m│\u{1b}[22;2m"
                + "\(right)\u{1b}[m\u{1b}[\(grid.rows);1H\u{1b}[7m pane \(column < edge ? 1 : 2) · \(column + 1),\(row) "
                + "\u{1b}[m\u{1b}[K\u{1b}[?2026l"
            if (column == edge) != onEdge {
                onEdge.toggle()
                output += "\u{1b}]22;\(onEdge ? "ew-resize" : "")\u{1b}\\"
                shapes.append((end: output.utf8.count, name: onEdge ? "ew-resize" : ""))
            }
        }
        let stream = Array(output.utf8)
        let expected = stream.chunks.map { chunk in shapes.last { $0.end <= chunk.endIndex }?.name ?? "" }
        return try StreamTiming("Pointer shapes", output: stream, reads: [String]()) {
            $1.append($0.pointerShape)
        } check: { terminal, reads in
            guard reads == expected, terminal.text(inRow: grid.rows - 1).hasPrefix(" pane 1 · 1,") else {
                throw BenchmarkError("The pointer must take each shape toy sets by the end of the write that sets it.")
            }
        }
    }
}
