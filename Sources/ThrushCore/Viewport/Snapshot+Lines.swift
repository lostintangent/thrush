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
    /// character that couldn't fit in the last column left that cell unused.
    package func textEnd(in index: Int) -> Int {
        let line = row(atAbsoluteIndex: index)
        guard index + 1 < count, row(atAbsoluteIndex: index + 1).isWrapped else { return line.trimmedLength }
        if line.trimmedLength < size.columns && row(atAbsoluteIndex: index + 1)[0].width == 2 { return size.columns - 1 }
        return size.columns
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
