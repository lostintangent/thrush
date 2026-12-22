/// The view onto the terminal's lines: history above the screen, the inset that covers the canvas's
/// bottom, and the position where the grid's top sits. Only a scroll moves the position. When anything
/// else changes, a view at the latest stays there and otherwise your place holds, as
/// docs/design/scrolling.md describes. Every length is in device pixels.
///
/// Every row here counts from the oldest in history, in the cells and ranges the viewport takes and those it gives.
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

    /// The terminal the viewport shows, as a reader's copy holds it.
    package var source: Terminal? { box?.terminal }
    /// The source, which the viewport reads in place.
    var box: Box? {
        didSet { (taken, found) = (nil, nil) }
    }
    /// Keeps the viewport small, so its copies don't move the whole terminal.
    final class Box: Sendable {
        let terminal: Terminal
        init(_ terminal: consuming Terminal) { self.terminal = terminal }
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
    /// Whether the frame rests on the rows at rest and the terminal view lifts from them to the position, as on
    /// iPhone. On Mac the frame starts at the position.
    package let lifts: Bool
    /// The canvas's height when a turn began, which the frame keeps until the turn ends.
    private var heldHeight: Int?
    /// The rows the frame adds above and below the held grid while a turn holds it, so the rows the new canvas
    /// shows past the held grid are drawn before the program answers. There are as many above as below, so a host
    /// that centers the frame on the held grid keeps it in place. They only grow while the hold lasts.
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
    /// The link the frame shows engaged: the one under the pointer while the link modifier is held, the one a press
    /// holds down, or the one a menu holds, which only the menu's close lets go.
    package internal(set) var engagedLink: EngagedLink?
    /// What each row draws, which keeps the rows a renderer already has.
    package var rows = RowBuilder()
    var finder = LinkFinder()
    /// The rows last taken from the content for a frame.
    var taken: (range: Range<Int>, rows: [Terminal.Row])?
    /// The URLs last found in the shown rows.
    var found: (rows: Range<Int>, links: [LinkFinder.Found])?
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
    /// Where the press's last drag held the selection, from the canvas's top less the lift, so it stays under a still
    /// pointer as the rows move, and when history last scrolled toward it past the rows' top or bottom, with the part
    /// of a row that scroll still owes.
    var dragged: (x: Double, y: Double, scrolled: (time: Double, due: Double)?)?
    /// The link a menu holds, and whether the menu lifted its cells.
    var menuLink: (number: UInt32, lifted: Bool)?
    /// The finished command whose bar shows under the pointer, as its absolute rows from its prompt's, and whether the
    /// pointer has left it, while its bar fades out. Its rows stay found while the pointer moves beside them and the
    /// frame draws them, so a long command's bar costs what a short one's does.
    package internal(set) var hoveredCommand: (rows: ClosedRange<Int>, left: Bool)?
    /// The command a jump landed on, as its prompt's absolute row, while its bar shows.
    package internal(set) var landedCommand: Int?
    /// Whether the content is a copy ``resizeAhead(to:)`` resized, until the next content replaces it.
    package private(set) var isResizedAhead = false
    /// The content that showed when a delete key went out, until content that changes it shows.
    var beforeDelete: Box?

    package init(lifts: Bool = false) { self.lifts = lifts }

    package var historyCount: Int { box?.terminal.history.count ?? 0 }
    private var screenTop: Int { historyCount * rowHeight }

    /// The position that shows the newest output with its cursor: the screen's top, where the whole screen shows
    /// above the inset. While a resize waits for the program's answer, it's where the new grid will put the
    /// screen's top, so the answer moves nothing. Before the canvas is laid out, the screen fits.
    package var latest: Int {
        guard let box, height > 0 else { return screenTop }
        return screenTop + box.terminal.rowsIntoHistory(resizingTo: rows(fitting: height - inset)) * rowHeight
    }

    package var isAtLatest: Bool { abs(position - latest) <= rowHeight / 2 }
    /// Whether the position is at or past the screen's top, or the latest when a taller grid's wait puts it above.
    /// A scroll that begins here goes to the program while the program takes scrolling.
    package var isOnScreen: Bool { position >= min(screenTop, latest) }
    /// Rows of history that fit with the screen in the canvas. The frame rests on them with the screen.
    private var rowsAtRest: Int {
        guard lifts, let box, height > 0 else { return 0 }
        return max(0, min(box.terminal.history.count, rows(fitting: height) - box.terminal.size.rows))
    }
    // Out of line, so the scrolls and layouts that read it share one copy.
    private var restTop: Int { @inline(never) get { screenTop - rowsAtRest * rowHeight } }
    /// How far the position sits below the top of the rows at rest. The terminal view rises by it, so a view that
    /// doesn't lift has none.
    package var lift: Int { lifts ? max(0, position - restTop) : 0 }
    /// Where the frame's top sits, from the content's top: at the position, or at the top of the rows at rest below it,
    /// which the lift raises.
    private var frameTop: Int { @inline(never) get { min(position, restTop) } }
    /// How far into its first row the frame starts.
    package var part: Int { frameTop % rowHeight }
    /// The first row the frame shows.
    package var top: Int { frameTop / rowHeight }
    /// How many rows of history the frame shows above the screen.
    package var offset: Int { historyCount - top }
    /// The rows the frame shows: as many as the screen has, and any more that cross the canvas less its padding, down
    /// to the screen's last. Out of line, so its readers share one copy.
    package var rowsShown: Range<Int> {
        @inline(never) get {
            guard let box else { return 0..<0 }
            let crossing = metrics?.rows(part: part, height: height).upperBound ?? 0
            return top..<min(box.terminal.rowCount, top + max(box.terminal.size.rows, crossing))
        }
    }
    /// The shown rows on the canvas. The lift raises the rows above them past the canvas's top, so nothing reads, links
    /// or touches those.
    package var rowsOnCanvas: Range<Int> { rowsShown.dropFirst(lift / rowHeight) }
    /// Where a row's top sits on the canvas.
    package func y(_ row: Int) -> Float { (metrics?.y(row) ?? 0) - Float(frameTop) }
    /// Out of line, so its callers share one copy.
    @inline(never)
    private func rows(fitting height: Int) -> Int { metrics?.rows(fitting: height) ?? 1 }

    // MARK: Changes

    /// Another terminal replaces the content. The canvas, the inset and find's query stay. Row generations count
    /// within one terminal, so the next frame builds every row and the links are read again.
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

    /// Lets go of the content, so a hidden view's copy doesn't keep rows alive that the program has since written
    /// over. It keeps a copy the reader's place, a selection or find is in, since they find their text again in it.
    /// The next content shows at the latest, as the first content does.
    package mutating func release() {
        guard !holdsPlace, selection == nil, query.isEmpty else { return }
        box = nil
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

    /// A turn holds the frame at the canvas's height while the canvas takes its new size, until the turn ends.
    /// The wait already places the held grid where the new grid will put its rows.
    package mutating func beginHold() {
        guard heldHeight == nil else { return }
        heldHeight = height
    }

    package mutating func endHold() { (heldHeight, rowsAround) = (nil, 0) }

    /// Shows the content resized to `size`, for a frame the program's answer to that grid has missed. That's what the
    /// answer will show, less any output still on its way, and the answer replaces it as a resize would.
    package mutating func resizeAhead(to size: Terminal.Size) {
        guard var next = box?.terminal, next.size != size else { return }
        // At the latest with no selection or find, nothing reads above the screen, so the copy needn't reflow it.
        if holdsPlace || selection != nil || !query.isEmpty { next.resize(to: size) } else { next.resizeScreen(to: size) }
        display(next)
        isResizedAhead = true
    }

    /// The content changes.
    package mutating func display(_ next: consuming Terminal) {
        if let before = beforeDelete, before.terminal.generation != next.generation {
            beforeDelete = nil
            fadeErased(from: before.terminal, to: next)
        }
        let ahead = isResizedAhead
        isResizedAhead = false
        // A copy resized ahead numbers its rows apart from the program's terminal, so the next content's rows could
        // match ones built or read here. Its lines are the same ones, so your place and the selection follow them
        // as they follow a resize.
        if ahead {
            rows.reset()
            finder.reset()
        }
        // A program that changes how it tracks the pointer hears it afresh.
        if box?.terminal.modes.mouseTracking != next.modes.mouseTracking { forgetPointer() }
        // A reset starts both screens over, with new rows and links that can take old links' numbers.
        guard let old = box, old.terminal.isAlternate == next.isAlternate, old.terminal.resets == next.resets else {
            return switchScreen(to: next)
        }
        let holds = holdsPlace
        let place = lineAtTop
        let resized = ahead || old.terminal.size != next.size
        let discarded = max(0, next.history.evictedRows &- old.terminal.history.evictedRows)
        box = Box(next)
        var row = place.row
        if resized {
            endPress()
            (hoveredCommand, landedCommand) = (nil, nil)
            if holds || selection != nil || currentMatchStart != nil {
                let before = Lines(old.terminal), after = Lines(box!.terminal, numberedLike: before)
                func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: true) }
                row = after.row(of: row, from: before, nearest: true)
                if let range = selection {
                    selection = find(range.anchor).flatMap { a in find(range.head).map { .init(anchor: a, head: $0) } }
                }
                currentMatchStart = currentMatchStart.flatMap(find)
            }
            findMatches()
        } else {
            row -= discarded
            if let range = selection, discarded > 0 {
                let shifted = range.shifted(by: -discarded)
                selection = min(shifted.headRow, shifted.anchorRow) >= 0 ? shifted : nil
            }
            if discarded > 0 {
                shiftPress(by: -discarded)
                shiftCommands(by: -discarded)
            }
            findHoveredCommand()
            updateMatches(from: old, discarded: discarded)
        }
        restore(place, at: row, holdingPlace: holds, from: old)
    }

    /// Fades the text a delete key's echo erased: the cells the cursor passed leftward on its line, when they held text
    /// before and are blank now and the rest of the line stayed. So a program that shifts the rest over, moves the
    /// cursor without erasing, as Vim's normal mode does, or echoes nothing, as a password prompt does, fades nothing.
    /// Out of line, so a keystroke's echo with nothing to fade costs one call.
    @inline(never)
    private mutating func fadeErased(from before: borrowing Terminal, to after: borrowing Terminal) {
        func line(_ terminal: borrowing Terminal) -> Int {
            terminal.history.evictedRows &+ terminal.history.count &+ terminal.cursorRow
        }
        let columns = after.size.columns
        guard before.size == after.size, before.isAlternate == after.isAlternate, before.resets == after.resets,
              line(before) == line(after), after.cursorColumn < before.cursorColumn else { return }
        let old = before.row(atAbsoluteIndex: before.history.count + before.cursorRow)
        let new = after.row(atAbsoluteIndex: after.history.count + after.cursorRow)
        let erased = after.cursorColumn..<min(before.cursorColumn, columns)
        // A space a program wrote and a cell nothing has written read the same, so an erase over trailing spaces
        // leaves the rest of the line as it was.
        func text(_ row: Terminal.Row, _ column: Int) -> UInt32 {
            let scalar = row.stored(at: column).scalar
            return scalar == 0x20 ? 0 : scalar
        }
        var fades = false
        for column in after.cursorColumn..<columns {
            let was = text(old, column), now = text(new, column)
            let isErased = column < erased.upperBound
            guard now == (isErased ? 0 : was) else {
                fades = false
                break
            }
            fades = fades || isErased && was != 0
        }
        if fades { rows.fade(erased, of: old, line: line(after), alternate: after.isAlternate) }
    }

    /// Shows `next` through ``display(_:)``, or ``replace(_:keepingPreviousShell:)`` if `replacing`, unless it would
    /// lower the lift, and returns whether it did. A host animating the lift holds content that would lower it until
    /// the animation ends.
    package mutating func showIfLiftHolds(_ next: consuming Terminal, replacing: Bool = false,
                                          keepingPreviousShell: Bool = false) -> Bool {
        var after = self
        if replacing { after.replace(next, keepingPreviousShell: keepingPreviousShell) } else { after.display(next) }
        guard after.lift >= lift else { return false }
        self = after
        return true
    }

    package mutating func replace(_ next: consuming Terminal, keepingPreviousShell: Bool = false) {
        // The next terminal's row generations count on their own, so its rows could match ones built or read here.
        isResizedAhead = false
        beforeDelete = nil
        rows.reset()
        finder.reset()
        forgetPointer()
        // It numbers its links afresh too, so a link held or engaged here could name a different one there.
        menuLink = nil
        endPress()
        engagedLink = nil
        (hoveredCommand, landedCommand) = (nil, nil)
        if keepingPreviousShell {
            // The previous shell's rows keep their positions in history, including identical prompts.
            let history = next.history.count
            display(next)
            if let range = selection, max(range.anchorRow, range.headRow) >= history {
                selection = nil // The old screen's unused trailing rows were discarded.
            }
            if let start = currentMatchStart, start.row >= history { currentMatchStart = nil }
            // History can lose those rows without evicting any, so the matches can't follow from what it evicted.
            return findMatches()
        }
        // Serialized replay has its own history indexes. Identify surviving rows by their logical text.
        let holds = holdsPlace
        guard let old = box, old.terminal.isAlternate == next.isAlternate,
              holds || selection != nil || currentMatchStart != nil
        else { return switchScreen(to: next) }

        let place = lineAtTop
        let previous = selection
        box = Box(next)
        let before = Lines(old.terminal), after = Lines(box!.terminal, numberedLike: before)
        func find(_ cell: Cell) -> Cell? { after.cell(of: cell, from: before, nearest: false) }
        selection = nil
        restore(place, at: after.row(of: place.row, from: before, nearest: false), holdingPlace: holds, from: old)
        currentMatchStart = currentMatchStart.flatMap(find)
        findMatches()

        guard let previous, let a = find(previous.anchor), let b = find(previous.head),
              (previous.anchor <= previous.head) == (a <= b) else { return }
        let candidate = Selection(anchor: a, head: b)
        let text = box!.terminal.text(in: candidate)
        if text.utf8.elementsEqual(old.terminal.text(in: previous).utf8) { selection = candidate }
    }

    // MARK: Scrolls

    /// Begins a reader's scroll, or joins the one in progress. A gesture offers its first travel to the program
    /// unless the reader holds Shift. The viewport decides whether the program takes it.
    package mutating func beginScroll(offering distance: Int? = nil) {
        guard !isScrolling else { return }
        isScrolling = true
        // A scroll that begins in history stays on the position.
        staysOnScreen = distance != nil && programTakesScrolling && isOnScreen
        guard staysOnScreen, let distance else { return }
        let room = distance < 0 ? position - latest : distance > 0 ? latest - position : .max
        // A pixel of room is the rounding of a native offset onto the edge.
        passes = room <= 1
    }

    /// Begins a scroll that goes to the program without picking, for the momentum of a gesture that passed.
    package mutating func beginPass() {
        guard !isScrolling else { return }
        (isScrolling, passes, staysOnScreen) = (true, true, true)
    }

    package mutating func scroll(to target: Int) {
        guard isScrolling, !passes else { return }
        position = staysOnScreen ? latest : clamp(target)
        holdRowsAround()
    }

    /// A whole scroll: it begins, moves and ends. Returns the rows it passes to the program.
    @discardableResult
    package mutating func scroll(by distance: Int, offeringToProgram: Bool = false) -> Int {
        let joins = isScrolling
        beginScroll(offering: offeringToProgram ? distance : nil)
        let rows = passes ? pass(distance) : 0
        scroll(to: position + distance)
        if !joins { endScroll() }
        return rows
    }

    /// Whole rows of travel for the program, toward newer lines when positive. The remainder waits for the
    /// next call. Nothing goes once the program no longer takes scrolling.
    package mutating func pass(_ distance: Int) -> Int {
        guard isScrolling, passes, box?.terminal.programTakesScrolling == true else { return 0 }
        if unpassed != 0, (unpassed < 0) != (distance < 0) { unpassed = 0 }
        unpassed += distance
        let rows = unpassed / rowHeight
        unpassed -= rows * rowHeight
        return rows
    }

    /// Where a scroll that stops at `target` settles: within half a row of the latest, there.
    package func resting(at target: Int) -> Int {
        if isScrolling && staysOnScreen { return latest }
        let target = clamp(target)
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
        guard let band = shownBand(barHeight: barHeight), box?.terminal.isAlternate == false,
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
    func shownBand(barHeight: Int) -> (top: Int, bottom: Int)? {
        guard let clip = metrics?.clip(height: height - inset) else { return nil }
        return (position + max(0, barHeight - clip.lowerBound),
                position + max(clip.upperBound, barHeight) - clip.lowerBound)
    }

    // MARK: Keys

    /// What ⌘←, or ⌘→ with `end`, sends to move to the start or end of the line, as in a Mac text field, and with
    /// `shift` to select to it. A full-screen program on the alternate screen hears Home or End, with Shift when
    /// `shift` is held. On the main screen it's Control-A or Control-E, which every shell's line editor reads as the
    /// line's start and end, while some, macOS's own zsh among them, read Home and End only in the form a terminal
    /// sends in application cursor mode. A shell's line editor has no selection to extend, so Shift moves there too.
    package func lineKey(end: Bool, shift: Bool) -> Terminal.Input {
        if box?.terminal.isAlternate == true { return .key(end ? .end : .home, modifiers: shift ? .shift : []) }
        return .key(.character(end ? "e" : "a"), modifiers: .control)
    }

    // MARK: Rules

    /// A scroll in progress or a view away from the latest holds its place. Otherwise the view stays at the latest.
    private var holdsPlace: Bool { isScrolling || !isAtLatest }

    /// Your place: the line at the canvas's top, in absolute rows, and how far into it the canvas's top sits.
    private var lineAtTop: (row: Int, part: Int) { (position / rowHeight, position % rowHeight) }

    /// After the content changes, puts `place`, now at absolute `row`, back at the canvas's top.
    private mutating func restore(_ place: (row: Int, part: Int), at row: Int, holdingPlace: Bool, from old: Box) {
        // A full-screen page's lines are its rows, so the position holds still as the program scrolls it.
        if holdingPlace, !old.terminal.isAlternate {
            // With no history left, a place in history is gone, so the view goes to the latest.
            guard place.row >= old.terminal.history.count || historyCount > 0 else { return settle(holdingPlace: false) }
            position = max(0, row * rowHeight + place.part)
        }
        settle(holdingPlace: holdingPlace)
    }

    /// The rule: your place holds within the content, and otherwise the view goes to the latest.
    private mutating func settle(holdingPlace: Bool) {
        position = holdingPlace ? clamp(position) : latest
        holdRowsAround()
    }

    /// While a turn holds the frame, the rows the canvas shows below the held grid, raised by the lift, draw around
    /// it.
    private mutating func holdRowsAround() {
        guard let heldHeight else { return }
        let lifted = (lift + rowHeight - 1) / rowHeight
        rowsAround = max(rowsAround, rows(fitting: height) + lifted - rows(fitting: heldHeight))
    }

    /// The other screen, or a reset one, replaces the content and your place with it, so any scroll ends and the view
    /// goes to the latest from its top. The selection, the current match, the press, the engaged link and the link a
    /// menu holds were in the content. A find before the view showed anything starts on the first content.
    private mutating func switchScreen(to next: consuming Terminal) {
        let isFirst = box == nil
        box = Box(next)
        selection = nil
        currentMatchStart = nil
        findMatches()
        menuLink = nil
        endPress()
        engagedLink = nil
        (hoveredCommand, landedCommand) = (nil, nil)
        unpassed = 0
        position = screenTop
        scrollToLatest()
        if isFirst { showMatch(older: nil) }
    }

    private func clamp(_ value: Int) -> Int { min(max(value, 0), latest) }

    /// A terminal's logical lines, each known by its text and its neighbours' text. Resize and replay
    /// rebuild every row, so both find a line again by its text and as many of its neighbours as agree.
    /// Resize takes the nearest of the best-agreeing lines. Replay takes one only when the most specific
    /// agreement names it alone in both terminals, since a repeated line can't prove which copy a person
    /// was reading.
    private struct Lines {
        let source: Terminal
        private(set) var lines: [(rows: ClosedRange<Int>, text: Int)] = []
        private(set) var lineAtRow: [Int] = []
        /// A number for each distinct text, keyed by its bytes, so lines compare as numbers. Lines matched
        /// against these carry on the same numbering.
        private var numbers: [[UInt8]: Int]
        /// The lines with each text, in order.
        private var linesWithText: [[Int]]

        init(_ source: Terminal, numberedLike other: Lines? = nil) {
            self.source = source
            numbers = other?.numbers ?? [:]
            numbers.reserveCapacity(numbers.count + source.rowCount)
            lineAtRow.reserveCapacity(source.rowCount)
            var start = 0
            while start < source.rowCount {
                let rows = source.logicalRows(containing: start)
                let line = source.text(of: rows)
                let text = numbers[line] ?? numbers.count
                numbers[line] = text
                lineAtRow.append(contentsOf: repeatElement(lines.count, count: rows.count))
                lines.append((rows, text))
                start = rows.upperBound + 1
            }
            linesWithText = Array(repeating: [], count: numbers.count)
            for (index, line) in lines.enumerated() { linesWithText[line.text].append(index) }
        }

        private func text(at index: Int) -> Int? { lines.indices.contains(index) ? lines[index].text : nil }

        /// The one line with text `number` whose neighbours have the texts given, where `nil` takes any neighbour.
        private func only(_ number: Int, before: Int?, after: Int?) -> Int? {
            var found: Int?
            for line in linesWithText[number]
            where (before == nil || text(at: line - 1) == before) && (after == nil || text(at: line + 1) == after) {
                if found != nil { return nil }
                found = line
            }
            return found
        }

        /// The line here that is line `index` of `old`.
        func match(_ index: Int, from old: Lines, nearest: Bool) -> Int? {
            let number = old.lines[index].text
            guard nearest else {
                let above = old.text(at: index - 1), below = old.text(at: index + 1)
                var best = -1, matched: Int?
                for (before, after) in [(nil, nil), (above, nil), (nil, below), (above, below)] {
                    guard old.only(number, before: before, after: after) == index,
                          let target = only(number, before: before, after: after) else { continue }
                    let score = (before == nil ? 0 : 1) + (after == nil ? 0 : 1)
                    if score > best { (best, matched) = (score, target) } else if score == best && matched != target { matched = nil }
                }
                return matched
            }
            func agree(_ line: Int, _ oldLine: Int) -> Int {
                lines.indices.contains(line) && old.lines.indices.contains(oldLine) && lines[line].text == old.lines[oldLine].text ? 1 : 0
            }
            let start = old.lines[index].rows.lowerBound
            var best: (line: Int, score: Int, distance: Int)?
            for line in linesWithText[number] {
                let score = agree(line - 1, index - 1) + agree(line + 1, index + 1)
                let distance = abs(lines[line].rows.lowerBound - start)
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

private extension Terminal {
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
