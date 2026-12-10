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

    /// The rows the frame shows, from ``top``. Rows above the screen push its last rows down, so away from the
    /// screen's top it takes as many more as cross the canvas, down to the screen's last.
    package var shown: [Terminal.Row] { mutating get { shown(around: 0) } }
    /// How many rows ``shown`` holds, without taking them.
    package var shownCount: Int { (box?.terminal.size.rows ?? 0) + below }

    /// The shown rows with `around` more above and below them, as the frame takes them while a turn holds it,
    /// so a scroll, a taller canvas or a resize's wait draws what it brings into view before the program answers.
    /// Blank rows stand in for rows above history and below the screen.
    private mutating func shown(around: Int) -> [Terminal.Row] {
        guard let box else { return [] }
        let below = self.below + around
        if let taken, taken.offset == offset, taken.around == around, taken.below == below { return taken.rows }
        let rows: [Terminal.Row]
        if offset == 0 && around == 0 {
            rows = box.terminal.rows
        } else {
            let first = top - around, blank = Terminal.Row(columns: box.terminal.size.columns, generation: 0)
            rows = (first..<(first + box.terminal.size.rows + around + below)).map {
                (0..<box.terminal.rowCount).contains($0) ? box.terminal.row(atAbsoluteIndex: $0) : blank
            }
        }
        taken = (offset, around, below, rows)
        return rows
    }

    /// Where the cursor sits in the shown rows, whether or not it shows, with a pending wrap in the last column.
    /// It's nil while the cursor's row isn't one of them.
    package var cursor: (row: Int, column: Int)? {
        guard let box, offset + box.terminal.cursorRow < shownCount else { return nil }
        return (offset + box.terminal.cursorRow, min(box.terminal.cursorColumn, box.terminal.size.columns - 1))
    }

    /// The rows past the screen's top rows that the frame takes, while rows above the screen push them down.
    var below: Int {
        guard let box, offset > 0 else { return 0 }
        return min(offset, max(0, reach - box.terminal.size.rows))
    }

    /// The URLs found in the shown rows' plain text, read the first time something asks after the rows change.
    package var foundLinks: [LinkFinder.Found] {
        mutating get {
            guard let box else { return [] }
            let count = shownCount
            if let found, found.top == top, found.count == count { return found.links }
            let links = finder.find(in: box.terminal, top: top, count: count)
            found = (top, count, links)
            return links
        }
    }

    /// The runs of linked text on the canvas, top to bottom and left to right, or only the runs of `number`, in rows
    /// from ``top``. A link a program wraps or redraws across rows with one id has one number, so it has a run on each
    /// row, and so does a URL found across soft-wrapped rows.
    package mutating func linkRuns(of number: UInt32? = nil) -> [LinkRun] {
        let first = firstRowOnCanvas
        var runs: [LinkRun] = []
        if number.map(LinkFinder.isFound) != true {
            runs = programLinkRuns(in: shown, of: number).filter { $0.row >= first }
        }
        if number.map(LinkFinder.isFound) != false {
            let found = foundLinks.filter { number == nil || $0.number == number }.flatMap { $0.runs }
                .filter { $0.row >= first }
            guard !runs.isEmpty else { return found }
            runs = (runs + found).sorted { ($0.row, $0.columns.lowerBound) < ($1.row, $1.columns.lowerBound) }
        }
        return runs
    }

    /// Each link on the canvas once, in reading order of its first run, with all of its runs.
    package mutating func visibleLinks() -> [(number: UInt32, link: Terminal.Link, runs: [LinkRun])] {
        var links: [(number: UInt32, link: Terminal.Link, runs: [LinkRun])] = []
        var index: [UInt32: Int] = [:]
        for run in linkRuns() {
            if let at = index[run.number] {
                links[at].runs.append(run)
            } else if let link = link(in: Cell(row: top + run.row, column: run.columns.lowerBound))?.link {
                index[run.number] = links.count
                links.append((run.number, link, [run]))
            }
        }
        return links
    }

    /// The text a link shows across `runs`, as VoiceOver speaks it, with a space where it goes on in another row
    /// rather than wrapping onto it.
    package mutating func linkText(_ runs: [LinkRun]) -> String {
        let shown = self.shown
        var text = ""
        for (index, run) in runs.enumerated() {
            let row = shown[run.row]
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
    /// the selection, find's matches, the found and engaged links, the part and the hovered and landed commands' bars,
    /// the landed one in `accent`, as `RowBuilder.frame` describes. Unless `marksLinks`, as where a pointer finds them,
    /// a link shows nothing until it's engaged. While a turn holds the frame, ``rowsAround`` more rows draw above and
    /// below them. With no content or before a layout there's no frame and nothing blinks, so the next terminal starts
    /// its blinks over.
    package mutating func frame(width: Int, height: Int, theme: TerminalTheme, accent: Terminal.RGB? = nil,
                                marksLinks: Bool = true, showsCursor: Bool = true, focused: Bool = true, at time: Double = 0,
                                cursorBlinks: Bool = false, cursorShape: Terminal.CursorShape = .block,
                                reducesMotion: Bool = false) -> Frame? {
        guard let box, let metrics else {
            rows.stopBlinking()
            return nil
        }
        let drawn = shown(around: rowsAround), first = top - rowsAround
        let frame = rows.frame(drawn, of: box.terminal, cursorRow: historyCount + box.terminal.cursorRow - first,
                               width: width, height: height, metrics: metrics, theme: theme, part: part,
                               firstRow: first, selection: selection,
                               links: links(in: drawn, from: first, marked: marksLinks), matches: matches,
                               currentMatch: currentMatch.map { matches[$0] }, hovered: hoveredCommand,
                               landed: landedCommand, accent: accent,
                               showsCursor: showsCursor, focused: focused, at: time, cursorBlinks: cursorBlinks,
                               cursorShape: cursorShape, reducesMotion: reducesMotion)
        // A bar that has faded out is gone.
        if !rows.isLanding { landedCommand = nil }
        if !rows.isHovering { hoveredCommand = nil }
        return frame
    }

    /// Where a view draws its spinner while the client waits, in the shown rows, and its ink. The spinner is the
    /// cursor while the client loads, so it covers the cursor's cell while the cursor is visible in those rows,
    /// otherwise the first cell, and takes the cursor's color wherever it is, as the cursor does.
    package func spinner(theme: TerminalTheme) -> (row: Int, column: Int, ink: Terminal.RGB) {
        let ink = (box?.terminal.programColors ?? .init()).resolve(.cursor, palette: theme.palette,
                                                                   cursor: theme.cursor)
        guard box?.terminal.modes.cursorVisible == true, let cursor else { return (0, 0, ink) }
        return (cursor.row, cursor.column, ink)
    }

    /// What each row of `drawn`, which starts at row `first` of the content, shows of the links its cells' styles
    /// don't name: the URLs found in its text, and the engaged link's columns. Unless `marked`, its other links
    /// show nothing, so it holds only the engaged link's columns and looks for URLs only while one is engaged.
    private mutating func links(in drawn: [Terminal.Row], from first: Int, marked: Bool) -> [RowLinks] {
        var links = Array(repeating: RowLinks(restingMark: marked ? .resting : .none), count: drawn.count)
        guard marked || engagedLink != nil else { return links }
        let found: [LinkFinder.Found]
        // The rows held around the shown ones read on from the same lines, so the shown rows' links keep
        // their numbers.
        let start = max(0, first)
        if first != top, let box {
            found = finder.find(in: box.terminal, top: start, count: drawn.count - (start - first))
        } else {
            found = foundLinks
        }
        for link in found {
            for run in link.runs {
                let row = run.row + start - first
                guard links.indices.contains(row) else { continue }
                if marked { links[row].found.append(run.columns) }
                if link.number == engagedLink?.number { links[row].engaged.append(run.columns) }
            }
        }
        guard let engaged = engagedLink else { return links }
        if !LinkFinder.isFound(engaged.number) {
            for run in programLinkRuns(in: drawn, of: engaged.number) { links[run.row].engaged.append(run.columns) }
        }
        for y in links.indices where !links[y].engaged.isEmpty { links[y].engagedMark = engaged.mark }
        return links
    }

    /// The runs of the program's links in `rows`, or only those of `number`: each stretch of cells whose styles name
    /// one link. The terminal holds every link a row's styles name, so only rows whose styles name one hold a run.
    private func programLinkRuns(in rows: [Terminal.Row], of number: UInt32?) -> [LinkRun] {
        var runs: [LinkRun] = []
        for (y, row) in rows.enumerated()
        where row.styles.contains(where: { $0.link != 0 && (number == nil || $0.link == number) }) {
            let end = row.trimmedLength
            var x = 0
            while x < end {
                let link = row.style(of: row.stored(at: x), at: x).link
                var next = x + 1
                while next < end, row.style(of: row.stored(at: next), at: next).link == link { next += 1 }
                if link != 0, number == nil || number == link {
                    runs.append(LinkRun(number: link, row: y, columns: x..<next))
                }
                x = next
            }
        }
        return runs
    }
}
