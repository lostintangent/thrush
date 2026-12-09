/// What a person does with a pointer. A program that tracks the pointer hears it, and otherwise the pointer is the
/// reader's, who selects text, opens links and clicks. Points are in the canvas's device pixels from its top-left
/// corner. The link modifier is the platform's own, such as ⌘ on a Mac, and never reaches the program.
extension Viewport {
    /// What the host does after a pointer event.
    package enum PointerOutcome {
        case none
        /// Send the program this report, which goes to a program that tracks the pointer or a shell that asked for
        /// clicks on its command line, as ``clickReport(at:)`` finds them.
        case report(Terminal.Input.Pointer)
        /// The reader pressed or dragged, so the selection may have changed.
        case select
        /// Show the menu, for a secondary press the program doesn't take.
        case menu
        /// Open the link, or show its menu where it doesn't open at once.
        case open(number: UInt32, link: Terminal.Link)
        /// One click without modifiers that didn't move or select. A displaced terminal reclaims its client with it
        /// once the platform knows no second click follows.
        case click
        /// Send the program this arrow `count` times, for a click on the shell's command line that walks its cursor
        /// there, as ``arrows(to:)`` finds them.
        case arrows(Terminal.Input.Key, count: Int)
    }

    /// The left button's press that the reader keeps, from press to release.
    struct Press {
        /// The edge a drag by character extends from, as ``edge(at:)`` finds it, in absolute rows.
        var anchor: Cell
        let clicks: Int
        /// The word or line the press selected, which a drag keeps whole as it extends either way from it.
        var initial: Selection?
        /// The link the press holds down, which opens if the button comes up over it.
        let link: UInt32?
        /// One click with no modifiers, which may end as a click.
        let plain: Bool
        /// Whether a drag has reached an edge other than the anchor.
        var moved = false
        /// Whether the pointer is over the press's link.
        var onLink = true

        /// The press's link as the frame shows it: pressed while the pointer is over it. Off it, a press with the link
        /// modifier leaves it up but engaged, as the modifier shows it, and a finger's leaves nothing.
        var engaged: EngagedLink? {
            guard let link else { return nil }
            return onLink ? .init(number: link, pressed: true) : plain ? nil : .init(number: link, pressed: false)
        }
    }

    /// Whether the program hears the pointer: it listens and tracks the pointer, and the screen shows.
    package var reportsPointer: Bool {
        programListens && isOnScreen && box.map { $0.terminal.modes.mouseTracking != .off } == true
    }

    /// Whether the program takes a scroll that the viewport passes to it.
    package var programTakesScrolling: Bool { programListens && box?.terminal.programTakesScrolling == true }

    /// The cell under a point, in absolute rows. A point beside the grid or below it takes the nearest cell, one over
    /// rows the lift raised past the canvas's top takes the first row on the canvas, and one over the inset takes the
    /// last row that shows above it.
    package func cell(at point: (x: Double, y: Double)) -> Cell? {
        guard let metrics, let box else { return nil }
        let columns = box.terminal.size.columns
        let y = min(point.y, Double(metrics.clip(height: height - inset).upperBound + lift - 1))
        let row = Int(((y + Double(part) - Double(metrics.y(0))) / Double(rowHeight)).rounded(.down))
        var column = max(0, min(columns - 1, Int(((point.x - Double(metrics.x(0))) / metrics.advancePixels).rounded(.down))))
        // Rounded edges can fall either side of the nominal advance.
        if column + 1 < columns, point.x >= Double(metrics.x(column + 1)) {
            column += 1
        } else if column > 0, point.x < Double(metrics.x(column)) {
            column -= 1
        }
        return Cell(row: top + min(max(row, firstRowOnCanvas), shownCount - 1), column: column)
    }

    /// The edge between cells nearest a point, as the cell after it, so its column runs from 0 at a row's start to the
    /// columns at its end. An edge never falls within a wide glyph, and one past the end of a row's text, where a copy
    /// stops, is that end.
    package func edge(at point: (x: Double, y: Double)) -> Cell? {
        guard let metrics, let box, var edge = cell(at: point) else { return nil }
        let cells = box.terminal.row(atAbsoluteIndex: edge.row)
        if edge.column > 0, cells.stored(at: edge.column - 1).width == 2 { edge.column -= 1 }
        let after = edge.column + max(1, cells.stored(at: edge.column).width)
        if point.x >= Double(metrics.x(edge.column) + metrics.x(after)) / 2 { edge.column = after }
        if edge.column > cells.trimmedLength { edge.column = min(edge.column, box.terminal.textEnd(in: edge.row)) }
        return edge
    }

    /// The link whose text is under a point. Unlike ``cell(at:)``, the point must be inside one of the link's cells,
    /// so the margins and the space beside a link aren't part of it.
    package mutating func link(at point: (x: Double, y: Double)) -> (number: UInt32, link: Terminal.Link)? {
        guard let metrics, let cell = cell(at: point) else { return nil }
        let y = Double(metrics.y(cell.row - top) - Float(part))
        guard Double(metrics.x(cell.column)) <= point.x, point.x < Double(metrics.x(cell.column + 1)),
              y <= point.y, point.y < y + Double(rowHeight) else { return nil }
        return link(in: cell)
    }

    /// The link in a shown cell: the program's link its style names, or a URL found in the shown rows. Out of line, so
    /// the lookups that walk a link's cells share one copy.
    @inline(never)
    package mutating func link(in cell: Cell) -> (number: UInt32, link: Terminal.Link)? {
        guard let box, (0..<box.terminal.size.columns).contains(cell.column) else { return nil }
        let row = cell.row - top
        guard row >= 0, row < shownCount else { return nil }
        let style = box.terminal.row(atAbsoluteIndex: cell.row)[cell.column].style
        if let link = box.terminal.link(for: style) { return (style.link, link) }
        return foundLinks.first { $0.runs.contains { $0.row == row && $0.columns.contains(cell.column) } }
            .map { ($0.number, $0.link) }
    }

    // MARK: Buttons

    /// A button comes down `clicks` times in quick succession. With the link modifier, a left press on a link holds
    /// it down. A program that tracks the pointer gets the press unless Shift is held, and then that button's drags and
    /// release. Otherwise a secondary press asks for the menu, and a left press selects: one click clears the
    /// selection, two select a word and three a line, and Shift extends the selection there is to the nearest edge.
    package mutating func press(_ button: Terminal.Input.Pointer.Button, clicks: Int, modifiers: Terminal.Input.Modifiers,
                                linkModifier: Bool, at point: (x: Double, y: Double)) -> PointerOutcome {
        guard let box, let cell = cell(at: point), let edge = edge(at: point) else { return .none }
        if button == .left { endPress() }
        if button == .left, linkModifier, let hit = link(at: point) {
            press = Press(anchor: cell, clicks: clicks, link: hit.number, plain: false)
            engage(press?.engaged)
            return .none
        }
        if reportsPointer, !modifiers.contains(.shift) || captured & button.bit != 0 {
            captured |= button.bit
            return report(.press, button, at: cell, modifiers: modifiers)
        }
        guard button == .left else { return button == .right ? .menu : .none }
        if modifiers.contains(.shift), let extended = selection {
            let ends = box.terminal.edges(of: extended)
            let anchor = extended.anchor <= extended.head ? ends.start : ends.end
            selection = Selection(from: anchor, to: edge)
            press = Press(anchor: anchor, clicks: 1, link: nil, plain: false)
            return .select
        }
        switch clicks {
        case ...1: selection = nil
        case 2: selection = box.terminal.word(row: cell.row, column: cell.column)
        default: selection = box.terminal.line(through: cell.row)
        }
        let plain = clicks == 1 && modifiers.isEmpty && !linkModifier
        press = Press(anchor: edge, clicks: clicks, initial: selection, link: nil, plain: plain)
        return .select
    }

    /// The pointer moves with a button down. A press on a link stays pressed while the pointer is over it. A left
    /// press extends the selection by character, word or line, as many times as it was clicked. By character, it
    /// runs between the press's edge and the one nearest the pointer, so a click's drag selects nothing until the
    /// pointer crosses half a cell, while a drag by Shift or a handle keeps its last cells where the two meet. A press
    /// that selected a word or line keeps it whole, and extends from its far end to the edge, word or line under the
    /// pointer. Past the rows' top or bottom, history scrolls as ``scrollSelection(at:)`` says.
    package mutating func drag(_ button: Terminal.Input.Pointer.Button, modifiers: Terminal.Input.Modifiers,
                               at point: (x: Double, y: Double)) -> PointerOutcome {
        if button == .left, var press {
            if let number = press.link {
                press.onLink = link(at: point)?.number == number
                self.press = press
                engage(press.engaged)
                return .none
            }
            dragged = (point.x, point.y - Double(lift), dragged?.scrolled)
            guard let box, let cell = cell(at: point), let edge = edge(at: point) else { return .none }
            if edge != press.anchor { self.press?.moved = true }
            let before = selection
            if let initial = press.initial {
                let ends = box.terminal.edges(of: initial)
                let extent = switch press.clicks {
                case ...1: (start: edge, end: edge)
                case 2: box.terminal.edges(of: box.terminal.word(row: cell.row, column: cell.column))
                default: box.terminal.edges(of: box.terminal.line(through: cell.row))
                }
                selection = extent.start < ends.start ? Selection(from: ends.end, to: extent.start)
                    : extent.end > ends.end ? Selection(from: ends.start, to: extent.end) : initial
            } else if let between = Selection(from: press.anchor, to: edge) {
                selection = between
            } else if press.plain {
                selection = nil
            }
            return selection == before ? .none : .select
        }
        guard captured & button.bit != 0, reportsPointer, let cell = cell(at: point) else { return .none }
        return report(.move, button, at: cell, modifiers: modifiers)
    }

    /// A button comes up, or the platform cancels its press. A held link opens if the button comes up over it,
    /// unless it ends a double click, and stays engaged while the link modifier is held. A captured button's release
    /// always reaches a program that still tracks the pointer, so no button stays down. A click on a finished
    /// command's bar selects its output, unless a `finger` tapped there, since no bar showed under it first. A click on
    /// the command line the shell waits at moves its cursor there, with the press a shell that asked for clicks hears or
    /// else the arrows that walk it.
    package mutating func release(_ button: Terminal.Input.Pointer.Button, modifiers: Terminal.Input.Modifiers,
                                  linkModifier: Bool, at point: (x: Double, y: Double),
                                  cancelled: Bool = false, finger: Bool = false) -> PointerOutcome {
        if button == .left, let press {
            endPress()
            if let number = press.link {
                let hit = cancelled ? nil : link(at: point)
                engage(linkModifier ? hit.map { .init(number: $0.number, pressed: false) } : nil)
                guard let hit, hit.number == number, press.clicks <= 1 else { return .none }
                return .open(number: number, link: hit.link)
            }
            guard !cancelled, press.plain, !press.moved, modifiers.isEmpty, !linkModifier else { return .none }
            if !finger, let command = command(at: point),
               let output = box?.terminal.output(around: command.lowerBound) {
                selection = output
                return .select
            }
            if let report = clickReport(at: point) { return .report(report) }
            if let arrows = arrows(to: point) { return .arrows(arrows.key, count: arrows.count) }
            return .click
        }
        guard captured & button.bit != 0 else { return .none }
        captured &= ~button.bit
        guard reportsPointer, let cell = cell(at: point) else { return .none }
        return report(.release, button, at: cell, modifiers: modifiers)
    }

    // MARK: Past the edges

    /// Whether history scrolls under a drag that holds the selection past the rows' top or bottom, as
    /// ``scrollSelection(at:)`` scrolls it.
    package var scrollsSelection: Bool { edgeSpeed != 0 }

    /// A drag that holds the selection past the rows' top or bottom scrolls history that way a row at a time, ten rows
    /// a second at the edge and ten more for each row's height past it, and the selection extends to the rows that move
    /// under the pointer, as if it dragged there again. Each step scrolls the whole rows due in the time since the
    /// last, counting at most ``Animation/longestStep`` of it, and the first step only marks the time. Whole rows keep
    /// a step from ending within half a row of the latest, where the scroll would settle back. The program never hears
    /// it. Returns whether the scroll goes on, so a host steps it at each refresh until it doesn't. It stops at the
    /// oldest line and at the latest.
    package mutating func scrollSelection(at time: Double) -> Bool {
        let speed = edgeSpeed
        guard speed != 0, let dragged else {
            dragged?.scrolled = nil
            return false
        }
        var due = 0.0
        if let scrolled = dragged.scrolled {
            due = scrolled.due + speed * min(max(time - scrolled.time, 0), Animation.longestStep)
            scroll(by: Int(due) * rowHeight)
        }
        self.dragged?.scrolled = (time, due.truncatingRemainder(dividingBy: 1))
        _ = drag(.left, modifiers: [], at: (dragged.x, dragged.y + Double(lift)))
        return true
    }

    /// How fast history scrolls under the drag, in rows a second toward newer lines when positive, or 0 between the
    /// rows' top and bottom and past an edge with no more history that way. Out of line, so the pointer, the frame and
    /// each step share one copy.
    private var edgeSpeed: Double { @inline(never) get {
        guard let point = dragged, let metrics else { return 0 }
        let clip = metrics.clip(height: height - inset)
        let (top, bottom, row) = (Double(clip.lowerBound), Double(clip.upperBound), Double(rowHeight))
        if point.y < top, position > 0 { return -10 * (row + top - point.y) / row }
        if point.y >= bottom, position < latest { return 10 * (row + point.y - bottom) / row }
        return 0
    } }

    // MARK: Moves without a button

    /// The pointer moves with no button down. A program that tracks every move hears it, once for each cell.
    package mutating func hover(modifiers: Terminal.Input.Modifiers, at point: (x: Double, y: Double)) -> PointerOutcome {
        guard press == nil, captured == 0, reportsPointer, !modifiers.contains(.shift),
              let cell = cell(at: point) else { return .none }
        return report(.move, .none, at: cell, modifiers: modifiers)
    }

    /// The pointer rests at `point`, or off the canvas at nil, as it moves, the link modifier changes or the rows move
    /// under it. The link under it engages while the link modifier is held, and a link a press holds stays engaged,
    /// pressed while the pointer is over it. The program never hears of it.
    package mutating func engageLink(at point: (x: Double, y: Double)?, linkModifier: Bool) {
        // Only a press or the modifier asks what's under the pointer, so output under a resting pointer doesn't.
        if var press, let number = press.link {
            press.onLink = point.flatMap { link(at: $0) }?.number == number
            self.press = press
            engage(press.engaged)
        } else if linkModifier, let hit = point.flatMap({ link(at: $0) }) {
            engage(.init(number: hit.number, pressed: false))
        } else {
            engage(nil)
        }
    }

    // MARK: Touches and menus

    /// A finger comes down on the link under a point and presses it, as the left button would with the link modifier.
    /// Its drags keep the link pressed while the finger is over it, and ``endPress()`` lets go as it lifts. A program
    /// that tracks the pointer takes the finger. Returns whether the finger is on a link.
    package mutating func pressLink(at point: (x: Double, y: Double)) -> Bool {
        guard !reportsPointer, let cell = cell(at: point), let hit = link(at: point) else { return false }
        press = Press(anchor: cell, clicks: 1, link: hit.number, plain: true)
        engage(press?.engaged)
        return true
    }

    /// A menu opens over a link, which stays engaged and pressed until the menu closes, with its cells lifted into the
    /// menu if `lifted`. One menu shows at a time, and while it does the press and the pointer leave the link alone.
    package mutating func holdLink(_ number: UInt32, lifted: Bool = false) {
        menuLink = (number, lifted)
        engage(nil)
    }

    /// The menu over a link closes, and the press shows its link again. A menu that closes after another opened has
    /// nothing to let go.
    package mutating func releaseLink(_ number: UInt32) {
        guard menuLink?.number == number else { return }
        menuLink = nil
        engage(press?.engaged)
    }

    /// Engages a link, unless a menu holds one. Out of line, so its callers share one copy.
    @inline(never)
    private mutating func engage(_ link: EngagedLink?) {
        engagedLink = menuLink.map { .init(number: $0.number, pressed: true, lifted: $0.lifted) } ?? link
    }

    /// Rows of scrolling for the program at a point, toward newer lines when positive, as ``pass(_:)`` measures them.
    /// Each row is a wheel step, which the encoder sends as an arrow key on the alternate screen when the program
    /// doesn't track the pointer. Shift keeps the scroll from the program.
    package func wheel(_ rows: Int, modifiers: Terminal.Input.Modifiers,
                       at point: (x: Double, y: Double)) -> [Terminal.Input.Pointer] {
        guard let cell = cell(at: point) else { return [] }
        return wheel(rows, modifiers: modifiers, at: cell)
    }

    // Out of line, so a pointer's wheel and a page of scrolling share one copy.
    @inline(never)
    private func wheel(_ rows: Int, modifiers: Terminal.Input.Modifiers, at cell: Cell) -> [Terminal.Input.Pointer] {
        guard programTakesScrolling, !modifiers.contains(.shift), rows != 0 else { return [] }
        let step = Terminal.Input.Pointer(.press, button: rows < 0 ? .wheelUp : .wheelDown,
                                          row: max(0, cell.row - historyCount), column: cell.column, modifiers: modifiers)
        return Array(repeating: step, count: min(64, abs(rows)))
    }

    // MARK: Keys

    /// Shift-Page Up and Shift-Page Down page through history rather than reach the program: -1 for a page toward
    /// older lines and 1 toward newer, or nil for any other input.
    package static func pages(for input: Terminal.Input) -> Int? {
        if case .key(.pageUp, .shift) = input { return -1 }
        if case .key(.pageDown, .shift) = input { return 1 }
        return nil
    }

    /// A page is the screen's rows less one, so the line at the edge stays in view. It's a whole scroll of its own,
    /// so it ends any scroll in progress first. A program that takes scrolling gets the page from the screen as the
    /// wheel steps this returns, at the screen's middle, as VoiceOver's page passes it.
    @discardableResult
    package mutating func scrollPage(by pages: Int, offeringToProgram: Bool = false) -> [Terminal.Input.Pointer] {
        endScroll()
        guard let size = box?.terminal.size else { return [] }
        let rows = scroll(by: pages * max(1, size.rows - 1) * rowHeight, offeringToProgram: offeringToProgram)
        return wheel(rows, modifiers: [], at: Cell(row: historyCount + size.rows / 2, column: size.columns / 2))
    }

    /// Input goes to the program from the latest, and lets go of the selection. When `input` is a delete key, Backspace
    /// with any modifiers, Control-W or Control-U, the content that shows now is kept, so the text the program's echo
    /// erases fades out. Returns whether that changes what shows.
    @discardableResult
    package mutating func prepareForInput(_ input: Terminal.Input? = nil) -> Bool {
        let changes = isScrolling || selection != nil || position != latest
        scrollToLatest()
        selection = nil
        beforeDelete = input.map(Self.deletes) == true ? box : nil
        return changes
    }

    /// Whether a key deletes the text before the cursor in a shell or an editor's insert mode.
    private static func deletes(_ input: Terminal.Input) -> Bool {
        switch input {
        case .key(.backspace, _): return true
        case .key(.character(let key, _), .control): return key == "w" || key == "u"
        default: return false
        }
    }

    // MARK: Rules

    /// The program's next report starts afresh, with no buttons captured.
    package mutating func forgetPointer() {
        (captured, lastReport) = (0, nil)
    }

    /// Drops the reader's press in progress, and the link it holds down. Out of line, so its callers share one copy.
    @inline(never)
    package mutating func endPress() {
        let link = press?.link
        (press, dragged) = (nil, nil)
        if link != nil { engage(nil) }
    }

    /// History drops its oldest rows, so the press's cells move up with their text, and a press whose text is gone ends.
    mutating func shiftPress(by rows: Int) {
        guard var press else { return }
        press.anchor.row += rows
        press.initial = press.initial?.shifted(by: rows)
        if press.anchor.row < 0 || press.initial.map({ min($0.anchorRow, $0.headRow) < 0 }) == true {
            endPress()
        } else {
            self.press = press
        }
    }

    /// A report at a cell, on the screen's rows. A move within the cell of the last report sends nothing.
    private mutating func report(_ action: Terminal.Input.Pointer.Action, _ button: Terminal.Input.Pointer.Button,
                                 at cell: Cell, modifiers: Terminal.Input.Modifiers) -> PointerOutcome {
        let pointer = Terminal.Input.Pointer(action, button: button, row: max(0, cell.row - historyCount),
                                             column: cell.column, modifiers: modifiers)
        guard action != .move || pointer != lastReport else { return .none }
        lastReport = pointer
        return .report(pointer)
    }
}

private extension Terminal.Input.Pointer.Button {
    /// The button's bit in ``Viewport/captured``.
    var bit: UInt8 {
        switch self {
        case .left: 1
        case .middle: 2
        case .right: 4
        case .none: 8
        case .wheelUp: 16
        case .wheelDown: 32
        }
    }
}
