/// The view onto the terminal's lines: history above the screen, the inset that covers the canvas's
/// bottom, and the position where the grid's top sits. Only a scroll moves the position. When anything
/// else changes, a view at the latest stays there and otherwise your place holds, as
/// docs/design/scrolling.md describes. Every length is in device pixels.
///
/// Cell indexes in this type include retained history. Only the native view deals in viewport coordinates.
package struct Viewport {
    package struct Cell: Comparable {
        package var row: Int
        package var column: Int

        package init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }

        package static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.row, lhs.column) < (rhs.row, rhs.column)
        }
    }

    package private(set) var source: Terminal.Snapshot? {
        didSet { (taken, found) = (nil, nil) }
    }
    /// The height at the canvas's bottom that something covers. The grid is the rows that fit above it.
    package private(set) var inset = 0
    /// Where the grid's top sits, from the content's top.
    package private(set) var position = 0
    /// Where the grid's cells fall on the canvas, from the renderer's font.
    package private(set) var metrics: GridMetrics?
    /// A row's height in pixels, or one before the first layout. Out of line, so its readers share one copy.
    package var rowHeight: Int { @inline(never) get { metrics?.rowHeightPixels ?? 1 } }
    /// The canvas's height, which the grid and its padding fill.
    package private(set) var height = 0
    /// Whether the drawing rests on the rows at rest and the terminal view lifts from them to the position, as on
    /// iPhone. On Mac the drawing starts at the position.
    package let lifts: Bool
    /// The canvas's height when a turn began, which the drawing keeps until the turn ends.
    private var heldHeight: Int?
    /// The rows the drawing adds above and below the held grid while a turn holds it, so the rows the new canvas
    /// shows past the held grid are drawn before the program answers. There are as many above as below, so a host
    /// that centers the drawing on the held grid keeps it in place. They only grow while the hold lasts.
    package private(set) var rowsAround = 0
    package private(set) var isScrolling = false
    /// Whether the scroll in progress goes to the program. A scroll picks when it begins.
    package private(set) var passes = false
    /// Whether the scroll in progress stays within the screen.
    private var staysOnScreen = false
    /// Travel the program hasn't had yet as whole rows.
    private var unpassed = 0
    /// The selected cells, in absolute rows so the selection stays on its text.
    package var selection: Selection?
    /// The link the drawing shows engaged: the one under the pointer while the link modifier is held, the one a press
    /// holds down, or the one a menu holds, which only the menu's close lets go.
    package internal(set) var engagedLink: EngagedLink?
    /// What each row draws, which keeps the rows a renderer already has.
    package var rows = RowBuilder()
    var finder = LinkFinder()
    /// The rows last taken from the content, while the position sits above the screen or a turn holds the drawing.
    var taken: (offset: Int, around: Int, below: Int, rows: Terminal.Snapshot)?
    /// The URLs last found in the shown rows.
    var found: (top: Int, count: Int, links: [LinkFinder.Found])?
    /// What find looks for, as scalars folded unless it matches case. It's empty when find has no query.
    var query: [UInt32] = []
    var matchesCase = false
    /// The query's matches in the content, oldest first, each as the cells ending find selects.
    package internal(set) var matches: [Selection] = []
    /// Where the current match starts. It stays when the text there no longer matches, so find goes on from it.
    var currentMatchStart: Cell?
    /// Whether the program hears input. While it doesn't, the pointer and every scroll are the reader's, and when it
    /// hears again no button is down.
    package var programListens = true {
        didSet { if programListens != oldValue { forgetPointer() } }
    }
    /// The buttons whose press the program got, a bit for each, so it gets their drags and release too, Shift or not.
    var captured: UInt8 = 0
    /// The last report the program got, so a move within the same cell sends nothing.
    var lastReport: Terminal.Input.Pointer?
    /// The left button's press the reader keeps, from press to release.
    var press: Press?
    /// The link a menu holds, and whether the menu lifted its cells.
    var menuLink: (number: UInt32, lifted: Bool)?

    package init(lifts: Bool = false) { self.lifts = lifts }

    package var historyCount: Int { source?.history.count ?? 0 }
    private var screenTop: Int { historyCount * rowHeight }

    /// The position that shows the newest output with its cursor: the screen's top, where the whole screen shows
    /// above the inset. While a resize waits for the program's answer, it's where the new grid will put the
    /// screen's top, so the answer moves nothing. Before the canvas is laid out, the screen fits.
    package var latest: Int {
        guard let source, height > 0 else { return screenTop }
        return screenTop + source.rowsIntoHistory(resizingTo: rows(fitting: height - inset)) * rowHeight
    }

    package var isAtLatest: Bool { abs(position - latest) <= rowHeight / 2 }
    /// Whether the position is at or past the screen's top, or the latest when a taller grid's wait puts it above.
    /// A scroll that begins here goes to the program while the program takes scrolling.
    package var isOnScreen: Bool { position >= min(screenTop, latest) }
    /// Rows of history that fit with the screen in the canvas. The drawing rests on them with the screen.
    private var rowsAtRest: Int {
        guard lifts, let source, height > 0 else { return 0 }
        return max(0, min(source.history.count, rows(fitting: height) - source.size.rows))
    }
    // Out of line, so the scrolls and layouts that read it share one copy.
    private var restTop: Int { @inline(never) get { screenTop - rowsAtRest * rowHeight } }
    /// How far the position sits below the top of the rows at rest. The terminal view rises by it, so a view that
    /// doesn't lift has none.
    package var lift: Int { lifts ? max(0, position - restTop) : 0 }
    /// The first drawn row on the canvas. The lift raises the rows above it past the canvas's top, so nothing reads,
    /// links or touches them.
    package var firstRowOnCanvas: Int { lift / rowHeight }
    /// Rows the drawing shows above the screen, counted from its bottom.
    package var offset: Int { historyCount - min(position, restTop) / rowHeight }
    /// How far into its first row the drawing starts, while the position sits above the rows at rest.
    package var part: Int { position < restTop ? position % rowHeight : 0 }
    /// The first drawn row, in absolute rows.
    package var top: Int { historyCount - offset }
    /// How many rows the drawing takes from its first: each that crosses the canvas less its padding.
    var reach: Int { metrics?.rows(part: part, height: height).upperBound ?? 0 }
    /// Out of line, so its callers share one copy.
    @inline(never)
    private func rows(fitting height: Int) -> Int { metrics?.rows(fitting: height) ?? 1 }

    /// Where a scroll can move the position: the content down to the latest, or while the program takes
    /// scrolling the latest alone, where the whole screen shows.
    package func range(programTakesScrolling: Bool) -> ClosedRange<Int> {
        let latest = latest
        return (programTakesScrolling ? latest : 0)...latest
    }

    // MARK: Changes

    /// Another terminal replaces the content. The canvas, the inset and find's query stay. Row generations count
    /// within one terminal, so the next drawing builds every row and the links are read again.
    package mutating func reset() {
        var next = Viewport(lifts: lifts)
        (next.height, next.metrics, next.inset) = (height, metrics, inset)
        (next.programListens, next.heldHeight, next.rowsAround) = (programListens, heldHeight, rowsAround)
        (next.query, next.matchesCase) = (query, matchesCase)
        (next.rows, next.finder) = (rows, finder)
        next.rows.reset()
        next.finder.reset()
        self = next
    }

    /// The canvas, the text size or the inset changes. They change together, so a turn that brings a new height
    /// and a new inset settles once.
    package mutating func layout(height: Int, metrics: GridMetrics, inset: Int) {
        let inset = max(0, inset)
        guard height != self.height || metrics != self.metrics || inset != self.inset else { return }
        let holds = holdsPlace
        position = position * metrics.rowHeightPixels / rowHeight
        (self.height, self.metrics, self.inset) = (height, metrics, inset)
        settle(holdingPlace: holds)
    }

    /// A turn holds the drawing at the canvas's height while the canvas takes its new size, until the turn ends.
    /// The wait already places the held grid where the new grid will put its rows.
    package mutating func beginHold() {
        guard heldHeight == nil else { return }
        heldHeight = height
    }

    package mutating func endHold() { (heldHeight, rowsAround) = (nil, 0) }

    /// The content changes.
    package mutating func display(_ next: Terminal.Snapshot) {
        // A program that changes how it tracks the pointer hears it afresh.
        if source?.modes.mouseTracking != next.modes.mouseTracking { forgetPointer() }
        // A reset starts both screens over, with new rows and links that can take old links' numbers.
        guard let old = source, old.isAlternate == next.isAlternate, old.resets == next.resets else {
            return switchScreen(to: next)
        }
        let holds = holdsPlace
        let place = lineAtTop
        source = next
        var row = place.row
        if old.size != next.size {
            endPress()
            if holds || selection != nil || currentMatchStart != nil {
                let before = Lines(old), after = Lines(next, numberedLike: before)
                func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: true) }
                row = after.row(of: row, from: before, nearest: true)
                if let range = selection {
                    selection = find(range.anchor).flatMap { a in find(range.head).map { .init(anchor: a, head: $0) } }
                }
                currentMatchStart = currentMatchStart.flatMap(find)
            }
            findMatches()
        } else {
            let discarded = max(0, next.history.evictedRows &- old.history.evictedRows)
            row -= discarded
            if let range = selection, discarded > 0 {
                let shifted = range.shifted(by: -discarded)
                selection = min(shifted.headRow, shifted.anchorRow) >= 0 ? shifted : nil
            }
            if discarded > 0 { shiftPress(by: -discarded) }
            updateMatches(from: old, discarded: discarded)
        }
        restore(place, at: row, holdingPlace: holds, from: old)
    }

    /// Shows `next` through ``display(_:)``, or ``replace(_:keepingPreviousShell:)`` if `replacing`, unless it would
    /// lower the lift, and returns whether it did. A host animating the lift holds content that would lower it until
    /// the animation ends.
    package mutating func showIfLiftHolds(_ next: Terminal.Snapshot, replacing: Bool = false,
                                          keepingPreviousShell: Bool = false) -> Bool {
        var after = self
        if replacing { after.replace(next, keepingPreviousShell: keepingPreviousShell) } else { after.display(next) }
        guard after.lift >= lift else { return false }
        self = after
        return true
    }

    package mutating func replace(_ next: Terminal.Snapshot, keepingPreviousShell: Bool = false) {
        // The next terminal's row generations count on their own, so its rows could match ones built or read here.
        rows.reset()
        finder.reset()
        forgetPointer()
        // It numbers its links afresh too, so a link held or engaged here could name a different one there.
        menuLink = nil
        endPress()
        engagedLink = nil
        if keepingPreviousShell {
            // The previous shell's rows keep their positions in history, including identical prompts.
            display(next)
            if let range = selection, max(range.anchorRow, range.headRow) >= next.history.count {
                selection = nil // The old screen's unused trailing rows were discarded.
            }
            if let start = currentMatchStart, start.row >= next.history.count { currentMatchStart = nil }
            // History can lose those rows without evicting any, so the matches can't follow from what it evicted.
            return findMatches()
        }
        // Serialized replay has its own history indexes. Identify surviving rows by their logical text.
        let holds = holdsPlace
        guard let old = source, old.isAlternate == next.isAlternate,
              holds || selection != nil || currentMatchStart != nil
        else { return switchScreen(to: next) }

        let before = Lines(old), after = Lines(next, numberedLike: before)
        func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: false) }
        let place = lineAtTop
        let previous = selection
        source = next
        selection = nil
        restore(place, at: after.row(of: place.row, from: before, nearest: false), holdingPlace: holds, from: old)
        currentMatchStart = currentMatchStart.flatMap(find)
        findMatches()

        guard let previous, let a = find(previous.anchor), let b = find(previous.head),
              (previous.anchor <= previous.head) == (a <= b) else { return }
        let candidate = Selection(anchor: a, head: b)
        if next.text(in: candidate).utf8.elementsEqual(old.text(in: previous).utf8) { selection = candidate }
    }

    // MARK: Scrolls

    /// Picks scroll or pass for a scroll toward `distance`, or joins the scroll in progress.
    package mutating func beginScroll(toward distance: Int, programTakesScrolling: Bool) {
        guard !isScrolling else { return }
        isScrolling = true
        // A scroll that begins in history stays on the position.
        staysOnScreen = programTakesScrolling && isOnScreen
        let range = range(programTakesScrolling: staysOnScreen)
        let room = distance < 0 ? position - range.lowerBound : distance > 0 ? range.upperBound - position : .max
        // A pixel of room is the rounding of a native offset onto the edge.
        passes = staysOnScreen && room <= 1
    }

    /// Begins a scroll that goes to the program without picking, for the momentum of a gesture that passed.
    package mutating func beginPass() {
        guard !isScrolling else { return }
        (isScrolling, passes, staysOnScreen) = (true, true, true)
    }

    package mutating func scroll(to target: Int) {
        guard isScrolling, !passes else { return }
        position = clamp(target, to: range(programTakesScrolling: staysOnScreen))
        holdRowsAround()
    }

    /// A whole scroll: it begins, moves and ends. Returns the rows it passes to the program.
    @discardableResult
    package mutating func scroll(by distance: Int, programTakesScrolling: Bool = false) -> Int {
        let joins = isScrolling
        beginScroll(toward: distance, programTakesScrolling: programTakesScrolling)
        let rows = passes ? pass(distance) : 0
        scroll(to: position + distance)
        if !joins { endScroll() }
        return rows
    }

    /// Whole rows of travel for the program, toward newer lines when positive. The remainder waits for the
    /// next call. Nothing goes once the program no longer takes scrolling.
    package mutating func pass(_ distance: Int) -> Int {
        guard isScrolling, passes, source?.programTakesScrolling == true else { return 0 }
        if unpassed != 0, (unpassed < 0) != (distance < 0) { unpassed = 0 }
        unpassed += distance
        let rows = unpassed / rowHeight
        unpassed -= rows * rowHeight
        return rows
    }

    /// Where a scroll that stops at `target` settles: within half a row of the latest, there.
    package func resting(at target: Int) -> Int {
        let target = clamp(target, to: range(programTakesScrolling: isScrolling && staysOnScreen))
        return abs(target - latest) <= rowHeight / 2 ? latest : target
    }

    /// Does nothing when no scroll is in progress.
    package mutating func endScroll() {
        guard isScrolling else { return }
        (isScrolling, passes) = (false, false)
        settle(holdingPlace: !isAtLatest)
    }

    /// Typing, the Latest button and a scroll that rests at the latest: ends any scroll, then goes to the latest.
    package mutating func scrollToLatest() {
        (isScrolling, passes) = (false, false)
        settle(holdingPlace: false)
    }

    /// Find's scroll: unless `rows` all show between the canvas's top `barHeight` pixels and the inset, ends any scroll
    /// and puts the first of them in the middle of that band at once, as far as the content goes. The alternate
    /// screen has no history to scroll through.
    mutating func reveal(_ rows: ClosedRange<Int>, barHeight: Int) {
        guard let band = shownBand(barHeight: barHeight), source?.isAlternate == false,
              rows.lowerBound * rowHeight < band.top || (rows.upperBound + 1) * rowHeight > band.bottom
        else { return }
        (isScrolling, passes) = (false, false)
        position = resting(at: position + rows.lowerBound * rowHeight + rowHeight / 2 - (band.top + band.bottom) / 2)
        holdRowsAround()
    }

    /// The last row that shows whole above the inset, where find starts with nothing current.
    var lastShownRow: Int { lineAtTop.row + rows(fitting: height - inset) - 1 }

    /// The content's pixels that show between the canvas's top `barHeight` pixels and the inset, where row `r` takes
    /// those from `r` × ``rowHeight`` up to the next row's, or nil before a layout.
    private func shownBand(barHeight: Int) -> (top: Int, bottom: Int)? {
        guard let clip = metrics?.clip(height: height - inset) else { return nil }
        return (position + max(0, barHeight - clip.lowerBound),
                position + max(clip.upperBound, barHeight) - clip.lowerBound)
    }

    // MARK: Rules

    /// A scroll in progress or a view away from the latest holds its place. Otherwise the view stays at the latest.
    private var holdsPlace: Bool { isScrolling || !isAtLatest }

    /// Your place: the line at the canvas's top, in absolute rows, and how far into it the canvas's top sits.
    private var lineAtTop: (row: Int, part: Int) { (position / rowHeight, position % rowHeight) }

    /// After the content changes, puts `place`, now at absolute `row`, back at the canvas's top.
    private mutating func restore(_ place: (row: Int, part: Int), at row: Int, holdingPlace: Bool, from old: Terminal.Snapshot) {
        // A full-screen page's lines are its rows, so the position holds still as the program scrolls it.
        if holdingPlace, !old.isAlternate {
            // With no history left, a place in history is gone, so the view goes to the latest.
            guard place.row >= old.history.count || historyCount > 0 else { return settle(holdingPlace: false) }
            position = max(0, row * rowHeight + place.part)
        }
        settle(holdingPlace: holdingPlace)
    }

    /// The rule: your place holds within the content, and otherwise the view goes to the latest.
    private mutating func settle(holdingPlace: Bool) {
        position = holdingPlace ? clamp(position, to: range(programTakesScrolling: false)) : latest
        holdRowsAround()
    }

    /// While a turn holds the drawing, the rows the canvas shows below the held grid, raised by the lift, draw around
    /// it.
    private mutating func holdRowsAround() {
        guard let heldHeight else { return }
        let lifted = (lift + rowHeight - 1) / rowHeight
        rowsAround = max(rowsAround, rows(fitting: height) + lifted - rows(fitting: heldHeight))
    }

    /// The other screen, or a reset one, replaces the content and your place with it, so any scroll ends and the view
    /// goes to the latest from its top. The selection, the current match, the press, the engaged link and the link a
    /// menu holds were in the content. A find before the view showed anything starts on the first content.
    private mutating func switchScreen(to next: Terminal.Snapshot) {
        let isFirst = source == nil
        source = next
        selection = nil
        currentMatchStart = nil
        findMatches()
        menuLink = nil
        endPress()
        engagedLink = nil
        unpassed = 0
        position = screenTop
        scrollToLatest()
        if isFirst { showMatch(older: nil) }
    }

    private func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// A snapshot's logical lines, each known by its text and its neighbours' text. Resize and replay
    /// rebuild every row, so both find a line again by its text and as many of its neighbours as agree.
    /// Resize takes the nearest of the best-agreeing lines. Replay takes one only when the most specific
    /// agreement names it alone in both snapshots, since a repeated line can't prove which copy a person
    /// was reading.
    private final class Lines {
        struct Line {
            let rows: ClosedRange<Int>
            let text: Int
        }

        struct Context: Hashable {
            let before: Int?
            let text: Int
            let after: Int?
        }

        let source: Terminal.Snapshot
        private(set) var lines: [Line] = []
        private(set) var lineAtRow: [Int] = []
        /// A number for each distinct text, keyed by its bytes, so lines compare as numbers. Lines matched
        /// against these carry on the same numbering.
        private var numbers: [[UInt8]: Int]
        /// The line each context names, or -1 when it names more than one. Only replay asks.
        private lazy var occurrences: [Context: Int] = {
            var named: [Context: Int] = [:]
            named.reserveCapacity(lines.count * 4)
            for index in lines.indices {
                for context in contexts(at: index) {
                    if named.updateValue(index, forKey: context) != nil { named[context] = -1 }
                }
            }
            return named
        }()

        init(_ source: Terminal.Snapshot, numberedLike other: Lines? = nil) {
            self.source = source
            numbers = other?.numbers ?? [:]
            numbers.reserveCapacity(numbers.count + source.count)
            lineAtRow.reserveCapacity(source.count)
            var start = 0
            while start < source.count {
                let rows = source.logicalRows(containing: start)
                let line = source.text(of: rows)
                let text = numbers[line] ?? numbers.count
                numbers[line] = text
                lineAtRow.append(contentsOf: repeatElement(lines.count, count: rows.count))
                lines.append(Line(rows: rows, text: text))
                start = rows.upperBound + 1
            }
        }

        private func contexts(at index: Int) -> [Context] {
            let text = lines[index].text
            let before = index > 0 ? lines[index - 1].text : nil
            let after = index + 1 < lines.count ? lines[index + 1].text : nil
            var result = [Context(before: nil, text: text, after: nil)]
            if let before { result.append(Context(before: before, text: text, after: nil)) }
            if let after { result.append(Context(before: nil, text: text, after: after)) }
            if let before, let after { result.append(Context(before: before, text: text, after: after)) }
            return result
        }

        /// The line here that is line `index` of `old`.
        func match(_ index: Int, from old: Lines, nearest: Bool) -> Int? {
            guard nearest else {
                var best = -1, matched: Int?
                for context in old.contexts(at: index) where old.occurrences[context] == index {
                    guard let target = occurrences[context], target >= 0 else { continue }
                    let score = (context.before == nil ? 0 : 1) + (context.after == nil ? 0 : 1)
                    if score > best { (best, matched) = (score, target) } else if score == best && matched != target { matched = nil }
                }
                return matched
            }
            func agree(_ line: Int, _ oldLine: Int) -> Int {
                lines.indices.contains(line) && old.lines.indices.contains(oldLine) && lines[line].text == old.lines[oldLine].text ? 1 : 0
            }
            let start = old.lines[index].rows.lowerBound
            var best: (line: Int, score: Int, distance: Int)?
            for (line, candidate) in lines.enumerated() where candidate.text == old.lines[index].text {
                let score = agree(line - 1, index - 1) + agree(line + 1, index + 1)
                let distance = abs(candidate.rows.lowerBound - start)
                if best.map({ (score, -distance) > ($0.score, -$0.distance) }) ?? true { best = (line, score, distance) }
            }
            return best?.line
        }

        /// Where `cell` in `old` is here: as far along its matched line, or at that line's last cell
        /// if the line no longer reaches so far.
        func cell(of cell: Cell, from old: Lines, nearest: Bool) -> Cell? {
            let row = min(max(0, cell.row), old.lineAtRow.count - 1)
            let line = old.lineAtRow[row]
            guard let target = match(line, from: old, nearest: nearest) else { return nil }
            let offset = old.source.cellOffset(of: .init(row: row, column: max(0, cell.column)), in: old.lines[line].rows)
            let rows = lines[target].rows
            return source.cell(at: offset, in: rows) ?? .init(row: rows.upperBound, column: source.size.columns - 1)
        }

        /// Where row `row` of `old` is here: on its matched line, or else at the near edge of the closest line around
        /// it that matched.
        func row(of row: Int, from old: Lines, nearest: Bool) -> Int {
            if let cell = cell(of: .init(row: row, column: 0), from: old, nearest: nearest) { return cell.row }
            let index = old.lineAtRow[min(row, old.lineAtRow.count - 1)]
            for distance in 1..<old.lines.count {
                if index + distance < old.lines.count, let target = match(index + distance, from: old, nearest: nearest) {
                    return lines[target].rows.lowerBound
                }
                if index - distance >= 0, let target = match(index - distance, from: old, nearest: nearest) {
                    return lines[target].rows.upperBound
                }
            }
            return 0
        }
    }
}

private extension Terminal.Snapshot {
    func cellOffset(of cell: Viewport.Cell, in rows: ClosedRange<Int>) -> Int {
        (rows.lowerBound..<cell.row).reduce(cell.column) { $0 + textEnd(in: $1) }
    }

    func cell(at offset: Int, in rows: ClosedRange<Int>) -> Viewport.Cell? {
        var column = offset
        for row in rows {
            if row == rows.upperBound {
                return column < size.columns ? .init(row: row, column: column) : nil
            }
            let length = textEnd(in: row)
            if column < length { return .init(row: row, column: column) }
            column -= length
        }
        return nil
    }
}
