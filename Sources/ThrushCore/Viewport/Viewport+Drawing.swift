/// What the viewport hands a renderer: the rows it shows, the URLs found in them, and the drawing `RowBuilder`
/// makes of those rows with the selection, the links and the part.
extension Viewport {
    /// A link the reader is about to open: under the pointer with the link modifier held, or pressed.
    package struct EngagedLink: Equatable {
        /// The link's number in the snapshot, which every cell of the link carries in its style.
        package let number: UInt32
        /// Whether a finger or a click holds the link down.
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
    package var shown: Terminal.Snapshot? {
        mutating get {
            guard let source, offset > 0 else { return source }
            let below = self.below
            if let taken, taken.offset == offset, taken.below == below { return taken.rows }
            let rows = source.viewport(rowsFromBottom: offset, below: below)
            taken = (offset, below, rows)
            return rows
        }
    }

    /// The rows past the screen's top rows that the drawing takes, while rows above the screen push them down.
    var below: Int {
        guard let source, offset > 0 else { return 0 }
        return min(offset, max(0, reach - source.size.rows))
    }

    /// The URLs found in the shown rows' plain text that the platform opens, read the first time something asks
    /// after the rows change.
    package var foundLinks: [LinkFinder.Found] {
        mutating get {
            guard let source, let count = shown?.rows.count else { return [] }
            if let found, found.top == top, found.count == count { return found.links }
            let links = finder.find(in: source, top: top, count: count).filter { opens($0.link) }
            found = (top, count, links)
            return links
        }
    }

    /// The drawing of the shown rows on a canvas `width` × `height` pixels at the metrics of the last layout, with
    /// the selection, the found and engaged links and the part, as `RowBuilder.draw` describes. On iPhone, `around`
    /// more rows draw above and below them while a turn's taller canvas brings those rows into view. With no content
    /// or before a layout there's no drawing and nothing blinks, so the next terminal starts its blinks over.
    package mutating func draw(width: Int, height: Int, theme: TerminalTheme, around: Int = 0,
                               showsCursor: Bool = true, focused: Bool = true, at time: Double = 0,
                               blinksCursor: Bool = false, reducesMotion: Bool = false) -> Drawing? {
        guard let source, let shown, let metrics else {
            rows.stopBlinking()
            return nil
        }
        let drawn = around > 0
            ? source.viewport(rowsFromBottom: offset, above: around, below: around + shown.rows.count - shown.size.rows)
            : shown
        let first = top - around
        let links = links(in: drawn, from: first)
        return rows.draw(drawn, width: width, height: height, metrics: metrics, theme: theme, part: part,
                         selection: selection?.shifted(by: -first), links: links, showsCursor: showsCursor,
                         focused: focused, at: time, blinksCursor: blinksCursor, reducesMotion: reducesMotion)
    }

    /// What each row of `drawn`, which starts at row `first` of the content, shows of the links its cells' styles
    /// don't name: the URLs found in its text, and the engaged link's columns.
    private mutating func links(in drawn: Terminal.Snapshot, from first: Int) -> [RowLinks] {
        var links = Array(repeating: RowLinks(), count: drawn.rows.count)
        let found: [LinkFinder.Found]
        if first != top, let source {
            // The rows held around the shown ones read on from the same lines, so the shown rows' links keep
            // their numbers.
            let start = max(0, first)
            found = finder.find(in: source, top: start, count: drawn.rows.count - (start - first))
                .filter { opens($0.link) }
                .map { link in
                    LinkFinder.Found(number: link.number, link: link.link, runs: link.runs.map {
                        LinkRun(number: $0.number, row: $0.row + start - first, columns: $0.columns)
                    })
                }
        } else {
            found = foundLinks
        }
        for link in found {
            for run in link.runs where links.indices.contains(run.row) {
                links[run.row].found.append(run.columns)
                if link.number == engagedLink?.number { links[run.row].engaged.append(run.columns) }
            }
        }
        guard let engaged = engagedLink else { return links }
        if !LinkFinder.isFound(engaged.number) {
            for (y, row) in drawn.rows.enumerated() {
                let end = row.trimmedLength
                var x = 0
                while x < end {
                    var next = x + 1
                    while next < end, row[next].style.link == row[x].style.link { next += 1 }
                    if row[x].style.link == engaged.number { links[y].engaged.append(x..<next) }
                    x = next
                }
            }
        }
        for y in links.indices where !links[y].engaged.isEmpty { links[y].engagedMark = engaged.mark }
        return links
    }
}
