/// Find: the query's matches in the content, which follow the text through output, eviction, reflow and replay,
/// and the current match that next and previous move from, as docs/design/find.md describes. Matches are numbered
/// from the newest, and next goes older, up the screen.
extension Viewport {
    /// The index in ``matches`` of the current match, or nil when none starts where the current match was.
    package var currentMatch: Int? {
        guard let start = currentMatchStart else { return nil }
        let index = matches.count(startingBefore: start)
        return index < matches.count && matches[index].anchor == start ? index : nil
    }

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

    private mutating func find(_ text: String, matchCase: Bool, older: Bool, barHeight: Int) {
        let query = text.unicodeScalars.map { matchCase ? $0.value : Self.fold($0.value) }
        let isNew = query != self.query || matchCase != matchesCase
        if isNew {
            (self.query, matchesCase) = (query, matchCase)
            searchAgain()
        }
        guard !matches.isEmpty else { return }
        var index: Int
        if let start = currentMatchStart, !isNew {
            index = matches.count(startingBefore: start)
            let isCurrent = index < matches.count && matches[index].anchor == start
            index = ((older ? index - 1 : index + (isCurrent ? 1 : 0)) + matches.count) % matches.count
        } else {
            let anchor = currentMatchStart.map { Cell(row: $0.row, column: $0.column + 1) }
                ?? Cell(row: lastShownRow + 1, column: 0)
            index = max(0, matches.count(startingBefore: anchor) - 1)
        }
        currentMatchStart = matches[index].anchor
        reveal(matches[index].anchorRow...matches[index].headRow, barHeight: barHeight)
    }

    /// Searches the whole content again.
    mutating func searchAgain() {
        matches.removeAll()
        guard let source, !query.isEmpty else { return }
        source.appendMatches(of: query, foldingCase: !matchesCase, from: Cell(row: 0, column: 0), to: &matches)
    }

    /// Updates the matches after output on the same grid and screen, from `old` and the rows evicted since. A row in
    /// history never changes, so the matches that end before the old screen's first row stay where they were, and
    /// only the rest are searched again. That finds what searching everything would, except in a line that eviction
    /// cut, which keeps the matches it had.
    mutating func updateMatches(from old: Terminal.Snapshot, discarded: Int) {
        guard let source, !query.isEmpty else { return }
        if discarded > 0 {
            if let start = currentMatchStart {
                currentMatchStart = start.row >= discarded ? Cell(row: start.row - discarded, column: start.column) : nil
            }
            matches.removeFirst(matches.count(startingBefore: Cell(row: discarded, column: 0)))
            for index in matches.indices { matches[index] = matches[index].shifted(by: -discarded) }
        }
        let screen = max(0, old.history.count - discarded)
        while let last = matches.last, last.headRow >= screen { matches.removeLast() }
        // A match can cross into the old screen from as many columns before it as twice the query's scalars, when
        // each is a wide character, so the search starts that far back along the line, or at its start.
        var row = screen, columns = 0
        while row > 0, columns < 2 * query.count, source.row(atAbsoluteIndex: row).isWrapped {
            row -= 1
            columns += source.textEnd(in: row)
        }
        var start = Cell(row: row, column: 0)
        if let last = matches.last { start = max(start, Cell(row: last.headRow, column: last.headColumn + 1)) }
        source.appendMatches(of: query, foldingCase: !matchesCase, from: start, to: &matches)
    }

    /// Unicode's simple case folding of `scalar`, a bit for ASCII and a run in ``foldRuns`` past it.
    static func fold(_ scalar: UInt32) -> UInt32 {
        if scalar < 0x80 { return scalar &- 0x41 < 26 ? scalar | 0x20 : scalar }
        let runs = foldRuns
        var low = 0, high = runs.count / 2
        while low < high {
            let middle = (low + high) / 2
            if runs[2 * middle] >> 8 <= scalar { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return scalar }
        let run = runs[2 * low - 2], distance = scalar - run >> 8, stride = (run & 1) + 1
        guard distance < (run >> 1 & 127) * stride, distance % stride == 0 else { return scalar }
        return scalar &+ runs[2 * low - 1]
    }
}

extension [Selection] {
    /// How many of these matches, oldest first, start before `cell`.
    func count(startingBefore cell: Viewport.Cell) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if self[middle].anchor < cell { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

extension Terminal.Snapshot {
    /// Appends the matches of `query`'s scalars that start at or after `start`, reading each line from `start`'s
    /// row to the end of the content as a copy does. A blank cell reads as a space, a wide cell's second column adds
    /// nothing and a cluster adds each of its scalars. A match starts and ends on cell boundaries, and the search
    /// resumes after it, so matches never overlap.
    func appendMatches(of query: [UInt32], foldingCase: Bool, from start: Viewport.Cell,
                       to matches: inout [Selection]) {
        guard let first = query.first else { return }
        // Each scalar of a line, and its place: its row in the line shifted left by 16, and its cell's column.
        var text: [UInt32] = [], places: [UInt32] = []
        var row = start.row, next = row < count ? self.row(atAbsoluteIndex: row) : nil
        while next != nil {
            let line = row
            text.removeAll(keepingCapacity: true)
            places.removeAll(keepingCapacity: true)
            repeat {
                let cells = next!, place = UInt32(row - line) << 16
                row += 1
                next = row < count ? self.row(atAbsoluteIndex: row) : nil
                let end = textEnd(of: cells, before: next)
                // The row's clusters in column order, so a cell finds its own without a lookup.
                let clustered = cells.clusters.isEmpty ? [] : cells.clusters.keys.sorted()
                var cluster = 0, column = 0
                while column < end {
                    let cell = cells.stored(at: column)
                    while cluster < clustered.count, clustered[cluster] < column { cluster += 1 }
                    if cluster < clustered.count, clustered[cluster] == column {
                        for scalar in cells.clusters[column]!.unicodeScalars {
                            text.append(foldingCase ? Viewport.fold(scalar.value) : scalar.value)
                            places.append(place | UInt32(column))
                        }
                    } else {
                        let scalar = cell.scalar == 0 ? 0x20 : cell.scalar
                        text.append(foldingCase ? Viewport.fold(scalar) : scalar)
                        places.append(place | UInt32(column))
                    }
                    column += max(1, cell.width)
                }
            } while next?.isWrapped == true
            var index = line == start.row ? places.firstIndex { $0 >= UInt32(start.column) } ?? places.count : 0
            while index + query.count <= text.count {
                let end = index + query.count
                guard text[index] == first, index == 0 || places[index - 1] != places[index],
                      end == text.count || places[end] != places[end - 1],
                      text[index + 1..<end].elementsEqual(query[1...])
                else {
                    index += 1
                    continue
                }
                let head = places[end - 1], headRow = line + Int(head >> 16), headColumn = Int(head & 0xffff)
                let wide = self.row(atAbsoluteIndex: headRow).stored(at: headColumn).width == 2
                matches.append(Selection(anchorRow: line + Int(places[index] >> 16), anchorColumn: Int(places[index] & 0xffff),
                                         headRow: headRow, headColumn: headColumn + (wide ? 1 : 0)))
                index = end
            }
        }
    }
}
