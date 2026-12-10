import Dispatch
import ThrushCore

/// Toy splits its screen into panes whose edges a person drags. As the pointer moves, toy redraws the line it's over
/// and its status, and as the pointer reaches an edge it shapes the pointer with OSC 22 `ew-resize`, then gives it
/// back with an empty one as it leaves. The runner sweeps the pointer across the screen and back, writing what toy
/// sends to a terminal in 4 KB chunks, and reads the shape after each, as a view does after each frame. The shape must
/// be the last one the program set by the end of the chunk. The report gives the receive rate over the writes and
/// reads, the p50 and p95 for one chunk, and the fewest instructions a pass retired.
struct PointerShapes: Encodable {
    let grid: BenchmarkGrid
    let bytesPerPass: Int
    let chunkBytes: Int
    let measuredPasses: Int
    let moves: Int
    let shapes: Int
    let receiveMiBPerSecond: Double
    let chunkTime: Timing
    /// Absent where the processor doesn't count instructions for the process.
    let instructions: UInt64?

    static func measure() throws -> Self {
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
        let stream = Array(output.utf8), chunkSize = 4096
        var chunks: [(bytes: ArraySlice<UInt8>, shape: String)] = [], set = 0, shape = ""
        for start in stride(from: 0, to: stream.count, by: chunkSize) {
            let end = min(stream.count, start + chunkSize)
            while set < shapes.count, shapes[set].end <= end {
                shape = shapes[set].name
                set += 1
            }
            chunks.append((stream[start..<end], shape))
        }

        let measured = 5
        var samples: [UInt64] = [], elapsed: UInt64 = 0, fewest = UInt64.max
        for pass in 0...measured {
            var terminal = Terminal(size: grid.size)
            var mismatches = 0
            let before = instructionsRetired()
            for chunk in chunks {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = terminal.write(chunk.bytes)
                if terminal.pointerShape != chunk.shape { mismatches += 1 }
                let time = DispatchTime.now().uptimeNanoseconds - start
                if pass > 0 {
                    samples.append(time)
                    elapsed += time
                }
            }
            if pass > 0, let before, let after = instructionsRetired() { fewest = min(fewest, after - before) }
            guard mismatches == 0, terminal.text(inRow: grid.rows - 1).hasPrefix(" pane 1 · 1,") else {
                throw BenchmarkError("The pointer must take each shape toy sets by the end of the write that sets it.")
            }
        }
        return Self(grid: grid, bytesPerPass: stream.count, chunkBytes: chunkSize, measuredPasses: measured, moves: moves,
                    shapes: shapes.count, receiveMiBPerSecond: mebibytesPerSecond(stream.count * measured, in: elapsed),
                    chunkTime: Timing(samples), instructions: fewest == .max ? nil : fewest)
    }
}
