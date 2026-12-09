/// Find: the query's matches in the content, which follow the text through output, eviction, reflow and replay,
/// and the current match that next and previous move from, as docs/design/find.md describes. Matches are numbered
/// from the newest, and next goes older, up the screen.
extension Viewport {
    /// The index in ``matches`` of the current match, or nil when none starts where the current match was. Out of
    /// line, so ``frame(width:height:theme:marksLinks:showsCursor:focused:at:blinksCursor:reducesMotion:)`` and the
    /// other callers share one copy.
    package var currentMatch: Int? {
        @inline(never) get {
            guard let start = currentMatchStart else { return nil }
            let index = matches.count(startingBefore: start)
            return index < matches.count && matches[index].anchor == start ? index : nil
        }
    }

    /// The current match's number, counting from 1 at the newest, or 0 when none is current.
    package var currentMatchNumber: Int { currentMatch.map { matches.count - $0 } ?? 0 }

    /// Finds `query` and makes the next match current, one older than the current match, then shows it below the
    /// canvas's top `barHeight` pixels. With a new query or Match Case changed, the current match is instead the
    /// newest that starts at or before the current match's start, or else the end of the last row shown.
    package mutating func findNext(_ query: String, matchCase: Bool, barHeight: Int = 0) {
        find(query, matchCase: matchCase, older: true, barHeight: barHeight)
    }

    /// Finds `query` and makes the previous match current, one newer than the current match, as
    /// ``findNext(_:matchCase:barHeight:)`` does.
    package mutating func findPrevious(_ query: String, matchCase: Bool, barHeight: Int = 0) {
        find(query, matchCase: matchCase, older: false, barHeight: barHeight)
    }

    /// Clears the query and selects the current match, leaving the view where it is.
    package mutating func endFind() {
        if let index = currentMatch { selection = matches[index] }
        (query, matches, currentMatchStart) = ([], [], nil)
    }

    /// Finds `text` and makes the match one older or one newer current, as ``findNext(_:matchCase:barHeight:)``
    /// describes.
    private mutating func find(_ text: String, matchCase: Bool, older: Bool, barHeight: Int) {
        var query: [UInt32] = []
        Self.appendScalars(of: text, foldingCase: !matchCase, to: &query)
        let isNew = query != self.query || matchCase != matchesCase
        if isNew {
            (self.query, matchesCase) = (query, matchCase)
            findMatches()
        }
        showMatch(older: isNew ? nil : older, barHeight: barHeight)
    }

    /// Makes a match current, pops it and shows it below the canvas's top `barHeight` pixels: the one `older` or
    /// newer than the current match, or with `older` nil the newest that starts at or before the current match's
    /// start, or else the end of the last row shown.
    mutating func showMatch(older: Bool?, barHeight: Int = 0) {
        guard !matches.isEmpty else { return }
        // The matches that start at or before the current match's start, or the end of the last row shown.
        let before = matches.count(startingBefore: currentMatchStart.map { Cell(row: $0.row, column: $0.column + 1) }
            ?? Cell(row: lastShownRow + 1, column: 0))
        var index = max(0, before - 1)
        if let start = currentMatchStart, let older {
            let isCurrent = before > 0 && matches[before - 1].anchor == start
            index = ((older ? before - 1 - (isCurrent ? 1 : 0) : before) + matches.count) % matches.count
        }
        currentMatchStart = matches[index].anchor
        rows.findPop.start()
        reveal(matches[index].anchorRow...matches[index].headRow, barHeight: barHeight)
    }

    /// Finds the query's matches in the whole content again. Out of line, so the changes that find them all again
    /// share one copy.
    @inline(never)
    mutating func findMatches() {
        matches.removeAll()
        guard let box, !query.isEmpty else { return }
        box.terminal.appendMatches(of: query, foldingCase: !matchesCase, from: Cell(row: 0, column: 0), to: &matches)
    }

    /// Updates the matches after output on the same grid and screen, from `old` and the rows evicted since. A row in
    /// history never changes, so the matches that end before the old screen's first row stay where they were, and
    /// only the rest are found again. That finds what finding them all again would, except in a line that eviction
    /// cut, which keeps the matches it had.
    mutating func updateMatches(from old: Box, discarded: Int) {
        guard let box, !query.isEmpty else { return }
        let evicted = matches.count(startingBefore: Cell(row: discarded, column: 0))
        var kept = matches.count - evicted
        if discarded > 0 {
            if let start = currentMatchStart {
                currentMatchStart = start.row >= discarded
                    ? Cell(row: start.row - discarded, column: start.column) : nil
            }
            for index in evicted..<matches.count { matches[index - evicted] = matches[index].shifted(by: -discarded) }
        }
        let screen = max(0, old.terminal.history.count - discarded)
        while kept > 0, matches[kept - 1].headRow >= screen { kept -= 1 }
        while matches.count > kept { matches.removeLast() }
        // A match can cross into the old screen from as many columns before it as twice the query's scalars, when
        // each is a wide character, so the scan starts that far back along the line, or at its start.
        // Each row a line wraps from gives it at least all its columns but one.
        var row = screen
        while row > 0, (screen - row) * (box.terminal.size.columns - 1) < 2 * query.count,
              box.terminal.row(atAbsoluteIndex: row).isWrapped {
            row -= 1
        }
        var start = Cell(row: row, column: 0)
        if let last = matches.last { start = max(start, Cell(row: last.headRow, column: last.headColumn + 1)) }
        box.terminal.appendMatches(of: query, foldingCase: !matchesCase, from: start, to: &matches)
    }

    /// Appends the values of `text`'s scalars, with their case folded when `foldingCase`. Out of line, so the query
    /// and clusters share it, and through an array, whose decoder the links already use.
    @inline(never)
    static func appendScalars(of text: String, foldingCase: Bool, to scalars: inout [UInt32]) {
        for scalar in Array(text.unicodeScalars) { scalars.append(foldingCase ? fold(scalar.value) : scalar.value) }
    }

    /// Unicode's simple case folding of `scalar`, a bit for ASCII and a run in ``foldRuns`` past it.
    @inline(never)
    static func fold(_ scalar: UInt32) -> UInt32 {
        if scalar < 0x80 { return scalar &- 0x41 < 26 ? scalar | 0x20 : scalar }
        let runs = foldRuns
        var low = 0, high = runs.count / 3
        while low < high {
            let middle = (low + high) / 2
            if runs[3 * middle] <= scalar { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return scalar }
        let distance = scalar - runs[3 * low - 3], shape = runs[3 * low - 2], stride = (shape & 1) + 1
        guard distance < shape >> 1 * stride, distance % stride == 0 else { return scalar }
        let offset = runs[3 * low - 1]
        return scalar &+ (offset >> 1 ^ (0 &- (offset & 1)))
    }

    /// The three numbers of each run in ``foldRunBytes``, with its first scalar in place of how far that is past the
    /// first scalar of the run before.
    static let foldRuns: [UInt32] = {
        var runs: [UInt32] = [], number: UInt32 = 0, first: UInt32 = 0
        for byte in foldRunBytes {
            number = number << 7 | UInt32(byte & 127)
            guard byte < 128 else { continue }
            if runs.count % 3 == 0 { (first, number) = (first + number, first + number) }
            runs.append(number)
            number = 0
        }
        return runs
    }()
}

extension [Selection] {
    /// How many of these matches, oldest first, start before `cell`. Out of line, so its callers share one copy.
    @inline(never)
    func count(startingBefore cell: Viewport.Cell) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].anchor < cell { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

extension Terminal {
    /// Appends the matches of `query`'s scalars that start at or after `start`, reading each line from `start`'s
    /// row to the end of the content as a copy does. A blank cell and an image's placeholder read as a space, a wide
    /// cell's second column adds nothing and a cluster adds each of its scalars. A match starts and ends on cell
    /// boundaries, and the scan resumes after it, so matches never overlap.
    func appendMatches(of query: [UInt32], foldingCase: Bool, from start: Viewport.Cell,
                       to matches: inout [Selection]) {
        // Each scalar of a line, and its cell: the cell's row in the line shifted left by 16, then its column
        // shifted left by 1, with 1 when the cell is wide.
        var text: [UInt32] = [], cells: [UInt32] = []
        var row = start.row
        while row < rowCount {
            let line = row
            // Emptied in place, which keeps their storage in less code than `removeAll(keepingCapacity:)`.
            text.removeSubrange(text.indices)
            cells.removeSubrange(cells.indices)
            repeat {
                let shown = self.row(atAbsoluteIndex: row), end = textEnd(in: row)
                let place = UInt32(row - line) << 16
                // The column of the row's next cluster, at or after `column`.
                var column = 0, cluster = -1
                while column < end {
                    if cluster < column {
                        cluster = .max
                        for (key, _) in shown.clusters where key >= column { cluster = min(cluster, key) }
                    }
                    let cell = shown.stored(at: column)
                    if column == cluster {
                        if cell.scalar == Placeholder.scalar {
                            text.append(0x20)
                        } else {
                            Viewport.appendScalars(of: shown.clusters[column]!, foldingCase: foldingCase, to: &text)
                        }
                    } else {
                        let scalar = cell.scalar == 0 || cell.scalar == Placeholder.scalar ? 0x20 : cell.scalar
                        text.append(foldingCase ? Viewport.fold(scalar) : scalar)
                    }
                    let at = place | UInt32(column) << 1 | (cell.width == 2 ? 1 : 0)
                    while cells.count < text.count { cells.append(at) }
                    column += max(1, cell.width)
                }
                row += 1
            } while row < rowCount && self.row(atAbsoluteIndex: row).isWrapped
            var index = 0
            if line == start.row { while index < cells.count, cells[index] < UInt32(start.column) << 1 { index += 1 } }
            while index + query.count <= text.count {
                let end = index + query.count
                var length = 0
                while length < query.count, text[index + length] == query[length] { length += 1 }
                if length == query.count, index == 0 || cells[index - 1] != cells[index],
                   end == text.count || cells[end] != cells[end - 1] {
                    let anchor = cells[index], head = cells[end - 1]
                    matches.append(Selection(anchorRow: line + Int(anchor >> 16),
                                             anchorColumn: Int(anchor & 0xffff) >> 1, headRow: line + Int(head >> 16),
                                             headColumn: Int(head & 0xffff) >> 1 + Int(head & 1)))
                    index = end
                } else {
                    index += 1
                }
            }
        }
    }
}
