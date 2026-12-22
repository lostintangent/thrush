// Reflows soft-wrapped lines on the normal screen when the column count changes.
// The alternate screen keeps fixed row positions so an application can redraw its layout.

extension Terminal {
    /// How many rows a grid `rows` tall moves from the screen into history, or back out when it's negative. The
    /// core's resize moves its rows by it, so a view that puts the old grid's rows where the new grid will show
    /// them moves nothing when the resized screen arrives. Columns that change too reflow the rows afterward.
    package func rowsIntoHistory(resizingTo rows: Int) -> Int {
        Terminal.Buffer.rowsIntoHistory(from: size.rows, to: rows, cursorRow: cursorRow, history: history.currentShellCount)
    }
}

extension Terminal.Buffer {
    /// A shorter screen discards rows below the cursor before it scrolls the cursor into view. A taller screen
    /// pulls this shell's history back above a cursor on the bottom row, and adds blank rows below otherwise.
    static func rowsIntoHistory(from oldRows: Int, to newRows: Int, cursorRow: Int, history: Int) -> Int {
        if newRows < oldRows { return max(0, cursorRow + 1 - newRows) }
        return cursorRow == oldRows - 1 ? -min(history, newRows - oldRows) : 0
    }

    /// Puts history's rows and the screen's in one list, changes the height and then the width there, and takes the
    /// screen back from around the cursor. Keeps `prompt` rows above the cursor as they are, with the cursor's line, as
    /// `reflow` says.
    mutating func resize(to newSize: Terminal.Size, keepingRowsAbove prompt: Int, generation: inout UInt64) {
        // A saved cursor stays on the screen, since a replay can only save it there. It's all an inactive
        // alternate screen has to resize.
        defer {
            saved.row = min(saved.row, history.currentShellCount + newSize.rows - 1)
            saved.column = min(saved.column, newSize.columns - 1)
        }
        guard !rows.isEmpty else { return }
        let limit = history.limit
        // Rows in the list: the first of this shell's, the cursor's, the saved cursor's and the top of the screen.
        // The program can draw only on its own screen, so no row above `shell` ever comes down onto it.
        var shell = history.previousShellCount
        var cursor = history.count + row
        var savedRow = shell + saved.row
        var top = history.count + Self.rowsIntoHistory(from: size.rows, to: newSize.rows, cursorRow: row,
                                                       history: history.currentShellCount)
        var lines = history.removeRows()
        lines += visible
        fill(&lines, to: top + newSize.rows, columns: newSize.columns, generation: generation)
        // Rows that history has no room for go before a wider screen can join them.
        let dropped = max(0, top - limit)
        lines.removeFirst(dropped)
        (shell, savedRow) = (max(0, shell - dropped), max(0, savedRow - dropped))
        (cursor, top) = (cursor - dropped, top - dropped)

        if newSize.columns != size.columns {
            if alternate {
                // The alternate screen doesn't reflow. A narrower one drops the columns it no longer shows,
                // and a wider one shows blanks there until the program redraws.
                for index in lines.indices { lines[index].truncate(to: newSize.columns) }
            } else {
                // The cursor keeps its row while history gives or takes the rows the lines above it gain or lose. On a
                // screen that hasn't scrolled, it moves with its line, as far as the bottom row.
                let row = top > shell ? cursor - top : newSize.rows - 1
                lines = reflow(lines, to: newSize, keeping: max(shell, cursor - prompt)...cursor, shell: &shell,
                               cursor: &cursor, saved: &savedRow, generation: generation)
                top = max(shell, cursor - row)
                fill(&lines, to: top + newSize.rows, columns: newSize.columns, generation: generation)
            }
        }
        // Distinct row generations let a renderer recognize moving lines after the next scroll.
        for index in lines.indices {
            generation &+= 1
            lines[index].generation = generation
        }
        rows = Array(lines[top...])
        // A screen that takes every row shares their storage, so history lets it go rather than copy it.
        if top == 0 { lines = [] } else { lines.removeSubrange(top...) }
        history = Terminal.History(consume lines, limit: limit, previousShellCount: shell)
        saved.row = max(0, savedRow - max(shell, top - limit))
        (row, column) = (cursor - top, min(column, newSize.columns - 1))
        head = 0
        size = newSize
        scrollRegion = 0...(newSize.rows - 1)
        tabs.resize(to: newSize.columns)
    }

    /// Ends the list at `count` rows, with blank rows where it's short.
    private func fill(_ lines: inout [Terminal.Row], to count: Int, columns: Int, generation: UInt64) {
        lines.removeLast(max(0, lines.count - count))
        lines += repeatElement(Terminal.Row(columns: columns, generation: generation), count: count - lines.count)
    }

    /// Leaves out the history a resize to `newSize` can't bring onto the screen: previous shells, which never come
    /// down, and this shell's rows above the last ones a reflow could pull up. Widening r times joins about r old
    /// rows into each new one, and a taller screen takes a row from history for each row it adds, so 2r + 1 new
    /// screens of rows cover both with room to spare.
    mutating func keepHistoryForScreen(resizingTo newSize: Terminal.Size) {
        let widening = (newSize.columns + size.columns - 1) / size.columns
        let start = max(history.previousShellCount, history.count - (2 * widening + 1) * newSize.rows)
        guard start > 0 else { return }
        saved.row = max(0, saved.row - (start - history.previousShellCount))
        history = Terminal.History(Array(history[start...]), limit: history.limit)
    }

    /// Rewraps each logical line, a row and the soft wraps right after it, at a new width. The lines on the rows in
    /// `kept` keep their rows, cut or extended: the cursor's line, which the program writing it redraws at the new
    /// width, and the rest of a prompt that a shell draws again from its top. The first row of this shell's, the
    /// cursor's and the saved cursor's each follow their line.
    ///
    /// It works up from the bottom, so it can stop once history is full.
    private func reflow(_ lines: [Terminal.Row], to newSize: Terminal.Size, keeping kept: ClosedRange<Int>,
                        shell: inout Int, cursor: inout Int, saved: inout Int, generation: UInt64) -> [Terminal.Row] {
        let old = (shell: shell, cursor: cursor, saved: saved)
        // Each counts up from the bottom until every line is done. One whose line isn't reached stays at the top, and a
        // saved cursor below the last line, on a row a shorter screen discarded, stays below it.
        (shell, cursor, saved) = (.max, .max, saved < lines.count ? .max : lines.count - saved)
        var newestFirst: [Terminal.Row] = []
        newestFirst.reserveCapacity(lines.count)
        var reflowed: [Terminal.Row] = []
        var end = lines.count
        while end > 0, end > old.cursor || newestFirst.count < cursor + newSize.rows + history.limit {
            var start = end - 1
            while start > 0, start != old.shell, lines[start].isWrapped { start -= 1 }
            let line = start..<end, below = newestFirst.count
            if kept.overlaps(line) || line.count == 1 && lines[start].trimmedLength <= newSize.columns {
                for var row in lines[line].reversed() {
                    row.truncate(to: newSize.columns)
                    newestFirst.append(row)
                }
            } else {
                appendReflowed(lines[line], oldWidth: size.columns, newWidth: newSize.columns, generation: generation,
                               to: &reflowed)
                if newSize.columns > size.columns {
                    // A wider line drops the rows it empties.
                    while reflowed.count > 1, reflowed.last!.trimmedLength == 0 { reflowed.removeLast() }
                }
                while let row = reflowed.popLast() { newestFirst.append(row) }
            }
            func moved(_ row: Int) -> Int { max(below + 1, newestFirst.count - (row - start)) }
            if line.contains(old.shell) { shell = moved(old.shell) }
            if line.contains(old.cursor) { cursor = moved(old.cursor) }
            if line.contains(old.saved) { saved = moved(old.saved) }
            end = start
        }
        let count = newestFirst.count
        (shell, cursor, saved) = (max(0, count - shell), count - cursor, max(0, count - saved))
        newestFirst.reverse()
        return newestFirst
    }

    /// The cells a row contributes to its logical line. A continued row runs to the edge, or stops
    /// one cell short when a wide glyph wrapped from its last column. The last row ends at its text.
    private func usedLength(of group: ArraySlice<Terminal.Row>, at index: Int, width: Int) -> Int {
        if index + 1 == group.endIndex { return group[index].trimmedLength }
        let wideWrapped = group[index].stored(at: width - 1).glyph == 0 && group[index + 1].stored(at: 0).width == 2
        return wideWrapped ? width - 1 : width
    }

    /// Rewraps a logical line's rows at a new width, keeping the first row's cells in place.
    /// A wide glyph that would straddle an edge starts on the next row.
    private func appendReflowed(
        _ source: ArraySlice<Terminal.Row>, oldWidth: Int, newWidth: Int,
        generation: UInt64, to result: inout [Terminal.Row]
    ) {
        let first = result.count
        var dest = source.first!
        var used = 0
        for index in source.indices {
            let line = source[index]
            let end = usedLength(of: source, at: index, width: oldWidth)
            var column = 0
            while column < end {
                var count = min(end - column, newWidth - used)
                if count > 0, used + count == newWidth, line.stored(at: column + count - 1).width == 2 {
                    count -= 1
                }
                if index == source.startIndex, column == 0 {
                    // The first row already holds the cells that start the line.
                    dest.fillWithBlanks(count..<oldWidth)
                    dest.truncate(to: newWidth)
                } else {
                    dest.copy(column..<(column + count), from: line, to: used)
                }
                used += count
                column += count
                if column < end {
                    result.append(dest)
                    dest = Terminal.Row(columns: newWidth, generation: generation, wrapped: true)
                    used = 0
                }
            }
        }
        // A narrowed line that keeps its rows keeps what its last row held past the text, such as a background
        // filled to the edge.
        if newWidth < oldWidth, result.count - first + 1 == source.count {
            dest.copy(used..<newWidth, from: source.last!, to: used)
        }
        result.append(dest)
    }
}
