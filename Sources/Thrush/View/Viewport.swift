import ThrushCore

/// The view onto the terminal's lines: history above the screen, the inset that covers the canvas's
/// bottom, and the position where the grid's top sits. Only a scroll moves the position. When anything
/// else changes, a view at the latest stays there and otherwise your place holds, as
/// docs/design/scrolling.md describes. Every length is in device pixels.
///
/// Cell indexes in this type include retained history. Only the native view deals in viewport coordinates.
struct Viewport {
    typealias Selection = TerminalMetalView.Selection

    struct Cell: Comparable {
        var row: Int
        var column: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.row, lhs.column) < (rhs.row, rhs.column)
        }
    }

    private(set) var source: Terminal.Snapshot?
    private(set) var inset = 0
    /// How far below the canvas's top a turn holds the old grid, so the history the new grid pulls back shows
    /// above it.
    private(set) var lowered = 0
    /// Where the grid's top sits, from the content's top.
    private(set) var position = 0
    private(set) var rowHeight = 1
    /// The canvas's height, which the grid and its padding fill.
    private(set) var height = 0
    private var padding = 0
    private(set) var isScrolling = false
    /// Whether the scroll in progress goes to the program. A scroll picks when it begins.
    private(set) var passes = false
    /// Whether the scroll in progress stays within the screen.
    private var staysOnScreen = false
    /// Travel the program hasn't had yet as whole rows.
    private var unpassed = 0
    /// The screen's rows down to the last that isn't blank, or the cursor's if that's lower.
    private var outputRows = 0
    private var absoluteSelection: Selection?

    var historyCount: Int { source.map { $0.isAlternate ? 0 : $0.history.count } ?? 0 }
    private var screenTop: Int { historyCount * rowHeight }
    /// The canvas's height above the inset, less its padding and a held grid's lowering, and never less than a
    /// row. Before the canvas is laid out, the screen fits.
    private var uncovered: Int { height > 0 ? max(rowHeight, height - inset - 2 * padding - lowered) : .max }
    /// How far the screen rises to show the content's last row above the inset.
    private var rise: Int { max(0, outputRows * rowHeight - uncovered) }
    private var contentEnd: Int { screenTop + rise }

    /// The positions that show the newest output with its cursor.
    var latest: ClosedRange<Int> {
        let cursorTop = (source?.cursorRow ?? 0) * rowHeight
        guard rise > cursorTop else { return screenTop + rise...screenTop + rise }
        // The cursor wins, anywhere from the screen's top down that keeps it in view.
        let lowest = min(cursorTop, max(0, cursorTop + rowHeight - uncovered))
        return screenTop + lowest...screenTop + cursorTop
    }

    var isAtLatest: Bool { distance(from: position, to: latest) <= rowHeight / 2 }
    /// Whether the position is at or past the screen's top. A scroll that begins here stays within the screen
    /// while the program takes scrolling.
    var isOnScreen: Bool { position >= screenTop }
    /// How far the position sits below the screen's top.
    var lift: Int { max(0, position - screenTop) }
    /// Rows the drawing shows above the screen, counted from its bottom.
    var offset: Int { historyCount - min(position, screenTop) / rowHeight }
    /// How far into its first row the drawing starts, while the position sits above the screen's top.
    var part: Int { position < screenTop ? position % rowHeight : 0 }
    /// The first drawn row, in absolute rows.
    private var top: Int { (source?.history.count ?? 0) - offset }
    var selection: Selection? {
        get { absoluteSelection?.shifted(by: -top) }
        set { absoluteSelection = newValue?.shifted(by: top) }
    }

    /// Where a scroll can move the position: the content, or the screen while the program takes scrolling.
    func range(programTakesScrolling: Bool) -> ClosedRange<Int> {
        (programTakesScrolling ? min(screenTop, contentEnd) : 0)...contentEnd
    }

    // MARK: Changes

    /// Another terminal replaces the content. The canvas and the inset stay.
    mutating func reset() {
        var next = Viewport()
        (next.height, next.rowHeight, next.padding, next.inset, next.lowered) = (height, rowHeight, padding, inset, lowered)
        self = next
    }

    /// The canvas, the text size, the inset or a held grid's lowering changes. They change together, so a turn
    /// that brings a new height and a new inset settles once.
    mutating func layout(height: Int, rowHeight: Int, padding: Int, inset: Int, lowered: Int = 0) {
        let (rowHeight, inset, lowered) = (max(1, rowHeight), max(0, inset), max(0, lowered))
        guard (height, rowHeight, padding, inset, lowered)
                != (self.height, self.rowHeight, self.padding, self.inset, self.lowered) else { return }
        let holds = holdsPlace
        position = position * rowHeight / self.rowHeight
        (self.height, self.rowHeight, self.padding, self.inset, self.lowered) = (height, rowHeight, padding, inset, lowered)
        settle(holdingPlace: holds)
    }

    /// The content changes.
    mutating func display(_ next: Terminal.Snapshot) {
        guard let old = source, old.isAlternate == next.isAlternate else { return switchScreen(to: next) }
        let holds = holdsPlace
        let place = lineAtTop
        source = next
        measure()
        var row = place.row
        if old.size != next.size {
            if holds || absoluteSelection != nil {
                let before = Lines(old), after = Lines(next, numberedLike: before)
                func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: true) }
                row = find(.init(row: row, column: 0))?.row
                    ?? after.nearestSurvivingRow(to: before.lineAtRow[min(row, before.lineAtRow.count - 1)], from: before, nearest: true) ?? 0
                if let range = absoluteSelection {
                    absoluteSelection = find(range.anchor).flatMap { a in find(range.head).map { .init(anchor: a, head: $0) } }
                }
            }
        } else {
            let discarded = max(0, next.history.evictedRows - old.history.evictedRows)
            row -= discarded
            if let range = absoluteSelection, discarded > 0 {
                let shifted = range.shifted(by: -discarded)
                absoluteSelection = min(shifted.headRow, shifted.anchorRow) >= 0 ? shifted : nil
            }
        }
        restore(place, at: row, holdingPlace: holds, from: old)
    }

    mutating func replace(_ next: Terminal.Snapshot, archivingMainScreen: Bool = false) {
        if archivingMainScreen {
            // Main-screen rows keep their positions in scrollback, including identical prompts.
            display(next)
            if let range = absoluteSelection, max(range.anchorRow, range.headRow) >= next.history.count {
                absoluteSelection = nil // The old screen's unused trailing rows were discarded.
            }
            return
        }
        // Serialized replay has its own history indexes. Identify surviving rows by their logical text.
        let holds = holdsPlace
        guard let old = source, old.isAlternate == next.isAlternate, holds || absoluteSelection != nil else {
            return switchScreen(to: next)
        }

        let before = Lines(old), after = Lines(next, numberedLike: before)
        func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: false) }
        let place = lineAtTop
        let previousRange = absoluteSelection
        let previousText = selection.map { text(in: $0) }
        source = next
        measure()
        absoluteSelection = nil
        let row = find(.init(row: place.row, column: 0))?.row
            ?? after.nearestSurvivingRow(to: before.lineAtRow[min(place.row, before.lineAtRow.count - 1)], from: before, nearest: false) ?? 0
        restore(place, at: row, holdingPlace: holds, from: old)

        guard let previousRange, let previousText, let a = find(previousRange.anchor), let b = find(previousRange.head),
              (previousRange.anchor <= previousRange.head) == (a <= b) else { return }
        let candidate = Selection(anchor: a, head: b)
        if text(in: candidate.shifted(by: -top)).utf8.elementsEqual(previousText.utf8) {
            absoluteSelection = candidate
        }
    }

    // MARK: Scrolls

    /// Picks scroll or pass for a scroll toward `distance`, or joins the scroll in progress.
    mutating func beginScroll(toward distance: Int, programTakesScrolling: Bool) {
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
    mutating func beginPass() {
        guard !isScrolling else { return }
        (isScrolling, passes, staysOnScreen) = (true, true, true)
    }

    mutating func scroll(to target: Int) {
        guard isScrolling, !passes else { return }
        position = clamp(target, to: range(programTakesScrolling: staysOnScreen))
    }

    /// A whole scroll: it begins, moves and ends. Returns the rows it passes to the program.
    @discardableResult
    mutating func scroll(by distance: Int, programTakesScrolling: Bool = false) -> Int {
        let joins = isScrolling
        beginScroll(toward: distance, programTakesScrolling: programTakesScrolling)
        let rows = passes ? pass(distance) : 0
        scroll(to: position + distance)
        if !joins { endScroll() }
        return rows
    }

    /// A whole scroll to `rowsFromBottom` rows above the screen's top, for VoiceOver and tests that count rows.
    mutating func scroll(_ rowsFromBottom: Int) {
        scroll(by: screenTop - rowsFromBottom * rowHeight - position)
    }

    /// Whole rows of travel for the program, toward newer lines when positive. The remainder waits for the
    /// next call. Nothing goes once the program no longer takes scrolling.
    mutating func pass(_ distance: Int) -> Int {
        guard isScrolling, passes, source?.programTakesScrolling == true else { return 0 }
        if unpassed != 0, (unpassed < 0) != (distance < 0) { unpassed = 0 }
        unpassed += distance
        let rows = unpassed / rowHeight
        unpassed -= rows * rowHeight
        return rows
    }

    /// Where a scroll that stops at `target` settles: within half a row of the latest, there. A scroll over the
    /// screen settles on its edge within half a row of it, so the next scroll passes from there.
    func resting(at target: Int) -> Int {
        let range = range(programTakesScrolling: isScrolling && staysOnScreen)
        let target = clamp(target, to: range)
        if distance(from: target, to: latest) <= rowHeight / 2 { return clamp(target, to: latest) }
        guard isScrolling, staysOnScreen else { return target }
        return target - range.lowerBound <= rowHeight / 2 ? range.lowerBound
            : range.upperBound - target <= rowHeight / 2 ? range.upperBound : target
    }

    /// Does nothing when no scroll is in progress.
    mutating func endScroll() {
        guard isScrolling else { return }
        (isScrolling, passes) = (false, false)
        settle(holdingPlace: !isAtLatest)
    }

    /// Typing and the Latest button: ends any scroll, then moves the least distance into the latest.
    mutating func scrollToLatest() {
        (isScrolling, passes) = (false, false)
        settle(holdingPlace: false)
    }

    // MARK: Rules

    /// A scroll in progress or a view away from the latest holds its place. Otherwise the view stays at the latest.
    private var holdsPlace: Bool { isScrolling || !isAtLatest }

    /// The content's top in absolute rows: history's oldest row, or a full-screen page's first.
    private var firstRow: Int { (source?.history.count ?? 0) - historyCount }

    /// Your place: the line at the canvas's top, in absolute rows, and how far into it the canvas's top sits.
    private var lineAtTop: (row: Int, part: Int) { (firstRow + position / rowHeight, position % rowHeight) }

    /// After the content changes, puts `place`, now at absolute `row`, back at the canvas's top.
    private mutating func restore(_ place: (row: Int, part: Int), at row: Int, holdingPlace: Bool, from old: Terminal.Snapshot) {
        // A full-screen page's lines are its rows, so the position holds still as the program scrolls it.
        if holdingPlace, !old.isAlternate {
            // With no history left, a place in history is gone, so the view goes to the latest.
            guard place.row >= old.history.count || historyCount > 0 else { return settle(holdingPlace: false) }
            position = max(0, (row - firstRow) * rowHeight + place.part)
        }
        settle(holdingPlace: holdingPlace)
    }

    /// The rule: your place holds within the content, and otherwise the view moves the least distance into the latest.
    private mutating func settle(holdingPlace: Bool) {
        position = holdingPlace ? clamp(position, to: 0...contentEnd) : clamp(position, to: latest)
    }

    /// The other screen replaces the content and your place with it, so any scroll ends and the view goes to the latest from its top.
    private mutating func switchScreen(to next: Terminal.Snapshot) {
        source = next
        measure()
        absoluteSelection = nil
        unpassed = 0
        position = screenTop
        scrollToLatest()
    }

    private mutating func measure() {
        guard let source else {
            outputRows = 0
            return
        }
        var last = source.rows.count - 1
        while last > source.cursorRow, source.rows[last].isBlank(columns: source.size.columns) { last -= 1 }
        outputRows = last + 1
    }

    private func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func distance(from value: Int, to range: ClosedRange<Int>) -> Int {
        max(0, range.lowerBound - value, value - range.upperBound)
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
        /// A number for each distinct text, so lines compare as numbers. Lines matched against these
        /// carry on the same numbering.
        private var numbers: [String: Int]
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

        func nearestSurvivingRow(to index: Int, from old: Lines, nearest: Bool) -> Int? {
            for distance in 1..<old.lines.count {
                let following = index + distance
                if following < old.lines.count, let target = match(following, from: old, nearest: nearest) {
                    return lines[target].rows.lowerBound
                }
                let preceding = index - distance
                if preceding >= 0, let target = match(preceding, from: old, nearest: nearest) {
                    return lines[target].rows.upperBound
                }
            }
            return nil
        }
    }

    /// Like a terminal emulator's line translation, keep printed spaces and omit unused trailing cells.
    /// Copied text keeps concealed characters, so selecting and copying reveals them as in other
    /// terminals. Spoken text reads them as the blank cells they show.
    func text(in selection: Selection, spoken: Bool = false) -> String {
        guard let source else { return "" }
        let range = selection.shifted(by: top)
        let a = min(range.anchor, range.head), b = max(range.anchor, range.head)
        let lo = max(0, a.row), hi = min(source.count - 1, b.row)
        guard lo <= hi else { return "" }
        var result = ""
        for y in lo...hi {
            let row = source.row(atAbsoluteIndex: y)
            if y > lo && !row.isWrapped { result.append("\n") }
            var column = y == a.row ? min(max(0, a.column), source.size.columns - 1) : 0
            if column > 0 && row[column - 1].width == 2 { column -= 1 }
            let end = y == b.row ? min(max(-1, b.column), source.size.columns - 1) : source.size.columns - 1
            let limit = min(end + 1, source.textEnd(in: y))
            while column < limit {
                let cell = row[column]
                result.append(cell.text(spoken: spoken))
                column += max(1, cell.width)
            }
        }
        return result
    }

    /// The logical line through `row`, from its first cell to the end of its text.
    func line(row: Int) -> Selection? {
        guard let source else { return nil }
        let rows = source.logicalRows(containing: min(max(top + row, 0), source.count - 1))
        return Selection(anchorRow: rows.lowerBound, anchorColumn: 0, headRow: rows.upperBound,
                         headColumn: max(0, source.textEnd(in: rows.upperBound) - 1)).shifted(by: -top)
    }

    mutating func selectLine(row: Int) {
        selection = line(row: row)
    }

    mutating func selectWord(row: Int, column: Int) {
        guard let source else { return }
        let y = min(max(top + row, 0), source.count - 1)
        let x = min(max(column, 0), source.size.columns - 1)
        let lines = source.logicalRows(containing: y)
        // Gather cells of just this logical line. The two halves of a wide glyph occupy one token.
        var spans: [(start: Cell, end: Cell, group: Int)] = []
        var selected = 0
        for index in lines {
            let row = source.row(atAbsoluteIndex: index)
            let end = max(source.textEnd(in: index), index == y ? x + 1 : 0)
            var c = 0
            while c < end {
                let cell = row[c]
                let last = c + max(1, cell.width) - 1
                if index == y, (c...last).contains(x) { selected = spans.count }
                let group = Self.wordGroup(cell.text)
                spans.append((.init(row: index, column: c), .init(row: index, column: last), group))
                c = last + 1
            }
        }
        guard !spans.isEmpty else { return }
        var first = selected, last = selected
        let group = spans[selected].group
        while first > 0 && spans[first - 1].group == group { first -= 1 }
        while last + 1 < spans.count && spans[last + 1].group == group { last += 1 }
        absoluteSelection = .init(anchor: spans[first].start, head: spans[last].end)
    }

    private static func wordGroup(_ text: String) -> Int {
        guard let c = text.first, !c.isWhitespace else { return 0 }
        return "()[]{}'\"\u{60},;:".contains(c) ? Int(c.unicodeScalars.first!.value) + 2 : 1
    }
}

extension Terminal.Cell {
    /// The cell's copied or spoken text, where an empty cell reads as a space. Spoken concealed text reads as
    /// one space per UTF-16 unit, so spoken and copied text share every range.
    func text(spoken: Bool) -> String {
        if text.isEmpty { return " " }
        return spoken && style.invisible ? String(repeating: " ", count: text.utf16.count) : text
    }
}

private extension TerminalMetalView.Selection {
    typealias Cell = Viewport.Cell
    var anchor: Cell { .init(row: anchorRow, column: anchorColumn) }
    var head: Cell { .init(row: headRow, column: headColumn) }

    init(anchor: Cell, head: Cell) {
        self.init(anchorRow: anchor.row, anchorColumn: anchor.column, headRow: head.row, headColumn: head.column)
    }

    func shifted(by delta: Int) -> Self {
        .init(anchorRow: anchorRow + delta, anchorColumn: anchorColumn, headRow: headRow + delta, headColumn: headColumn)
    }
}

private extension Terminal.Snapshot {
    var count: Int { history.count + rows.count }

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

private extension Terminal.Row {
    /// Every cell is a space that shows the default background.
    func isBlank(columns: Int) -> Bool {
        (0..<columns).allSatisfy { column in
            let cell = self[column]
            return (cell.text.isEmpty || cell.text == " ") && cell.style.background == .default && !cell.style.inverse
        }
    }
}
