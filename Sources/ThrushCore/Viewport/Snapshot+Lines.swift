/// A logical line is a row and the soft-wrapped rows that continue it. Row indexes here count from the
/// oldest row in history.
extension Terminal.Snapshot {
    /// History's rows and the screen's.
    package var count: Int { history.count + rows.count }

    /// The rows of the logical line that holds row `index`.
    package func logicalRows(containing index: Int) -> ClosedRange<Int> {
        var first = index, last = index
        while first > 0 && row(atAbsoluteIndex: first).isWrapped { first -= 1 }
        while last + 1 < count && row(atAbsoluteIndex: last + 1).isWrapped { last += 1 }
        return first...last
    }

    /// The columns row `index` gives its logical line. A row that wraps on runs to the edge, unless a wide
    /// character that couldn't fit in the last column left that cell unused. Out of line, so its callers share one
    /// copy of its row lookups.
    @inline(never)
    package func textEnd(in index: Int) -> Int {
        textEnd(of: row(atAbsoluteIndex: index), before: index + 1 < count ? row(atAbsoluteIndex: index + 1) : nil)
    }

    /// The columns `line` gives its logical line, as ``textEnd(in:)`` counts them, from the row after it.
    func textEnd(of line: Terminal.Row, before next: Terminal.Row?) -> Int {
        guard let next, next.isWrapped else { return line.trimmedLength }
        return line.trimmedLength < size.columns && next[0].width == 2 ? size.columns - 1 : size.columns
    }

    /// The last `count` lines, as a copy of them reads, where a line the program wrapped counts once. Blank rows
    /// below the last text don't count.
    package func text(lastLines count: Int) -> String {
        var last = self.count - 1
        while last >= 0 && row(atAbsoluteIndex: last).trimmedLength == 0 { last -= 1 }
        var first = last + 1, lines = 0
        while lines < count && first > 0 {
            first = logicalRows(containing: first - 1).lowerBound
            lines += 1
        }
        guard first <= last else { return "" }
        return text(in: Selection(anchorRow: first, anchorColumn: 0, headRow: last, headColumn: size.columns - 1))
    }

    /// The UTF-8 text of the logical line in `rows`. Cells a row leaves unwritten before it wraps read as spaces.
    package func text(of rows: ClosedRange<Int>) -> [UInt8] {
        var text: [UInt8] = []
        for index in rows {
            let line = row(atAbsoluteIndex: index)
            text += line.text.utf8
            text += repeatElement(UInt8(ascii: " "), count: max(0, textEnd(in: index) - line.trimmedLength))
        }
        return text
    }
}
