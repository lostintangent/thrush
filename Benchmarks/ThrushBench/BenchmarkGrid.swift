import ThrushCore

struct BenchmarkGrid: Hashable, Encodable, CustomStringConvertible {
    let columns: Int
    let rows: Int

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }

    init(_ size: Terminal.Size) {
        self.init(columns: size.columns, rows: size.rows)
    }

    var size: Terminal.Size { .init(columns: columns, rows: rows) }
    var description: String { "\(columns)×\(rows)" }

    static let desktop = Self(columns: 80, rows: 24)
    static let portrait = Self(columns: 40, rows: 32)
    static let landscape = Self(columns: 80, rows: 14)
    /// A wide desktop window, which every workload that draws fills.
    static let window = Self(columns: 200, rows: 60)
}

extension GridMetrics {
    /// The cells of a wide desktop window at 2× scale.
    static let window = Self(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (4, 6, 4, 6),
                             advance: 7.83, ascent: 12.4, xHeight: 6.8, ascender: 9.6)
    /// The same cells in the Mac's padding, where the command bar fits.
    static let macWindow = Self(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (4, 6, 4, 12),
                                advance: 7.83, ascent: 12.4, xHeight: 6.8, ascender: 9.6)

    /// Halfway down a row, `across` of the way through a cell.
    func point(_ row: Int, _ column: Int, across: Double) -> (x: Double, y: Double) {
        (Double(x(column)) + advancePixels * across, Double(y(row)) + Double(rowHeightPixels) / 2)
    }
}

extension Viewport {
    /// A viewport over `terminal` in the window, which has yet to draw.
    init(showing terminal: consuming Terminal) {
        self.init()
        layout(height: GridMetrics.window.canvas(for: BenchmarkGrid.window.size).height, metrics: .window, inset: 0)
        display(terminal)
    }

    @discardableResult mutating func draw(at time: Double = 0, marksLinks: Bool = true) -> Frame {
        let (width, height) = GridMetrics.window.canvas(for: BenchmarkGrid.window.size)
        return frame(width: width, height: height, theme: .dark, marksLinks: marksLinks, at: time)!
    }
}
