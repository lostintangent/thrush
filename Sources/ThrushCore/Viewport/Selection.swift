/// Two inclusive cells, from where a selection began to its moving end, so it may run either way. Selecting
/// either column of a wide glyph covers the whole glyph. The view counts rows from the first drawn row, and
/// `Viewport` and the rules below count them from the oldest row in history.
package struct Selection: Equatable, Sendable {
    /// The zero-based row where the selection began.
    package let anchorRow: Int
    /// The zero-based column where the selection began.
    package let anchorColumn: Int
    /// The zero-based row at the moving end of the selection.
    package let headRow: Int
    /// The zero-based column at the moving end of the selection.
    package let headColumn: Int

    /// Creates a selection from its starting cell through its current end cell, inclusive.
    package init(anchorRow: Int, anchorColumn: Int, headRow: Int, headColumn: Int) {
        self.anchorRow = anchorRow
        self.anchorColumn = anchorColumn
        self.headRow = headRow
        self.headColumn = headColumn
    }

    package init(anchor: Viewport.Cell, head: Viewport.Cell) {
        self.init(anchorRow: anchor.row, anchorColumn: anchor.column, headRow: head.row, headColumn: head.column)
    }

    /// The cells between two edges, from the anchor's to the head's, or nil when they're the same edge. An edge is the
    /// cell after it, as ``Viewport/edge(at:)`` finds it, so a selection that runs to a row's start takes the line
    /// break before it.
    package init?(from anchor: Viewport.Cell, to head: Viewport.Cell) {
        guard anchor != head else { return nil }
        let forward = anchor < head ? 1 : 0
        self.init(anchorRow: anchor.row, anchorColumn: anchor.column + forward - 1, headRow: head.row,
                  headColumn: head.column - forward)
    }

    package var anchor: Viewport.Cell { .init(row: anchorRow, column: anchorColumn) }
    package var head: Viewport.Cell { .init(row: headRow, column: headColumn) }

    package func shifted(by rows: Int) -> Selection {
        .init(anchorRow: anchorRow + rows, anchorColumn: anchorColumn, headRow: headRow + rows, headColumn: headColumn)
    }

    package func columns(in row: Int, width: Int) -> Range<Int>? {
        var start = (anchorRow, anchorColumn), end = (headRow, headColumn)
        if end < start { swap(&start, &end) }
        guard (start.0...end.0).contains(row) else { return nil }
        let lo = row == start.0 ? max(0, start.1) : 0
        let hi = row == end.0 ? min(width - 1, end.1) : width - 1
        return lo <= hi ? lo..<(hi + 1) : nil
    }

    /// The columns the selection covers in `row` of `terminal`, with a wide glyph at either end whole. Out of line, so
    /// its callers share one copy.
    @inline(never)
    package func columns(in row: Int, of terminal: Terminal) -> Range<Int>? {
        let width = terminal.size.columns
        guard let selected = columns(in: row, width: width) else { return nil }
        let cells = terminal.row(atAbsoluteIndex: row)
        let lower = selected.lowerBound > 0 && cells.stored(at: selected.lowerBound - 1).width == 2
            ? selected.lowerBound - 1 : selected.lowerBound
        let upper = cells.stored(at: selected.upperBound - 1).width == 2 ? min(width, selected.upperBound + 1) : selected.upperBound
        return lower..<upper
    }
}

/// What a selection reads in a terminal, and the word or line a double or triple click selects.
extension Terminal {
    /// Like a terminal emulator's line translation, keep printed spaces and omit unused trailing cells.
    /// Copied text keeps concealed characters, so selecting and copying reveals them as in other
    /// terminals. Spoken text reads them as the blank cells they show.
    package func text(in selection: Selection, spoken: Bool = false) -> String {
        let a = min(selection.anchor, selection.head), b = max(selection.anchor, selection.head)
        let lo = max(0, a.row), hi = min(rowCount - 1, b.row)
        guard lo <= hi else { return "" }
        var result = ""
        for y in lo...hi {
            let row = self.row(atAbsoluteIndex: y)
            if y > lo && !row.isWrapped { result.append("\n") }
            guard let columns = selection.columns(in: y, of: self) else { continue }
            var column = columns.lowerBound
            let limit = min(columns.upperBound, textEnd(in: y))
            while column < limit {
                let cell = row.text(at: column, spoken: spoken)
                result.append(cell.text)
                column += max(1, cell.width)
            }
        }
        return result
    }

    /// The edges before a selection's first cell and after its last, with a wide glyph whole, as the cells after them.
    package func edges(of selection: Selection) -> (start: Viewport.Cell, end: Viewport.Cell) {
        let first = min(selection.anchor, selection.head), last = max(selection.anchor, selection.head)
        return (Viewport.Cell(row: first.row, column: selection.columns(in: first.row, of: self)?.lowerBound ?? size.columns),
                Viewport.Cell(row: last.row, column: selection.columns(in: last.row, of: self)?.upperBound ?? 0))
    }

    /// The logical line through `row`, from its first cell to the end of its text. Out of line, so its callers share
    /// one copy.
    @inline(never)
    package func line(through row: Int) -> Selection {
        let rows = logicalRows(containing: min(max(row, 0), rowCount - 1))
        return Selection(anchorRow: rows.lowerBound, anchorColumn: 0, headRow: rows.upperBound,
                         headColumn: max(0, textEnd(in: rows.upperBound) - 1))
    }

    /// The output of the nearest command whose prompt is at or above `row`, once the next command's prompt has
    /// started: from the row its output starts on to the end of its text before that prompt. Nil when there's no such
    /// command or it printed nothing.
    package func output(around row: Int) -> Selection? {
        guard let prompt = command(from: row, older: true), let next = command(from: prompt + 1, older: false),
              let start = (prompt + 1..<next).first(where: { self.row(atAbsoluteIndex: $0).mark == .output }),
              let end = (start..<next).last(where: { self.row(atAbsoluteIndex: $0).trimmedLength > 0 })
        else { return nil }
        return Selection(anchorRow: start, anchorColumn: 0, headRow: end, headColumn: textEnd(in: end) - 1)
    }

    /// The run of cells in the logical line through a cell that group with it: letters and digits, spaces, or one
    /// bracket or quote.
    package func word(row: Int, column: Int) -> Selection {
        let y = min(max(row, 0), rowCount - 1)
        let target = Viewport.Cell(row: y, column: min(max(column, 0), size.columns - 1))
        // Walk the line's glyphs, a wide one as one, until the group that holds the target ends.
        var group: Int?, start = target, end = target
        for index in logicalRows(containing: y) {
            let row = self.row(atAbsoluteIndex: index)
            let limit = max(textEnd(in: index), index == y ? target.column + 1 : 0)
            var c = 0
            while c < limit {
                let cell = row[c], next = Self.wordGroup(cell.text)
                if next != group {
                    if group != nil, end >= target { return Selection(anchor: start, head: end) }
                    (group, start) = (next, .init(row: index, column: c))
                }
                c += max(1, cell.width)
                end = .init(row: index, column: c - 1)
            }
        }
        return Selection(anchor: start, head: end)
    }

    private static func wordGroup(_ text: String) -> Int {
        guard let first = text.unicodeScalars.first, !first.isWhiteSpace else { return 0 }
        let bytes = text.utf8
        return bytes.count == 1 && "()[]{}'\"\u{60},;:".utf8.contains(bytes.first!) ? Int(bytes.first!) + 2 : 1
    }
}

extension Unicode.Scalar {
    /// Unicode's White_Space property, spelled out so the core links none of Unicode's tables. Selection reads it.
    var isWhiteSpace: Bool {
        switch value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }
}

extension Terminal.Row {
    /// The copied or spoken text of the cell at `column`, and the columns it covers. An empty cell and an image's
    /// placeholder read as a space. Spoken concealed text reads as one space per UTF-16 unit, so spoken and copied
    /// text share every range.
    func text(at column: Int, spoken: Bool) -> (text: String, width: Int) {
        let cell = stored(at: column)
        guard cell.scalar != 0, cell.scalar != Placeholder.scalar else { return (" ", cell.width) }
        let text = clusters[column] ?? String(Unicode.Scalar(cell.scalar)!)
        guard spoken, style(of: cell, at: column).invisible else { return (text, cell.width) }
        return (String(repeating: " ", count: text.utf16.count), cell.width)
    }
}
