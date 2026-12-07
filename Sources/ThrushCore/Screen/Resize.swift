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

    /// Keeps `prompt` rows above the cursor as they are, with the cursor's line, as `reflowWider` says.
    mutating func resize(to newSize: Terminal.Size, keepingRowsAbove prompt: Int, revision: inout UInt64) {
        // A saved cursor stays on the screen, since a replay can only save it there. It's all an inactive
        // alternate screen has to resize.
        defer {
            saved.row = min(saved.row, history.currentShellCount + newSize.rows - 1)
            saved.column = min(saved.column, newSize.columns - 1)
        }
        guard !rows.isEmpty else { return }
        guard history.previousShellCount > 0 else {
            resizeCurrentShell(to: newSize, keepingRowsAbove: prompt, revision: &revision)
            return
        }
        // The new program can draw only on its own screen. A taller viewport must never
        // pull a previous shell's lines into it, even when the cursor is at the bottom.
        let previousShells = history.retainingPreviousShells()
        history = Terminal.History(Array(history.dropFirst(previousShells.count)), limit: history.limit)
        let oldColumns = size.columns
        resizeCurrentShell(to: newSize, keepingRowsAbove: prompt, revision: &revision)
        prependPreviousShells(previousShells, fromColumns: oldColumns, revision: &revision)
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

    mutating func prependPreviousShells(_ previousShells: Terminal.History, fromColumns columns: Int,
                                        revision: inout UInt64) {
        guard !previousShells.isEmpty else { return }
        var combined = previousShells
        if columns != size.columns {
            // A blank live row leaves every line of the old transcript eligible for reflow.
            var transcript = Self(size: .init(columns: columns, rows: 1))
            transcript.history = previousShells
            transcript.resizeCurrentShell(to: .init(columns: size.columns, rows: 1), keepingRowsAbove: 0,
                                          revision: &revision)
            combined = transcript.history
        }
        combined.markPreviousShells()
        for var row in history { combined.append(&row) }
        history = combined
    }

    private mutating func resizeCurrentShell(to newSize: Terminal.Size, keepingRowsAbove prompt: Int,
                                             revision: inout UInt64) {
        let generation = revision
        let oldSize = size
        let blank = Terminal.Row(columns: newSize.columns, generation: generation)
        var base = history.count
        var lines = history.removeRows()
        lines.append(contentsOf: visible)

        let moved = Self.rowsIntoHistory(from: oldSize.rows, to: newSize.rows, cursorRow: row, history: base)
        base += moved
        row -= moved
        if newSize.rows > oldSize.rows {
            lines.append(contentsOf: repeatElement(blank, count: newSize.rows - oldSize.rows + moved))
        } else {
            lines.removeLast(oldSize.rows - newSize.rows - moved)
        }
        let maxCount = history.limit + newSize.rows
        if lines.count > maxCount {
            let trim = lines.count - maxCount
            lines.removeFirst(trim)
            base = max(0, base - trim)
            saved.row = max(0, saved.row - trim)
        }
        column = min(column, newSize.columns - 1)
        row = min(row, newSize.rows - 1)

        if oldSize.columns != newSize.columns {
            if alternate {
                // The alternate screen doesn't reflow. A narrower one drops the columns it no longer shows,
                // and a wider one shows blanks there until the program redraws.
                for index in lines.indices { lines[index].truncate(to: newSize.columns) }
            } else if newSize.columns < oldSize.columns {
                reflowNarrower(&lines, base: base, prompt: prompt, oldWidth: oldSize.columns, newSize: newSize,
                               maxCount: maxCount, generation: generation)
            } else {
                reflowWider(&lines, base: base, prompt: prompt, oldWidth: oldSize.columns, newWidth: newSize.columns,
                            generation: generation)
            }
        }

        // Widening can join more rows than history holds, and blank rows fill the screen below them.
        if lines.count < newSize.rows {
            lines.append(contentsOf: repeatElement(blank, count: newSize.rows - lines.count))
        }
        // Distinct row generations let a renderer recognize moving lines after the next scroll.
        for index in lines.indices {
            revision &+= 1
            lines[index].generation = revision
        }
        let historyEnd = lines.count - newSize.rows
        rows = Array(lines[historyEnd...])
        // A screen that takes every row shares their storage, so history lets it go rather than copy it.
        if historyEnd == 0 { lines = [] } else { lines.removeSubrange(historyEnd...) }
        history = Terminal.History(consume lines, limit: history.limit)
        head = 0
        size = newSize
        scrollRegion = 0...(newSize.rows - 1)
        tabs.resize(to: newSize.columns)
    }

    /// A logical line comprises its first physical row and all immediately following soft wraps.
    /// Widening joins each logical line's rows and drops the rows it empties. Neither widening nor
    /// narrowing rewraps the cursor's line, which the program writing it redraws at the new width, or the lines
    /// on the `prompt` rows above it, which a shell that draws its whole prompt again redraws from their top.
    /// The cursor stays on its line. The rows lines above it give up pull history down, and then the cursor
    /// up, and blank rows at the bottom take the place of the ones lines below it give up.
    private mutating func reflowWider(
        _ lines: inout [Terminal.Row], base: Int, prompt: Int, oldWidth: Int, newWidth: Int, generation: UInt64
    ) {
        let cursor = base + row
        let top = cursor - prompt
        var result: [Terminal.Row] = []
        result.reserveCapacity(lines.count)
        var removedAbove = 0
        var removedBelow = 0
        var removedAboveSaved = 0
        var start = 0
        while start < lines.count {
            var end = start + 1
            while end < lines.count, lines[end].isWrapped { end += 1 }
            let group = start..<end
            start = end
            if group.count == 1 || group.lowerBound <= cursor && group.upperBound > top {
                for var line in lines[group] {
                    line.truncate(to: newWidth)
                    result.append(line)
                }
                continue
            }
            let first = result.count
            appendReflowed(lines[group], oldWidth: oldWidth, newWidth: newWidth, generation: generation, to: &result)
            while result.count > first + 1, result.last!.trimmedLength == 0 { result.removeLast() }
            let removed = group.count - (result.count - first)
            if group.lowerBound > cursor { removedBelow += removed } else { removedAbove += removed }
            // A saved cursor in a joined line moves up at most to the line's last row.
            if group.upperBound <= saved.row { removedAboveSaved += removed }
            else if group.contains(saved.row) { removedAboveSaved += max(0, saved.row - (group.lowerBound + result.count - first - 1)) }
        }
        if removedBelow > 0 {
            result.append(contentsOf: repeatElement(Terminal.Row(columns: newWidth, generation: generation), count: removedBelow))
        }
        row = max(0, row - max(0, removedAbove - base))
        saved.row = max(0, saved.row - removedAboveSaved)
        lines = result
    }

    /// Rewraps each line but the cursor's, working up from the bottom, and sets the rows a line adds aside until
    /// every line is done. The cursor stays on its line. The rows lines above it add go into history, so the cursor
    /// keeps its row, except on a screen that hasn't scrolled, where the cursor first moves down with its line as
    /// far as the bottom row. The rows lines below it add push rows off the bottom, as a shorter screen discards
    /// rows below the cursor, and the program redraws them.
    private mutating func reflowNarrower(
        _ lines: inout [Terminal.Row], base: Int, prompt: Int, oldWidth: Int, newSize: Terminal.Size,
        maxCount: Int, generation: UInt64
    ) {
        let cursor = base + row
        let top = cursor - prompt
        // A line's rows past its old ones wait in `added` until every line is done.
        var insertions: [(boundary: Int, rows: Range<Int>)] = []
        var added: [Terminal.Row] = []
        var wrapped: [Terminal.Row] = []
        var addedAbove = 0
        var addedBelow = 0
        var addedAboveSaved = 0
        var end = lines.count
        // Lines above the last `maxCount` rows that stay fall out of history, so they aren't rewrapped.
        while end > 0, lines.count - end + addedAbove < maxCount {
            let last = end - 1
            var start = last
            while start > 0, lines[start].isWrapped { start -= 1 }
            let group = start..<end
            end = start
            guard lines[last].isWrapped || lines[last].trimmedLength > newSize.columns,
                  group.lowerBound > cursor || group.upperBound <= top else { continue }

            // A narrower line never needs fewer rows, so its first rows take the place of the old ones.
            wrapped.removeAll(keepingCapacity: true)
            appendReflowed(lines[group], oldWidth: oldWidth, newWidth: newSize.columns, generation: generation, to: &wrapped)
            lines.replaceSubrange(group, with: wrapped[..<group.count])
            let growth = wrapped.count - group.count
            guard growth > 0 else { continue }
            insertions.append((group.upperBound, added.count..<(added.count + growth)))
            added.append(contentsOf: wrapped[group.count...])
            if group.lowerBound > cursor { addedBelow += growth } else { addedAbove += growth }
            if group.upperBound <= saved.row { addedAboveSaved += growth }
        }

        if !insertions.isEmpty {
            let shift = base == 0 ? min(addedAbove, newSize.rows - 1 - row) : 0
            row += shift
            var expanded: [Terminal.Row] = []
            expanded.reserveCapacity(lines.count + added.count)
            var next = 0
            for insertion in insertions.reversed() {
                expanded.append(contentsOf: lines[next..<insertion.boundary])
                expanded.append(contentsOf: added[insertion.rows])
                next = insertion.boundary
            }
            expanded.append(contentsOf: lines[next...])
            expanded.removeLast(addedBelow + shift)
            let trim = max(0, expanded.count - maxCount)
            expanded.removeFirst(trim)
            saved.row = max(0, saved.row + addedAboveSaved - trim)
            lines = expanded
        }
        for index in lines.indices { lines[index].truncate(to: newSize.columns) }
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
