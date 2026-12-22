/// What the viewport hands a renderer and the reading surfaces: the rows it shows, the links in them with their runs on
/// the canvas, and the frame `RowBuilder` makes of those rows with the selection, the links and the part.
extension Viewport {
    /// A link the reader is about to open: under the pointer with the link modifier held, or pressed.
    package struct EngagedLink: Equatable {
        /// The link's number in the terminal, which every cell of the link carries in its style.
        package let number: UInt32
        /// Whether a press or a menu holds the link down.
        package let pressed: Bool
        /// Whether a copy of the link is lifted into its menu, which leaves the link's cells empty.
        package var lifted: Bool

        package init(number: UInt32, pressed: Bool, lifted: Bool = false) {
            (self.number, self.pressed, self.lifted) = (number, pressed, lifted)
        }

        package var mark: LinkMark { lifted ? .lifted : pressed ? .pressed : .engaged }
    }

    /// The link the frame shows engaged: the one a menu holds, which only the menu's close lets go, or else the one a
    /// press holds down, or else the one under the pointer while the link modifier is held.
    package var engagedLink: EngagedLink? { @inline(never) get {
        if let menuLink { return EngagedLink(number: menuLink.number, pressed: true, lifted: menuLink.lifted) }
        if let press, press.link != nil { return press.engaged }
        return pointedLink.map { EngagedLink(number: $0, pressed: false) }
    } }

    /// The content's rows in `range` as a frame takes them, which stay taken until the content or the range changes.
    /// Blank rows stand in for rows above history and below the screen, which a turn's frame can reach.
    private mutating func take(_ range: Range<Int>, from terminal: borrowing Terminal) -> [Terminal.Row] {
        if let taken, taken.range == range { return taken.rows }
        let content = 0..<terminal.rowCount, blank = Terminal.Row(columns: terminal.size.columns, generation: 0)
        let rows = range == terminal.history.count..<content.upperBound ? terminal.rows : range.map { row in
            content.contains(row) ? terminal.row(atAbsoluteIndex: row) : blank
        }
        taken = (range, rows)
        return rows
    }

    /// Where the cursor sits, whether or not it shows, with a pending wrap in the last column. It's nil while the
    /// cursor's row isn't shown.
    package var cursor: Cell? {
        guard let box, rowsShown.contains(historyCount + box.terminal.cursorRow) else { return nil }
        return Cell(row: historyCount + box.terminal.cursorRow,
                    column: min(box.terminal.cursorColumn, box.terminal.size.columns - 1))
    }

    /// The URLs found in the shown rows' plain text, read the first time something asks after the rows change.
    package var foundLinks: [LinkFinder.Found] {
        mutating get {
            guard let box else { return [] }
            if let found, found.rows == rowsShown { return found.links }
            let links = finder.find(in: box.terminal, rows: rowsShown)
            found = (rowsShown, links)
            return links
        }
    }

    /// Each link on the canvas once, with its runs there, in reading order: the program's links and the URLs found in
    /// its text. A link a program wraps or redraws across rows with one id has one number, so it has a run on each
    /// row, and so does a URL found across soft-wrapped rows.
    package mutating func visibleLinks() -> [LinkFinder.Found] {
        let rows = rowsOnCanvas
        var links = foundLinks
        for index in links.indices { links[index].runs.removeAll { !rows.contains($0.row) } }
        links.removeAll { $0.runs.isEmpty }
        for run in programLinkRuns(in: rows) {
            if let index = links.firstIndex(where: { $0.number == run.number }) {
                links[index].runs.append(run)
            } else if let link = link(in: run.start)?.link {
                links.append(LinkFinder.Found(number: run.number, link: link, runs: [run]))
            }
        }
        return links.sorted { $0.runs[0].start < $1.runs[0].start }
    }

    /// The runs on the canvas of the link with this number, top to bottom.
    package mutating func linkRuns(of number: UInt32) -> [LinkRun] {
        visibleLinks().first { $0.number == number }?.runs ?? []
    }

    /// The text a link shows across `runs`, as VoiceOver speaks it, with a space where it goes on in another row
    /// rather than wrapping onto it.
    package func linkText(_ runs: [LinkRun]) -> String {
        guard let box else { return "" }
        var text = ""
        for (index, run) in runs.enumerated() {
            let row = box.terminal.row(atAbsoluteIndex: run.row)
            if index > 0 {
                let previous = runs[index - 1]
                let wraps = row.isWrapped && run.row == previous.row + 1 && run.columns.lowerBound == 0
                if !wraps { text.append(" ") }
            }
            var column = run.columns.lowerBound
            while column < run.columns.upperBound {
                let cell = row.text(at: column, spoken: true)
                text.append(cell.text)
                column += max(1, cell.width)
            }
        }
        return text
    }

    /// The frame of the shown rows on a canvas `width` × `height` pixels at the metrics of the last layout, with
    /// the selection, find's matches, the found and engaged links and the part, as `RowBuilder.frame` describes, and
    /// what plays over them, with a landed command's bar in `accent`, or the theme's blue without one. Unless `marksLinks`, as where a pointer finds them,
    /// a link shows nothing until it's engaged. While a turn holds the frame, ``rowsAround`` more rows draw above and
    /// below them. With no content or before a layout there's no frame and nothing blinks, so the next terminal starts
    /// its blinks over.
    package mutating func frame(width: Int, height: Int, theme: TerminalTheme, accent: Terminal.RGB? = nil,
                                marksLinks: Bool = true, showsCursor: Bool = true, focused: Bool = true, at time: Double = 0,
                                cursorBlinks: Bool = false, cursorShape: Terminal.CursorShape = .block,
                                reducesMotion: Bool = false) -> Frame? {
        guard let box, let metrics else {
            stopAnimating()
            return nil
        }
        let drawn = rowsShown.lowerBound - rowsAround..<rowsShown.upperBound + rowsAround
        let shown = take(drawn, from: box.terminal), links = rowLinks(in: drawn, marked: marksLinks)
        var frame = rows.frame(shown, of: box.terminal,
                               cursorRow: historyCount + box.terminal.cursorRow - drawn.lowerBound,
                               width: width, height: height, metrics: metrics, theme: theme, part: part,
                               firstRow: drawn.lowerBound, selection: selection, links: links, matches: matches,
                               currentMatch: currentMatch.map { matches[$0] }, showsCursor: showsCursor,
                               focused: focused, at: time, cursorBlinks: cursorBlinks, cursorShape: cursorShape,
                               reducesMotion: reducesMotion)
        drawOverlays(on: &frame, shown, from: drawn.lowerBound,
                     count: min(box.terminal.size.columns, metrics.size(width: width, height: height).columns),
                     height: height, links: links, theme: theme, accent: accent,
                     blockCursor: focused && (box.terminal.modes.cursorShape ?? cursorShape) == .block,
                     reducesMotion: reducesMotion, at: time)
        frame.nextFrame = nextFrame(after: time)
        return frame
    }

    /// Where a view draws its spinner while the client waits, and its ink. The spinner is the cursor while the client
    /// loads, so it covers the cursor's cell while the cursor is visible in the shown rows, otherwise the first cell,
    /// and takes the cursor's color wherever it is, as the cursor does.
    package func spinner(theme: TerminalTheme) -> (cell: Cell, ink: Terminal.RGB) {
        let ink = (box?.terminal.programColors ?? .init()).resolve(.cursor, palette: theme.palette,
                                                                   cursor: theme.cursor)
        let cursor = box?.terminal.modes.cursorVisible == true ? cursor : nil
        return (cursor ?? Cell(row: rowsShown.lowerBound, column: 0), ink)
    }

    /// What each row of `drawn` shows of the links its cells' styles don't name: the URLs found in its text, and the
    /// engaged link's columns. Unless `marked`, its other links show nothing, so it holds only the engaged link's
    /// columns and looks for URLs only while one is engaged.
    private mutating func rowLinks(in drawn: Range<Int>, marked: Bool) -> [RowLinks] {
        var links = Array(repeating: RowLinks(restingMark: marked ? .resting : .none), count: drawn.count)
        let engaged = engagedLink
        guard let box, marked || engaged != nil else { return links }
        // The rows held around the shown ones read on from the same lines, so the shown rows' links keep their numbers.
        let found = drawn == rowsShown ? foundLinks
            : finder.find(in: box.terminal, rows: drawn.clamped(to: 0..<box.terminal.rowCount))
        for link in found {
            for run in link.runs {
                if marked { links[run.row - drawn.lowerBound].found.append(run.columns) }
                if link.number == engaged?.number { links[run.row - drawn.lowerBound].engaged.append(run.columns) }
            }
        }
        guard let engaged else { return links }
        if !LinkFinder.isFound(engaged.number) {
            for run in programLinkRuns(in: drawn) where run.number == engaged.number {
                links[run.row - drawn.lowerBound].engaged.append(run.columns)
            }
        }
        for y in links.indices where !links[y].engaged.isEmpty { links[y].engagedMark = engaged.mark }
        return links
    }

    /// The runs of the program's links in `range`: each stretch of cells whose styles name one link. Only rows whose
    /// styles name one hold a run.
    private func programLinkRuns(in range: Range<Int>) -> [LinkRun] {
        guard let box else { return [] }
        var runs: [LinkRun] = []
        for y in range.clamped(to: 0..<box.terminal.rowCount) {
            let row = box.terminal.row(atAbsoluteIndex: y)
            guard row.styles.contains(where: { $0.link != 0 }) else { continue }
            let end = row.trimmedLength
            var x = 0
            while x < end {
                let link = row.style(of: row.stored(at: x), at: x).link
                var next = x + 1
                while next < end, row.style(of: row.stored(at: next), at: next).link == link { next += 1 }
                if link != 0 { runs.append(LinkRun(number: link, row: y, columns: x..<next)) }
                x = next
            }
        }
        return runs
    }
}
