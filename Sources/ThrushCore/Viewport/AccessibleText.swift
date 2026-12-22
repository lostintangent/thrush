/// The rows on the canvas as one text a screen reader moves through, and where each cell's text lies in it. The text
/// counts UTF-16 code units, as Apple's accessibility and JavaScript do. A row ends with a newline unless the next row
/// on the canvas continues it, so a line the program's output wrapped reads as one. Both columns of a wide glyph take
/// its whole range, and the columns past a row's text take an empty range where the text ends. Concealed text reads
/// as the blanks it shows, and the cells a row leaves unwritten before it wraps read as spaces, as a selection reads
/// them. Rows count from the oldest in history, as the viewport counts them.
package struct AccessibleText {
    /// A logical line's rows on the canvas and its text, without the newline after it. A line that starts above the
    /// canvas, where the person scrolled past it or the lift raised it, starts on the canvas's first row.
    package struct Line: Equatable {
        package let rows: ClosedRange<Int>
        package let range: Range<Int>
    }

    /// Where a screen reader rests without selecting. It stays on its row as output moves the row through history, and it's
    /// gone once the row's text up to it changes, the row leaves the canvas, or the screens switch or start over.
    package struct Caret {
        /// The row counted from the first the terminal had, so output that drops history's oldest rows doesn't move it.
        fileprivate let row: Int
        fileprivate let offset: Int
        /// The row's text through the caret's glyph, so a rewrite before the caret takes it away and text after it
        /// doesn't.
        fileprivate let prefix: [UInt16]
        fileprivate let isAlternate: Bool
        fileprivate let resets: UInt64
    }

    /// The rows on the canvas.
    package let rows: Range<Int>
    /// The logical lines on the canvas, top to bottom.
    package let lines: [Line]
    private let units: [UInt16]
    /// Each row's text, without its newline.
    private let rowTexts: [Range<Int>]
    /// Each cell's text, a row of columns at a time.
    private let cells: [Range<Int>]
    private let columns: Int
    private let evictedRows: Int
    private let isAlternate: Bool
    private let resets: UInt64

    init(_ box: Viewport.Box?, rows: Range<Int>) {
        var units: [UInt16] = [], rowTexts: [Range<Int>] = [], cells: [Range<Int>] = [], lines: [Line] = []
        let columns = box?.terminal.size.columns ?? 0
        if let box {
            cells.reserveCapacity(rows.count * columns)
            for index in rows {
                let row = box.terminal.row(atAbsoluteIndex: index)
                let start = units.count
                let end = box.terminal.textEnd(in: index)
                var column = 0
                while column < end {
                    let cell = row.text(at: column, spoken: true)
                    let span = min(max(1, cell.width), columns - column)
                    let lower = units.count
                    units.append(contentsOf: cell.text.utf16)
                    cells.append(contentsOf: repeatElement(lower..<units.count, count: span))
                    column += span
                }
                let text = start..<units.count
                cells.append(contentsOf: repeatElement(text.upperBound..<text.upperBound, count: columns - column))
                rowTexts.append(text)
                if index > rows.lowerBound, row.isWrapped, let line = lines.popLast() {
                    lines.append(Line(rows: line.rows.lowerBound...index,
                                      range: line.range.lowerBound..<text.upperBound))
                } else {
                    lines.append(Line(rows: index...index, range: text))
                }
                if index + 1 < rows.upperBound, !box.terminal.row(atAbsoluteIndex: index + 1).isWrapped {
                    units.append(UInt16(UInt8(ascii: "\n")))
                }
            }
        }
        self.rows = box == nil ? rows.lowerBound..<rows.lowerBound : rows
        (self.units, self.rowTexts, self.cells, self.lines, self.columns) = (units, rowTexts, cells, lines, columns)
        evictedRows = box?.terminal.history.evictedRows ?? 0
        isAlternate = box?.terminal.isAlternate ?? false
        resets = box?.terminal.resets ?? 0
    }

    /// The length of the text.
    package var count: Int { units.count }

    package var text: String { String(decoding: units, as: UTF16.self) }

    package func text(in range: Range<Int>) -> String {
        String(decoding: units[range.clamped(to: 0..<units.count)], as: UTF16.self)
    }

    /// The row a character is on, or the last row for the end of the text.
    package func row(at index: Int) -> Int {
        rows.lowerBound + (rowTexts.lastIndex { $0.lowerBound <= index } ?? 0)
    }

    /// A row's text with its newline, or nil for a row that isn't on the canvas.
    package func range(ofRow row: Int) -> Range<Int>? {
        guard rows.contains(row) else { return nil }
        let index = row - rows.lowerBound
        return rowTexts[index].lowerBound..<(index + 1 < rowTexts.count ? rowTexts[index + 1].lowerBound : units.count)
    }

    /// A cell's text, or where its row's text ends for a cell past it. A row above the canvas gives the start of the
    /// text, and one below it gives the end.
    package func range(of cell: Viewport.Cell) -> Range<Int> {
        guard cell.row >= rows.lowerBound, !cells.isEmpty else { return 0..<0 }
        guard cell.row < rows.upperBound else { return units.count..<units.count }
        return cells[(cell.row - rows.lowerBound) * columns + min(max(0, cell.column), columns - 1)]
    }

    /// The text of a selection's cells, with wide glyphs whole.
    package func range(of selection: Selection) -> Range<Int> {
        let anchor = range(of: selection.anchor), head = range(of: selection.head)
        return min(anchor.lowerBound, head.lowerBound)..<max(anchor.upperBound, head.upperBound)
    }

    /// The cell a character is in: its glyph's first column, or its last when `trailing`. A character past a row's
    /// text, such as its newline, is in the row's first column past the text, or in its last column when the text
    /// fills the row.
    private func cell(at index: Int, trailing: Bool = false) -> Viewport.Cell {
        let row = row(at: index)
        guard rows.contains(row) else { return Viewport.Cell(row: row, column: 0) }
        let first = (row - rows.lowerBound) * columns
        let ranges = cells[first..<first + columns]
        let column = if let hit = ranges.firstIndex(where: { $0.contains(index) }) {
            trailing ? ranges.lastIndex(of: ranges[hit])! : hit
        } else {
            ranges.firstIndex { $0.isEmpty && index <= $0.lowerBound } ?? first + columns - 1
        }
        return Viewport.Cell(row: row, column: column - first)
    }

    /// The cells a range of the text covers, from its first character's first column to its last character's last
    /// column. An empty range covers the cell after it.
    package func selection(in range: Range<Int>) -> Selection {
        Selection(anchor: cell(at: range.lowerBound),
                  head: cell(at: max(range.lowerBound, range.upperBound - 1), trailing: !range.isEmpty))
    }

    /// A caret at a character. Inside a glyph it moves to the glyph's start, as a text view places an insertion point.
    package func caret(at index: Int) -> Caret? {
        let row = row(at: index)
        guard rows.contains(row) else { return nil }
        let text = rowTexts[row - rows.lowerBound]
        let glyph = range(of: cell(at: index))
        let (offset, end) = glyph.contains(index) ? (glyph.lowerBound, glyph.upperBound) : (index, text.upperBound)
        return Caret(row: row &+ evictedRows, offset: offset - text.lowerBound,
                     prefix: Array(units[text.lowerBound..<end]), isAlternate: isAlternate, resets: resets)
    }

    /// Where a caret is in this text, or nil once it's gone.
    package func index(of caret: Caret) -> Int? {
        let row = caret.row &- evictedRows
        guard caret.isAlternate == isAlternate, caret.resets == resets, rows.contains(row) else { return nil }
        let text = rowTexts[row - rows.lowerBound]
        guard units[text].starts(with: caret.prefix) else { return nil }
        return text.lowerBound + caret.offset
    }
}

extension Viewport {
    /// The rows on the canvas as a screen reader reads them.
    package func accessibleText() -> AccessibleText { AccessibleText(box, rows: rowsOnCanvas) }

    /// The first line on the canvas with text, as VoiceOver reads its lines, which a page announces.
    package func firstLineOnCanvas() -> String? {
        let text = accessibleText()
        return text.lines.first { !$0.range.isEmpty }.map { text.text(in: $0.range) }
    }
}
