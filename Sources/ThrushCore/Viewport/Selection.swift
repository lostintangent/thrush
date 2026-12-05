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
}

/// What a selection reads in a snapshot, and the word or line a double or triple click selects.
extension Terminal.Snapshot {
    /// Like a terminal emulator's line translation, keep printed spaces and omit unused trailing cells.
    /// Copied text keeps concealed characters, so selecting and copying reveals them as in other
    /// terminals. Spoken text reads them as the blank cells they show.
    package func text(in selection: Selection, spoken: Bool = false) -> String {
        let a = min(selection.anchor, selection.head), b = max(selection.anchor, selection.head)
        let lo = max(0, a.row), hi = min(count - 1, b.row)
        guard lo <= hi else { return "" }
        var result = ""
        for y in lo...hi {
            let row = self.row(atAbsoluteIndex: y)
            if y > lo && !row.isWrapped { result.append("\n") }
            var column = y == a.row ? min(max(0, a.column), size.columns - 1) : 0
            if column > 0 && row[column - 1].width == 2 { column -= 1 }
            let end = y == b.row ? min(max(-1, b.column), size.columns - 1) : size.columns - 1
            let limit = min(end + 1, textEnd(in: y))
            while column < limit {
                let cell = row[column]
                result.append(cell.text(spoken: spoken))
                column += max(1, cell.width)
            }
        }
        return result
    }

    /// The logical line through `row`, from its first cell to the end of its text. Out of line, so its callers share
    /// one copy.
    @inline(never)
    package func line(through row: Int) -> Selection {
        let rows = logicalRows(containing: min(max(row, 0), count - 1))
        return Selection(anchorRow: rows.lowerBound, anchorColumn: 0, headRow: rows.upperBound,
                         headColumn: max(0, textEnd(in: rows.upperBound) - 1))
    }

    /// The run of cells in the logical line through a cell that group with it: letters and digits, spaces, or one
    /// bracket or quote.
    package func word(row: Int, column: Int) -> Selection {
        let y = min(max(row, 0), count - 1)
        let x = min(max(column, 0), size.columns - 1)
        // Gather cells of just this logical line. The two halves of a wide glyph occupy one token.
        var spans: [(start: Viewport.Cell, end: Viewport.Cell, group: Int)] = []
        var selected = 0
        for index in logicalRows(containing: y) {
            let row = self.row(atAbsoluteIndex: index)
            let end = max(textEnd(in: index), index == y ? x + 1 : 0)
            var c = 0
            while c < end {
                let cell = row[c]
                let last = c + max(1, cell.width) - 1
                if index == y, (c...last).contains(x) { selected = spans.count }
                spans.append((.init(row: index, column: c), .init(row: index, column: last), Self.wordGroup(cell.text)))
                c = last + 1
            }
        }
        var first = selected, last = selected
        let group = spans[selected].group
        while first > 0 && spans[first - 1].group == group { first -= 1 }
        while last + 1 < spans.count && spans[last + 1].group == group { last += 1 }
        return Selection(anchor: spans[first].start, head: spans[last].end)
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

extension Terminal.Cell {
    /// The cell's copied or spoken text, where an empty cell reads as a space. Spoken concealed text reads as
    /// one space per UTF-16 unit, so spoken and copied text share every range.
    package func text(spoken: Bool) -> String {
        if text.isEmpty { return " " }
        return spoken && style.invisible ? String(repeating: " ", count: text.utf16.count) : text
    }
}
