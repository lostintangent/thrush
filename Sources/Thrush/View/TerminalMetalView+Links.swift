import Foundation
import ThrushCore

extension Terminal.Link {
    /// The URL that Open Link opens, or `nil` when Thrush won't open the link. ThrushCore decides where a
    /// link goes, and Foundation has the last word: a link it can't make a URL of, or whose scheme or host it
    /// reads differently, only copies.
    var openableURL: URL? {
        switch destination {
        case .web, .app:
            guard let url = URL(string: uri), agrees(scheme: url.scheme, host: url.host(percentEncoded: false)) else {
                return nil
            }
            return url
        case .file, .inert:
            return nil
        }
    }

    /// The destination as menus, tooltips and VoiceOver show it, naming the host Foundation would open.
    var displayedDestination: String { displayedDestination(host: openableURL?.host(percentEncoded: false)) }

    var copyTitle: String {
        if case .file = destination { return "Copy Path" }
        return "Copy Link"
    }
}

extension TerminalMetalView {
    /// A link the reader is about to open: under the pointer with ⌘ held, or pressed.
    struct EngagedLink: Equatable {
        /// The link's number in the snapshot, which every cell of the link carries in its style.
        let number: UInt32
        /// Whether a finger or a ⌘-click holds the link down.
        let pressed: Bool
        /// Whether a copy of the link is lifted into its menu, which leaves the link's cells empty.
        var lifted = false

        var mark: LinkMark { lifted ? .lifted : pressed ? .pressed : .engaged }
    }

    /// The link whose text is under `point`. Unlike ``cell(at:)``, the point must be inside a cell of
    /// the link, so the space beside a link and the margins around the grid aren't part of it.
    func link(at point: CGPoint) -> (number: UInt32, link: Terminal.Link)? {
        guard let (row, column) = cell(at: point), cellRect(row: row, column: column).contains(point) else { return nil }
        return link(row: row, column: column)
    }

    func link(row: Int, column: Int) -> (number: UInt32, link: Terminal.Link)? {
        guard let snapshot, snapshot.rows.indices.contains(row), (0..<snapshot.size.columns).contains(column) else {
            return nil
        }
        let style = snapshot.rows[row][column].style
        if let link = snapshot.link(for: style) { return (style.link, link) }
        return foundLinks.first { $0.runs.contains { $0.row == row && $0.columns.contains(column) } }
            .map { ($0.number, $0.link) }
    }

    /// The URLs found in the viewport's plain text, read the first time something asks after it changes.
    var foundLinks: [LinkFinder.Found] {
        if let found { return found }
        guard let source = viewport.source, let snapshot else { return [] }
        let links = openableLinks(in: source, top: viewport.top, count: snapshot.rows.count)
        found = links
        return links
    }

    /// The URLs found in `count` rows of plain text from `top` that Foundation would open. A found URL has no
    /// program's link to copy, so one Foundation rejects isn't a link at all.
    private func openableLinks(in source: Terminal.Snapshot, top: Int, count: Int) -> [LinkFinder.Found] {
        finder.find(in: source, top: top, count: count).filter { $0.link.openableURL != nil }
    }

    /// What each row of `drawn` shows of the links its cells' styles don't name: the addresses found in
    /// its text, and the engaged link's columns. `drawn` holds the viewport and any rows held around it.
    func drawnLinks(in drawn: Terminal.Snapshot) -> [RowLinks] {
        var links = Array(repeating: RowLinks(), count: drawn.rows.count)
        var found = foundLinks
        #if os(iOS)
        if heldRowsAround > 0, let source = viewport.source {
            // The held rows read on from the same lines, so the viewport's links keep their numbers.
            let top = viewport.top - heldRowsAround
            let first = max(0, top)
            found = openableLinks(in: source, top: first, count: drawn.rows.count - (first - top)).map { link in
                LinkFinder.Found(number: link.number, link: link.link, runs: link.runs.map {
                    LinkRun(number: $0.number, row: $0.row + first - top, columns: $0.columns)
                })
            }
        }
        #endif
        let engaged = engagedLink
        for link in found {
            for run in link.runs where links.indices.contains(run.row) {
                links[run.row].found.append(run.columns)
                if link.number == engaged?.number { links[run.row].engaged.append(run.columns) }
            }
        }
        guard let engaged else { return links }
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

    /// The runs of linked text on the canvas, top to bottom and left to right, or only the runs of `number`.
    /// A link a program wraps or redraws across rows with one id has one number, so it has a run on each row,
    /// and so does a URL found across soft-wrapped rows.
    func linkRuns(of number: UInt32? = nil) -> [LinkRun] {
        let first = viewport.firstRowOnCanvas
        if let number, LinkFinder.isFound(number) {
            return foundLinks.first { $0.number == number }?.runs.filter { $0.row >= first } ?? []
        }
        guard let snapshot else { return [] }
        var runs: [LinkRun] = []
        for (y, row) in snapshot.rows.enumerated() where y >= first {
            let end = row.trimmedLength
            var x = 0
            while x < end {
                let style = row[x].style
                var next = x + 1
                while next < end, row[next].style.link == style.link { next += 1 }
                if style.link != 0, number == nil || number == style.link, snapshot.link(for: style) != nil {
                    runs.append(LinkRun(number: style.link, row: y, columns: x..<next))
                }
                x = next
            }
        }
        guard number == nil, !foundLinks.isEmpty else { return runs }
        return (runs + foundLinks.flatMap(\.runs).filter { $0.row >= first })
            .sorted { ($0.row, $0.columns.lowerBound) < ($1.row, $1.columns.lowerBound) }
    }

    /// Each visible link once, in reading order of its first run, with all of its runs.
    func visibleLinks() -> [(number: UInt32, link: Terminal.Link, runs: [LinkRun])] {
        var links: [(number: UInt32, link: Terminal.Link, runs: [LinkRun])] = []
        var index: [UInt32: Int] = [:]
        for run in linkRuns() {
            if let at = index[run.number] {
                links[at].runs.append(run)
            } else if let link = link(row: run.row, column: run.columns.lowerBound)?.link {
                index[run.number] = links.count
                links.append((run.number, link, [run]))
            }
        }
        return links
    }

    /// The text a link shows across its visible runs, with a space where it continues on another row.
    func linkText(_ runs: [LinkRun]) -> String {
        guard let snapshot else { return "" }
        var text = ""
        for (index, run) in runs.enumerated() {
            let row = snapshot.rows[run.row]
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

    /// The rect a run's cells cover, in the view's top-left-origin points.
    func rect(of run: LinkRun) -> CGRect {
        cellRect(row: run.row, column: run.columns.lowerBound)
            .union(cellRect(row: run.row, column: run.columns.upperBound - 1))
    }

    /// Where the link at a point sits: its run there and its runs on adjoining rows. A menu shown beside
    /// this rect clears every row of a link the program wrapped, without reaching a repeat of it further down.
    func linkRect(at point: CGPoint) -> CGRect? {
        guard let number = link(at: point)?.number else { return nil }
        let runs = linkRuns(of: number)
        guard let hit = runs.firstIndex(where: { rect(of: $0).contains(point) }) else { return nil }
        var (first, last) = (hit, hit)
        while first > 0, runs[first].row - runs[first - 1].row <= 1 { first -= 1 }
        while last < runs.count - 1, runs[last + 1].row - runs[last].row <= 1 { last += 1 }
        return runs[first...last].reduce(rect(of: runs[hit])) { $0.union(rect(of: $1)) }
    }

    /// Opens a web link through ``openURL`` and returns true. Other destinations return false, so the
    /// caller shows the link's menu first.
    func openWebLink(_ link: Terminal.Link) -> Bool {
        guard case .web = link.destination, let url = link.openableURL else { return false }
        openURL(url)
        return true
    }
}
