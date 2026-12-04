/// What the viewport hands a renderer and the reading surfaces: the rows it shows, the links in them with their runs on
/// the canvas, and the drawing `RowBuilder` makes of those rows with the selection, the links and the part.
extension Viewport {
    /// A link the reader is about to open: under the pointer with the link modifier held, or pressed.
    package struct EngagedLink: Equatable {
        /// The link's number in the snapshot, which every cell of the link carries in its style.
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

    /// The rows the drawing shows, from ``top``. Rows above the screen push its last rows down, so away from the
    /// screen's top it takes as many more as cross the canvas, down to the screen's last.
    package var shown: Terminal.Snapshot? { mutating get { shown(around: 0) } }

    /// The shown rows with `around` more above and below them, as the drawing takes them while a turn holds it.
    private mutating func shown(around: Int) -> Terminal.Snapshot? {
        guard let source, offset > 0 || around > 0 else { return source }
        let below = self.below + around
        if let taken, taken.offset == offset, taken.around == around, taken.below == below { return taken.rows }
        let rows = source.viewport(rowsFromBottom: offset, above: around, below: below)
        taken = (offset, around, below, rows)
        return rows
    }

    /// The rows past the screen's top rows that the drawing takes, while rows above the screen push them down.
    var below: Int {
        guard let source, offset > 0 else { return 0 }
        return min(offset, max(0, reach - source.size.rows))
    }

    /// The URLs found in the shown rows' plain text, read the first time something asks after the rows change.
    package var foundLinks: [LinkFinder.Found] {
        mutating get {
            guard let source, let count = shown?.rows.count else { return [] }
            if let found, found.top == top, found.count == count { return found.links }
            let links = finder.find(in: source, top: top, count: count)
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
        if number.map(LinkFinder.isFound) != true, let shown {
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
        guard let shown else { return "" }
        var text = ""
        for (index, run) in runs.enumerated() {
            let row = shown.rows[run.row]
            if index > 0 {
                let previous = runs[index - 1]
                let wraps = row.isWrapped && run.row == previous.row + 1 && run.columns.lowerBound == 0
                if !wraps { text.append(" ") }
            }
            var column = run.columns.lowerBound
            while column < run.columns.upperBound {
                let cell = row[column]
                text.append(cell.text(spoken: true))
                column += max(1, cell.width)
            }
        }
        return text
    }

    /// The drawing of the shown rows on a canvas `width` × `height` pixels at the metrics of the last layout, with
    /// the selection, the found and engaged links and the part, as `RowBuilder.draw` describes. While a turn holds
    /// the drawing, ``rowsAround`` more rows draw above and below them. With no content or before a layout there's
    /// no drawing and nothing blinks, so the next terminal starts its blinks over.
    package mutating func draw(width: Int, height: Int, theme: TerminalTheme,
                               showsCursor: Bool = true, focused: Bool = true, at time: Double = 0,
                               blinksCursor: Bool = false, reducesMotion: Bool = false) -> Drawing? {
        guard let drawn = shown(around: rowsAround), let metrics else {
            rows.stopBlinking()
            return nil
        }
        let first = top - rowsAround
        let links = links(in: drawn, from: first)
        return rows.draw(drawn, width: width, height: height, metrics: metrics, theme: theme, part: part,
                         selection: selection?.shifted(by: -first), links: links, showsCursor: showsCursor,
                         focused: focused, at: time, blinksCursor: blinksCursor, reducesMotion: reducesMotion)
    }

    /// Where a view draws its spinner while the session waits, in the shown rows, and the ink that stands out there.
    /// The spinner covers the cursor's cell while the cursor is visible in those rows, otherwise the first cell. Its
    /// ink is the cursor's color, or black or white where that's faint on the cell, as on the selection or on a
    /// background the program painted close to the cursor's color.
    package mutating func spinner(theme: TerminalTheme) -> (row: Int, column: Int, ink: Terminal.RGB) {
        let shown = self.shown
        func color(_ slot: Terminal.ColorSlot) -> Terminal.RGB {
            (shown?.programColors ?? .init()).resolve(slot, palette: theme.palette, cursor: theme.cursor)
        }
        var (y, x, ink, paper) = (0, 0, color(.cursor), color(.background))
        if let shown {
            if shown.cursorVisible, shown.rows.indices.contains(shown.cursorRow) {
                (y, x) = (shown.cursorRow, min(shown.cursorColumn, shown.size.columns - 1))
            }
            let row = shown.rows[y]
            let start = x > 0 && row[x].width == 0 && row[x - 1].width == 2 ? x - 1 : x
            let cell = row[start]
            if selection?.shifted(by: -top).columns(in: y, width: shown.size.columns)?
                .overlaps(start..<(start + max(1, cell.width))) == true {
                (ink, paper) = (theme.selectionForeground, theme.selection)
            } else {
                let style = cell.style
                paper = switch style.inverse ? style.foreground : style.background {
                case .default: style.inverse ? color(.foreground) : paper
                case .indexed(let index): color(.indexed(index))
                case let .rgb(r, g, b): .init(red: r, green: g, blue: b)
                }
            }
        }
        guard ink.contrast(with: paper) < 4.5 else { return (y, x, ink) }
        return (y, x, paper.isDark ? .white : .init(red: 0, green: 0, blue: 0))
    }

    /// What each row of `drawn`, which starts at row `first` of the content, shows of the links its cells' styles
    /// don't name: the URLs found in its text, and the engaged link's columns.
    private mutating func links(in drawn: Terminal.Snapshot, from first: Int) -> [RowLinks] {
        var links = Array(repeating: RowLinks(), count: drawn.rows.count)
        let found: [LinkFinder.Found]
        // The rows held around the shown ones read on from the same lines, so the shown rows' links keep
        // their numbers.
        let start = max(0, first)
        if first != top, let source {
            found = finder.find(in: source, top: start, count: drawn.rows.count - (start - first))
        } else {
            found = foundLinks
        }
        for link in found {
            for run in link.runs {
                let row = run.row + start - first
                guard links.indices.contains(row) else { continue }
                links[row].found.append(run.columns)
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
    /// one link the snapshot holds.
    private func programLinkRuns(in rows: Terminal.Snapshot, of number: UInt32?) -> [LinkRun] {
        var runs: [LinkRun] = []
        for (y, row) in rows.rows.enumerated() {
            let end = row.trimmedLength
            var x = 0
            while x < end {
                let style = row[x].style
                var next = x + 1
                while next < end, row[next].style.link == style.link { next += 1 }
                if style.link != 0, number == nil || number == style.link, rows.link(for: style) != nil {
                    runs.append(LinkRun(number: style.link, row: y, columns: x..<next))
                }
                x = next
            }
        }
        return runs
    }
}
