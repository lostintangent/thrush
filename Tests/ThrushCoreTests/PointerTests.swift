import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func aPointFindsTheCellUnderItAndTheNearestOneBesideOrBelowTheGrid() {
    let terminal = Terminal(columns: 4, rows: 2, "\(esc)]8;;https://a.io\u{7}ab\(esc)]8;;\u{7}")
    var viewport = mac(terminal)
    #expect(viewport.cell(at: (19.9, 10)) == .init(row: 1, column: 1))
    #expect(viewport.cell(at: (95, 300)) == .init(row: 1, column: 3))
    // A link is only under a point inside one of its cells.
    #expect(viewport.link(at: at(0, 1))?.link.uri == "https://a.io")
    #expect(viewport.link(at: (5, 25)) == nil && viewport.link(at: (-1, 5)) == nil)

    // New metrics with the same rows move the columns.
    viewport.layout(height: 20, metrics: GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0),
                                                     advance: 20, ascent: 8, xHeight: 5, ascender: 7), inset: 0)
    #expect(viewport.cell(at: (19.9, 10)) == .init(row: 1, column: 0))
}

@Test func aPointFindsItsCellThroughThePartAndAtEverySnappedEdge() {
    // A font's advance is fractional, so the columns' edges round to whole pixels either side of it.
    let metrics = GridMetrics(scale: 2, pointSize: 6.5, lineHeight: 1.2, padding: (5, 4, 3, 4), advance: 3.65, ascent: 6,
                              xHeight: 3.5, ascender: 5)
    let terminal = Terminal(columns: 30, rows: 8, numbered(0..<16))
    var viewport = Viewport()
    viewport.layout(height: 8 * metrics.rowHeightPixels + 16, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    viewport.scroll(by: 7 - viewport.rowHeight)
    #expect(viewport.part == 7)
    let x = Double(metrics.x(3)) + 1, rowHeight = Double(viewport.rowHeight)
    for row in 1..<8 {
        let y = Double(metrics.y(row)) - 7
        #expect(viewport.cell(at: (x, y + 0.01))?.row == viewport.top + row)
        #expect(viewport.cell(at: (x, y + rowHeight - 0.01))?.row == viewport.top + row)
        #expect(viewport.cell(at: (x, y - 0.01))?.row == viewport.top + row - 1)
    }
    let y = Double(metrics.y(1))
    for column in 0..<30 {
        #expect(viewport.cell(at: (Double(metrics.x(column)), y))?.column == column)
        #expect(viewport.cell(at: (Double(metrics.x(column + 1)) - 0.01, y))?.column == column)
    }
}

@Test func aDragFromADoubleOrTripleClickKeepsItsFirstWordOrLineWholeEitherWay() {
    let terminal = Terminal(columns: 20, rows: 3, "alpha beta gamma\r\ndelta epsilon")
    var viewport = mac(terminal)
    #expect(named(viewport.press(2, at(0, 7))) == "select")
    #expect(selectedText(viewport) == "beta")
    #expect(named(viewport.drag(at(1, 2))) == "select")
    #expect(selectedText(viewport) == "beta gamma\ndelta")
    #expect(named(viewport.drag(at(1, 3))) == "none")
    _ = viewport.drag(at(0, 1))
    #expect(selectedText(viewport) == "alpha beta")
    // A secondary press asks for the menu and leaves the drag going.
    #expect(named(viewport.press(1, at(0, 1), button: .right)) == "menu")
    _ = viewport.drag(at(1, 8))
    #expect(selectedText(viewport) == "beta gamma\ndelta epsilon")
    #expect(named(viewport.release(at(1, 8))) == "none")
    #expect(named(viewport.drag(at(0, 0))) == "none")

    _ = viewport.press(3, at(1, 0))
    #expect(selectedText(viewport) == "delta epsilon")
    _ = viewport.drag(at(0, 3))
    #expect(selectedText(viewport) == "alpha beta gamma\ndelta epsilon")
}

@Test func shiftExtendsTheSelectionThereIsAndAClickWithoutOneClearsIt() {
    let terminal = Terminal(columns: 20, rows: 3, "alpha beta gamma\r\ndelta epsilon")
    var viewport = mac(terminal)
    _ = viewport.press(2, at(0, 7))
    _ = viewport.release(at(0, 7))
    #expect(named(viewport.press(1, at(1, 4), modifiers: .shift)) == "select")
    #expect(selectedText(viewport) == "beta gamma\ndelta")
    _ = viewport.drag(at(1, 8), modifiers: .shift)
    #expect(selectedText(viewport) == "beta gamma\ndelta eps")
    // The extension has no word to keep whole, so a drag back shrinks it.
    _ = viewport.drag(at(0, 8), modifiers: .shift)
    #expect(selectedText(viewport) == "bet")
    _ = viewport.release(at(0, 8), modifiers: .shift)
    _ = viewport.press(2, before(0, 0), modifiers: .shift)
    #expect(selectedText(viewport) == "alpha ")
    // A selection that runs backward extends from its end.
    _ = viewport.release(before(0, 0), modifiers: .shift)
    _ = viewport.press(1, before(0, 10), modifiers: .shift)
    #expect(selectedText(viewport) == "beta")

    _ = viewport.press(1, at(0, 0))
    #expect(viewport.selection == nil)
    _ = viewport.press(1, at(1, 4), modifiers: .shift)
    #expect(viewport.selection == nil)
}

@Test func aSecondaryPressThatSelectsAWordForItsMenuLeavesNoPressToDrag() {
    let terminal = Terminal(columns: 20, rows: 2, "alpha beta gamma")
    var viewport = mac(terminal)
    #expect(named(viewport.press(1, at(0, 7), button: .right)) == "menu")
    viewport.selectWord(at: at(0, 7))
    #expect(named(viewport.drag(at(0, 13))) == "none" && selectedText(viewport) == "beta")
    #expect(named(viewport.press(1, at(0, 7), button: .middle)) == "none")
}

@Test func aDragStaysOnItsTextAsOutputMovesItAndEndsWhenHistoryDropsIt() {
    var terminal = Terminal(columns: 20, rows: 4, numbered(0..<5))
    var viewport = mac(terminal)
    _ = viewport.press(1, before(0, 0))
    #expect(viewport.terminal?.row(atAbsoluteIndex: viewport.top).text == "row 2")
    viewport.display("row 5\r\nrow 6\r\n", from: &terminal)
    _ = viewport.drag(at(2, 4))
    #expect(selectedText(viewport) == "row 2\nrow 3\nrow 4\nrow 5\nrow 6")

    // A double click's word stays whole as output moves it.
    _ = viewport.press(2, at(0, 0))
    #expect(selectedText(viewport) == "row")
    viewport.display("row 7\r\n", from: &terminal)
    _ = viewport.drag(at(2, 4))
    #expect(selectedText(viewport) == "row 4\nrow 5\nrow 6\nrow 7")

    // At the oldest line, history drops the pressed row's neighbor above, then the row itself.
    terminal.write(numbered(7..<terminal.history.limit + 10))
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -viewport.position)
    #expect(viewport.top == 0)
    let first = viewport.terminal?.row(atAbsoluteIndex: viewport.top + 1).text
    _ = viewport.press(1, before(1, 0))
    viewport.display("next\r\n", from: &terminal)
    _ = viewport.drag(at(3, 2))
    #expect(selectedText(viewport)?.hasPrefix(first ?? "?") == true)
    viewport.display("next\r\n", from: &terminal)
    #expect(named(viewport.drag(at(3, 3))) == "none")

    // A triple click's line stays whole as history drops the rows above it, and its press and selection end once
    // history drops the line's first row, though the pressed row stays.
    let wrapped = String(repeating: "w", count: 15)
    terminal = Terminal(columns: 10, rows: 4, historyLimit: 2, "top\r\n\(wrapped)\r\nshort")
    viewport = mac(terminal)
    _ = viewport.press(3, at(2, 1))
    viewport.display("\r\na\r\nb\r\nc", from: &terminal)
    _ = viewport.drag(at(0, 2))
    #expect(selectedText(viewport) == "\(wrapped)\nshort")
    viewport.display("\r\nd", from: &terminal)
    #expect(named(viewport.drag(at(0, 3))) == "none" && viewport.selection == nil)
}

@Test func aDragEndsWhenTheGridOrTheScreenChanges() {
    var terminal = Terminal(columns: 20, rows: 4, "one two\r\nthree\r\n$ ls")
    var viewport = mac(terminal)
    // Its selection follows its text as a narrower grid rewraps the line above it.
    _ = viewport.press(1, before(1, 0))
    _ = viewport.drag(at(1, 15))
    terminal.resize(to: .init(columns: 5, rows: 3))
    viewport.display(terminal.snapshot())
    #expect(named(viewport.drag(at(1, 2))) == "none")
    #expect(selectedText(viewport) == "three")
    // One that runs past the end of a line, as Select All's can, ends on the line's last cell as the grid narrows.
    viewport.selection = .init(anchor: .init(row: 0, column: 0), head: .init(row: 1, column: 4))
    terminal.resize(to: .init(columns: 4, rows: 3))
    viewport.display(terminal.snapshot())
    #expect(viewport.selection?.head == .init(row: 1, column: 3) && selectedText(viewport) == "one two")

    _ = viewport.press(1, at(0, 0))
    viewport.display("\(esc)[?1049h", from: &terminal)
    #expect(named(viewport.drag(at(1, 2))) == "none")
}

@Test func aResetEndsTheSelectionTheDragAndTheLinkItHeld() {
    var terminal = Terminal(columns: 20, rows: 4, numbered(0..<10))
    var viewport = mac(terminal)
    _ = viewport.press(1, at(0, 0))
    _ = viewport.drag(at(1, 2))
    viewport.display("\(esc)cone\r\ntwo\r\nthree\r\nfour", from: &terminal)
    #expect(viewport.selection == nil)
    #expect(named(viewport.drag(at(1, 2))) == "none" && viewport.selection == nil)

    // The new screen's first link takes the number of the link the press holds.
    viewport.display("\(esc)c\(esc)]8;;https://old.example\u{7}old\(esc)]8;;\u{7}", from: &terminal)
    let number = viewport.terminal!.rows[0][0].style.link
    _ = viewport.press(1, at(0, 1), linkModifier: true)
    viewport.display("\(esc)c\(esc)]8;;https://new.example\u{7}new\(esc)]8;;\u{7}", from: &terminal)
    #expect(viewport.terminal!.rows[0][0].style.link == number)
    #expect(viewport.engagedLink == nil)
    #expect(named(viewport.release(at(0, 1), linkModifier: true)) == "none")
}

@Test func aLinkPressedWithTheLinkModifierOpensOnlyWhereItCameUpOnceAndUncancelled() {
    var terminal = Terminal(columns: 20, rows: 2, "\(esc)]8;;https://b.io\u{7}docs\(esc)]8;;\u{7} more")
    var viewport = mac(terminal)
    let number = viewport.terminal!.rows[0][0].style.link
    #expect(named(viewport.press(1, at(0, 1), linkModifier: true)) == "none")
    #expect(viewport.engagedLink == .init(number: number, pressed: true))
    _ = viewport.drag(at(0, 6))
    #expect(viewport.engagedLink == .init(number: number, pressed: false))
    _ = viewport.drag(at(0, 2))
    #expect(viewport.engagedLink == .init(number: number, pressed: true))
    // Output under the held pointer asks again what's under it.
    viewport.engageLink(at: at(0, 6), linkModifier: true)
    #expect(viewport.engagedLink == .init(number: number, pressed: false))
    #expect(named(viewport.release(at(0, 2), linkModifier: true)) == "open https://b.io")
    #expect(viewport.engagedLink == .init(number: number, pressed: false))
    #expect(viewport.selection == nil)

    _ = viewport.press(1, at(0, 1), linkModifier: true)
    #expect(named(viewport.release(at(0, 6))) == "none")
    #expect(viewport.engagedLink == nil)
    _ = viewport.press(1, at(0, 1), linkModifier: true)
    #expect(named(viewport.release(at(0, 1), cancelled: true)) == "none")
    _ = viewport.press(2, at(0, 1), linkModifier: true)
    #expect(named(viewport.release(at(0, 1))) == "none")
    // Without the modifier, a press on a link selects.
    #expect(named(viewport.press(2, at(0, 1))) == "select")
    #expect(selectedText(viewport) == "docs")

    // A program that tracks the pointer doesn't hear a press with the modifier on a link, and the selection stays.
    viewport.display("\(esc)[?1000;1006h", from: &terminal)
    #expect(named(viewport.press(1, at(0, 1), linkModifier: true)) == "none")
    #expect(named(viewport.release(at(0, 1), linkModifier: true)) == "open https://b.io")
    #expect(selectedText(viewport) == "docs")
    // A press the program hears lets go of a link held down before it.
    _ = viewport.press(1, at(0, 1), linkModifier: true)
    #expect(named(viewport.press(1, at(0, 6), linkModifier: true)) == "report" && viewport.engagedLink == nil)
}

@Test func aClickIsOnePlainPressAndReleaseThatDidntMoveOrGetCancelled() {
    let terminal = Terminal(columns: 20, rows: 2)
    var viewport = mac(terminal)
    _ = viewport.press(1, at(0, 1))
    #expect(named(viewport.release(at(0, 1))) == "click")
    _ = viewport.press(1, at(0, 1))
    _ = viewport.drag(at(1, 1))
    #expect(named(viewport.release(at(1, 1))) == "none")
    _ = viewport.press(1, at(0, 1))
    #expect(named(viewport.release(at(0, 1), cancelled: true)) == "none")
    _ = viewport.press(1, at(0, 1))
    #expect(named(viewport.release(at(0, 1), modifiers: .alt)) == "none")
    _ = viewport.press(1, at(0, 1), modifiers: .control)
    #expect(named(viewport.release(at(0, 1))) == "none")
    _ = viewport.press(2, at(0, 1))
    #expect(named(viewport.release(at(0, 1))) == "none")
    _ = viewport.press(1, at(0, 1), linkModifier: true)
    #expect(named(viewport.release(at(0, 1))) == "none")
}

@Test func aDragSelectsBetweenEdgesSoAClickThatWobblesWithinHalfACellSelectsNothing() {
    let terminal = Terminal(columns: 20, rows: 3, "alpha beta\r\nab翼cd")
    var viewport = mac(terminal)
    // A move that stays nearest the press's edge, or doesn't move at all, selects nothing and ends as a click.
    _ = viewport.press(1, (12, 5))
    #expect(named(viewport.drag((12, 5))) == "none" && named(viewport.drag((14.9, 8))) == "none")
    #expect(viewport.selection == nil && named(viewport.release((14.9, 8))) == "click")

    // Past the middle of a cell, the drag selects it, and back at the press's edge it selects nothing but isn't a click.
    _ = viewport.press(1, (12, 5))
    #expect(named(viewport.drag((15, 5))) == "select" && selectedText(viewport) == "l")
    _ = viewport.drag((8, 5))
    #expect(viewport.selection == nil && named(viewport.release((8, 5))) == "none")
    _ = viewport.press(1, (16, 5))
    _ = viewport.drag((4, 5))
    #expect(selectedText(viewport) == "al")

    // A wide glyph's edges are on either side of it.
    _ = viewport.press(1, before(1, 0))
    _ = viewport.drag((29, 15))
    #expect(selectedText(viewport) == "ab")
    _ = viewport.drag((31, 15))
    #expect(selectedText(viewport) == "ab翼" && viewport.edge(at: (31, 15))?.column == 4)
}

@Test func blankCellsPastARowsTextAreItsEnd() {
    let terminal = Terminal(columns: 20, rows: 4, "alpha beta\r\nab\r\n\r\ngamma")
    var viewport = mac(terminal)
    // A press and a drag that both stay past the end select nothing and end as a click.
    _ = viewport.press(1, at(0, 12))
    _ = viewport.drag(at(0, 18))
    #expect(viewport.selection == nil && named(viewport.release(at(0, 18))) == "click")

    // From past the end, a drag onto the text selects from the line's end, and one onto the next row takes its break.
    _ = viewport.press(1, at(0, 12))
    _ = viewport.drag(before(0, 6))
    #expect(selectedText(viewport) == "beta")
    _ = viewport.drag(at(1, 0))
    #expect(selectedText(viewport) == "\na")

    // A drag that ends past a row's end stops at its text, so no blank cells past it light up.
    _ = viewport.press(1, before(0, 6))
    _ = viewport.drag(at(1, 15))
    #expect(selectedText(viewport) == "beta\nab" && viewport.selection?.columns(in: viewport.top + 1, width: 20) == 0..<2)
    _ = viewport.drag(at(2, 15))
    #expect(selectedText(viewport) == "beta\nab\n" && viewport.selection?.columns(in: viewport.top + 2, width: 20) == nil)

    // Up past an earlier row's end, the selection starts at that end and takes its break.
    _ = viewport.press(1, before(3, 2))
    _ = viewport.drag(at(1, 15))
    #expect(selectedText(viewport) == "\n\nga")
}

@Test func aProgramHearsThePointerOnItsScreenOncePerCellUnlessShiftKeepsItForThePerson() {
    var terminal = Terminal(columns: 30, rows: 10, numbered(0..<12))
    var viewport = mac(terminal)
    #expect(named(viewport.press(1, at(2, 3))) == "select")
    _ = viewport.release(at(2, 3))
    viewport.display("\(esc)[?1000;1002;1003;1006h", from: &terminal)
    #expect(sent(viewport.hover(modifiers: [], at: at(2, 3)), to: terminal) == "\(esc)[<35;4;3M")
    #expect(named(viewport.hover(modifiers: [], at: (38, 28))) == "none")
    #expect(named(viewport.press(1, at(2, 3), modifiers: .shift)) == "select")
    _ = viewport.release(at(2, 3), modifiers: .shift)
    #expect(sent(viewport.press(1, at(1, 4)), to: terminal) == "\(esc)[<0;5;2M")
    #expect(sent(viewport.drag(at(1, 5), modifiers: .shift), to: terminal) == "\(esc)[<36;6;2M")
    #expect(named(viewport.hover(modifiers: [], at: at(1, 6))) == "none")
    #expect(sent(viewport.release(at(1, 5), modifiers: .shift), to: terminal) == "\(esc)[<4;6;2m")
    #expect(sent(viewport.hover(modifiers: [], at: at(1, 6)), to: terminal) == "\(esc)[<35;7;2M")
    #expect(named(viewport.hover(modifiers: .shift, at: at(1, 7))) == "none")

    // History isn't the program's, so a button it holds goes quiet there.
    #expect(sent(viewport.press(1, at(2, 3)), to: terminal) == "\(esc)[<0;4;3M")
    viewport.scroll(by: -10)
    #expect(!viewport.reportsPointer && named(viewport.drag(at(1, 5))) == "none")
    #expect(named(viewport.release(at(1, 5))) == "none")
    #expect(named(viewport.press(1, at(2, 3))) == "select")
    viewport.scrollToLatest()
    viewport.programListens = false
    #expect(named(viewport.press(1, at(2, 3))) == "select")
}

@Test func aButtonTheProgramHeardPressedAlwaysComesUp() {
    var terminal = Terminal(columns: 30, rows: 10, "\(esc)[?1000;1006h")
    var viewport = mac(terminal)
    #expect(sent(viewport.press(1, at(2, 3)), to: terminal) == "\(esc)[<0;4;3M")
    #expect(sent(viewport.press(1, at(2, 3), modifiers: .shift), to: terminal) == "\(esc)[<4;4;3M")
    #expect(sent(viewport.release(at(2, 3), cancelled: true), to: terminal) == "\(esc)[<0;4;3m")
    _ = viewport.press(1, at(2, 3), button: .right)
    #expect(sent(viewport.release(at(2, 3), button: .right, modifiers: .shift), to: terminal) == "\(esc)[<6;4;3m")
    // Each button comes up on its own, so the left one stays down while the right one comes up.
    _ = viewport.press(1, at(2, 3))
    _ = viewport.press(1, at(2, 3), button: .right)
    _ = viewport.release(at(2, 3), button: .right)
    #expect(sent(viewport.release(at(2, 3), modifiers: .shift), to: terminal) == "\(esc)[<4;4;3m")

    // Once the program tracks the pointer another way, or stops hearing it, it holds no buttons, so it hears no drag
    // and Shift keeps the release for the person.
    _ = viewport.press(1, at(2, 3))
    viewport.display("\(esc)[?1002h", from: &terminal)
    #expect(named(viewport.drag(at(2, 4))) == "none")
    #expect(named(viewport.release(at(2, 3), modifiers: .shift)) == "none")
    _ = viewport.press(1, at(2, 3))
    viewport.programListens = false
    viewport.programListens = true
    #expect(named(viewport.release(at(2, 3), modifiers: .shift)) == "none")
    // A replay starts its reports afresh too.
    _ = viewport.press(1, at(2, 3))
    viewport.replace(terminal.snapshot())
    #expect(named(viewport.release(at(2, 3), modifiers: .shift)) == "none")
}

@Test func aWheelScrollsTheProgramAtThePointUpToSixtyFourRowsAtATime() {
    var terminal = Terminal(columns: 30, rows: 10)
    var viewport = mac(terminal)
    #expect(viewport.wheel(-3, modifiers: [], at: at(2, 3)).isEmpty)
    viewport.display("\(esc)[?1000;1006h", from: &terminal)
    let up = viewport.wheel(-3, modifiers: [], at: at(2, 3))
    #expect(up.count == 3 && up.allSatisfy { terminal.sends(.pointer($0)) == "\(esc)[<64;4;3M" })
    #expect(viewport.wheel(100, modifiers: .alt, at: at(2, 3)).count == 64)
    #expect(viewport.wheel(100, modifiers: .alt, at: at(2, 3)).first?.button == .wheelDown)
    #expect(viewport.wheel(3, modifiers: .shift, at: at(2, 3)).isEmpty)
    viewport.programListens = false
    #expect(viewport.wheel(3, modifiers: [], at: at(2, 3)).isEmpty)
}

@Test func aLongPressKeepsItsWordAndExtendsByCellEitherWayWhileOutputScrolls() {
    var terminal = Terminal(columns: 20, rows: 4, "one\r\nalpha beta gamma\r\ndelta\r\n")
    var viewport = mac(terminal)
    let pressed = viewport.pressWord(at: at(1, 7))
    #expect(pressed && selectedText(viewport) == "beta")
    // Output scrolls the word up a row under the finger, and the drag still extends from it.
    viewport.display("epsilon\r\n", from: &terminal)
    let outcome = viewport.drag(.left, modifiers: [], at: at(0, 12))
    #expect(named(outcome) == "select" && selectedText(viewport) == "beta ga")
    _ = viewport.drag(.left, modifiers: [], at: before(0, 2))
    #expect(selectedText(viewport) == "pha beta")
    _ = viewport.drag(.left, modifiers: [], at: at(0, 8))
    #expect(selectedText(viewport) == "beta")
    _ = viewport.drag(.left, modifiers: [], at: at(1, 2))
    #expect(selectedText(viewport) == "beta gamma\ndel")
    viewport.endPress()
    let after = viewport.drag(.left, modifiers: [], at: at(2, 2))
    #expect(named(after) == "none" && selectedText(viewport) == "beta gamma\ndel")
}

@Test func aHandleMovesItsEndUntilItCrossesTheOtherAndThenMovesTheOther() {
    let terminal = Terminal(columns: 20, rows: 2, "alpha beta gamma\r\ndelta epsilon zeta")
    var viewport = mac(terminal)
    viewport.selectWord(at: at(0, 7))
    // The end's handle sits on the boundary after the word, and dragged straight down it keeps its column.
    let end = viewport.selectionEdges().end!
    var start = viewport.moveSelectionEnd(movingStart: false, to: (end.x, end.top + 15))
    #expect(!start && selectedText(viewport) == "beta gamma\ndelta epsi")
    start = viewport.moveSelectionEnd(movingStart: false, to: at(0, 12))
    #expect(!start && selectedText(viewport) == "beta ga")
    start = viewport.moveSelectionEnd(movingStart: false, to: before(0, 2))
    #expect(start && selectedText(viewport) == "pha ")
    start = viewport.moveSelectionEnd(movingStart: true, to: before(0, 4))
    #expect(start && selectedText(viewport) == "a ")
    // On the other end's edge, it leaves the selection as it was.
    start = viewport.moveSelectionEnd(movingStart: true, to: before(0, 6))
    #expect(start && selectedText(viewport) == "a ")
    start = viewport.moveSelectionEnd(movingStart: true, to: before(0, 10))
    #expect(!start && selectedText(viewport) == "beta")
    #expect(viewport.isSelected(at: at(0, 6)) && viewport.isSelected(at: at(0, 9)))
    #expect(!viewport.isSelected(at: at(0, 5)) && !viewport.isSelected(at: at(0, 10)))
    viewport.selectLine(through: viewport.top + 1)
    #expect(selectedText(viewport) == "delta epsilon zeta")
}

@Test func aSelectionDraggedPastTheTopOrBottomScrollsHistoryFasterTheFurtherPastAndStopsAtEitherEnd() {
    var terminal = Terminal(columns: 20, rows: 4, numbered(0..<100))
    var viewport = mac(terminal)
    let latest = viewport.position
    _ = viewport.press(1, at(1, 2))

    // At 60 Hz, each step at the edge owes under a fifth of a row, and history scrolls once a whole row is due, so the
    // view moves clear of the half row by the latest instead of resting back on it.
    _ = viewport.drag((45, -1))
    for step in 0...6 { viewport.scrollSelection(at: Double(step) / 60) }
    #expect(viewport.position == latest - 10)
    _ = viewport.drag(at(3, 4))
    viewport.scrollSelection(at: 0.2)
    #expect(!viewport.scrollsSelection)

    // The first step only marks the time, a step counts at most a twentieth of a second, the part of a row it owes
    // waits for the next, and the selection takes the rows that move under the pointer.
    var distances: [Int] = []
    for (y, time) in [(-10.0, 1.0), (-10, 1.05), (-10, 3), (-20, 3.05), (-30, 3.1)] {
        _ = viewport.drag((42, y))
        let before = viewport.position
        #expect(viewport.scrollsSelection)
        viewport.scrollSelection(at: time)
        distances.append(viewport.position - before)
        #expect(viewport.selection?.head == .init(row: viewport.top, column: 4))
    }
    #expect(distances == [0, -10, -10, -10, -20])
    var time = 3.1, steps = 0
    while viewport.scrollsSelection, steps < 200 {
        viewport.scrollSelection(at: time)
        (time, steps) = (time + 0.05, steps + 1)
    }
    #expect(viewport.position == 0 && selectedText(viewport)?.hasPrefix("0\nrow 1\n") == true)
    #expect(selectedText(viewport)?.hasSuffix("row 97\nrow") == true)

    _ = viewport.drag((42, 50))
    steps = 0
    while viewport.scrollsSelection, steps < 200 {
        viewport.scrollSelection(at: time)
        (time, steps) = (time + 0.05, steps + 1)
    }
    #expect(viewport.position == latest && selectedText(viewport) == " 98\nrow 99\n")
    _ = viewport.release(at(3, 4))
    #expect(!viewport.scrollsSelection)

    // A program that takes scrolling never hears it.
    viewport.display("\(esc)[?1000h", from: &terminal)
    viewport.selection = nil
    _ = viewport.press(1, at(1, 2), modifiers: .shift)
    _ = viewport.drag((45, -10))
    viewport.scrollSelection(at: 0)
    viewport.scrollSelection(at: 0.05)
    #expect(viewport.programTakesScrolling && viewport.position == latest - 10)

    // The alternate screen has no history to scroll.
    viewport = mac(agent())
    _ = viewport.press(1, at(1, 2))
    _ = viewport.drag((45, -10))
    #expect(!viewport.scrollsSelection)
    _ = viewport.drag((45, 300))
    #expect(!viewport.scrollsSelection)
}

@Test func aHandleDraggedPastTheTopOrBottomScrollsHistoryAndTheOtherEndHoldsUntilItLifts() {
    let terminal = Terminal(columns: 20, rows: 4, numbered(0..<10))
    var viewport = mac(terminal)
    viewport.selectWord(at: at(1, 1))
    var start = viewport.moveSelectionEnd(movingStart: true, to: (2, -10))
    #expect(start && viewport.scrollsSelection)
    viewport.scrollSelection(at: 0)
    viewport.scrollSelection(at: 0.05)
    #expect(selectedText(viewport) == "row 6\nrow 7\nrow")

    // Dragged down past the other end and the rows' bottom, it moves the end, and the start stays where it was.
    start = viewport.moveSelectionEnd(movingStart: true, to: (25, 50))
    #expect(!start && viewport.scrollsSelection)
    viewport.scrollSelection(at: 0.1)
    #expect(selectedText(viewport) == " 8\nrow 9\n" && !viewport.scrollsSelection)
    _ = viewport.moveSelectionEnd(movingStart: false, to: (5, -10))
    viewport.endPress()
    #expect(!viewport.scrollsSelection)

    // Held past the top beside the start, the end scrolls history past it, and the start holds as the finger moves on.
    viewport.selectWord(at: at(0, 1))
    start = viewport.moveSelectionEnd(movingStart: false, to: (20, -10))
    viewport.scrollSelection(at: 0)
    viewport.scrollSelection(at: 0.05)
    start = viewport.moveSelectionEnd(movingStart: start, to: (30, -10))
    #expect(start && selectedText(viewport) == " 6\n")
    viewport.endPress()
}

@Test func aFingerOverTheKeyboardSelectsTheLastRowAboveItAndScrollsHistoryThatShowsAboveIt() {
    var viewport = phone(shell())
    viewport.scroll(by: -50)
    var lift = Double(viewport.lift)
    _ = viewport.press(1, (45, 105 + lift))
    _ = viewport.drag((45, 250 + lift))
    var last = viewport.selection.flatMap { viewport.terminal?.row(atAbsoluteIndex: $0.head.row).text }
    #expect(last == viewport.canvasLines.last)

    // Ten points below the keyboard's top, history scrolls a row each twentieth of a second as the view rises.
    _ = viewport.drag((45, 220 + lift))
    #expect(viewport.scrollsSelection)
    viewport.scrollSelection(at: 0)
    viewport.scrollSelection(at: 0.05)
    #expect(Double(viewport.lift) == lift + 10)
    last = viewport.selection.flatMap { viewport.terminal?.row(atAbsoluteIndex: $0.head.row).text }
    #expect(last == viewport.canvasLines.last)
    var time = 0.05, steps = 0
    while viewport.scrollsSelection, steps < 200 {
        viewport.scrollSelection(at: time)
        (time, steps) = (time + 0.05, steps + 1)
    }
    lift = Double(viewport.lift)
    last = viewport.selection.flatMap { viewport.terminal?.row(atAbsoluteIndex: $0.head.row).text }
    #expect(viewport.isAtLatest && lift == 190)
    #expect(last == viewport.canvasLines.last && last?.hasPrefix("$") == true)
}

@Test func theSelectionsEdgesTakeWideGlyphsWholeAndOnlyShowOnTheCanvas() {
    let terminal = Terminal(columns: 6, rows: 3, "h0\r\nh1\r\ny\r\nab翼cd\r\nz")
    var viewport = mac(terminal)
    #expect(viewport.top == 2)
    viewport.selection = Selection(anchor: .init(row: 3, column: 3), head: .init(row: 3, column: 3))
    var edges = viewport.selectionEdges()
    #expect(edges.start! == (20, 10, 20) && edges.end! == (40, 10, 20))
    #expect(viewport.bounds(of: viewport.selection!)! == (20, 10, 40, 20))
    #expect(viewport.isSelected(at: at(1, 2)))
    viewport.selection = Selection(anchor: .init(row: 3, column: 2), head: .init(row: 3, column: 2))
    #expect(viewport.isSelected(at: at(1, 3)))

    // A start above the drawn rows has no edge, and the bounds cover only the rows drawn.
    viewport.selection = Selection(anchor: .init(row: 4, column: 0), head: .init(row: 0, column: 1))
    edges = viewport.selectionEdges()
    #expect(edges.start == nil && edges.end! == (10, 20, 30))
    #expect(viewport.bounds(of: viewport.selection!)! == (0, 0, 60, 30))

    // A row and a half into history, the first row shows only its lower half, and the end's row isn't drawn.
    viewport.scroll(by: -15)
    #expect(viewport.top == 0 && viewport.part == 5)
    edges = viewport.selectionEdges()
    #expect(edges.start! == (10, -5, 5) && edges.end == nil)
    #expect(viewport.bounds(of: viewport.selection!)! == (0, -5, 60, 35))

    // Over the keyboard, the lift raises the rows above the screen past the canvas's top, so they show nothing.
    var phone = phone(shell())
    #expect(phone.rowsOnCanvas.lowerBound == phone.top + 19 && phone.top + 19 == phone.historyCount)
    phone.selection = Selection(anchor: .init(row: 30, column: 0), head: .init(row: 41, column: 2))
    edges = phone.selectionEdges()
    #expect(edges.start == nil && edges.end! == (30, 200, 210))
    #expect(phone.bounds(of: phone.selection!)! == (0, 190, 200, 210))
    phone.selection = Selection(anchor: .init(row: 25, column: 0), head: .init(row: 30, column: 3))
    edges = phone.selectionEdges()
    #expect(edges.start == nil && edges.end == nil && phone.bounds(of: phone.selection!) == nil)
}

@Test func rowsTheLiftRaisesPastTheCanvasHaveNoLinksAndAPointAboveTakesTheFirstRowOnIt() {
    var terminal = Terminal(columns: 40, rows: 21)
    let named = "\(esc)]8;;https://x.io/named\u{7}named\(esc)]8;;\u{7}"
    for i in 0..<60 { terminal.write("\(i) https://x.io/\(i) \(named)\r\n") }
    terminal.write("$ ")
    var viewport = phone(terminal)
    #expect(viewport.rowsOnCanvas.lowerBound == viewport.top + 19)
    #expect(viewport.link(in: Viewport.Cell(row: viewport.top + 5, column: 3)) != nil)
    #expect(viewport.visibleLinks().flatMap(\.runs).map(\.row).min() == viewport.top + 19)
    #expect(viewport.cell(at: at(5, 3)) == .init(row: viewport.top + 19, column: 3))
    #expect(viewport.link(at: at(5, 3)) == nil)
}

@Test func aFingerPressesALinkAndAMenuHoldsItsLinkUntilThatMenuCloses() {
    var terminal = Terminal(columns: 20, rows: 3)
    let files = "\(esc)]8;;file:///a.txt\u{7}a.txt\(esc)]8;;\u{7} \(esc)]8;;file:///b.txt\u{7}b.txt\(esc)]8;;\u{7}"
    terminal.write(files)
    var viewport = mac(terminal)
    let a = viewport.terminal!.rows[0][0].style.link, b = viewport.terminal!.rows[0][6].style.link
    var pressed = viewport.pressLink(at: at(0, 15))
    #expect(!pressed && viewport.engagedLink == nil)

    // A finger presses a link while it's on it, and its menu opens before it lifts.
    pressed = viewport.pressLink(at: at(0, 1))
    #expect(pressed && viewport.engagedLink == .init(number: a, pressed: true))
    _ = viewport.drag(at(0, 15))
    #expect(viewport.engagedLink == nil)
    _ = viewport.drag(at(0, 2))
    #expect(viewport.engagedLink == .init(number: a, pressed: true))
    viewport.holdLink(a, lifted: true)
    // The menu keeps its link through the finger's moves and lift, output under a pointer elsewhere and the input
    // a detach cancels.
    _ = viewport.drag(at(0, 15))
    viewport.endPress()
    viewport.engageLink(at: at(0, 7), linkModifier: true)
    #expect(viewport.engagedLink == .init(number: a, pressed: true, lifted: true))
    viewport.forgetPointer()
    viewport.engageLink(at: nil, linkModifier: false)
    #expect(viewport.engagedLink == .init(number: a, pressed: true, lifted: true))

    // A finger presses the other link while the menu closes, and only that menu's close lets go of its link.
    pressed = viewport.pressLink(at: at(0, 7))
    viewport.releaseLink(b)
    #expect(pressed && viewport.engagedLink == .init(number: a, pressed: true, lifted: true))
    viewport.releaseLink(a)
    #expect(viewport.engagedLink == .init(number: b, pressed: true))
    viewport.endPress()
    #expect(viewport.engagedLink == nil)

    // A menu that opens before the last one closes takes its place, so the late close is a no-op.
    viewport.holdLink(a)
    viewport.holdLink(b)
    viewport.releaseLink(a)
    #expect(viewport.engagedLink == .init(number: b, pressed: true))
    viewport.releaseLink(b)
    viewport.engageLink(at: at(0, 7), linkModifier: true)
    #expect(viewport.engagedLink == .init(number: b, pressed: false))
    // A menu lets go of the link under the pointer, which engages again only when the pointer next asks.
    viewport.holdLink(a)
    viewport.releaseLink(a)
    #expect(viewport.engagedLink == nil)

    // A reset takes the menu's link, and its close comes too late to let go of a finger's press on the new screen.
    viewport.holdLink(a, lifted: true)
    viewport.display("\(esc)c\(files)", from: &terminal)
    #expect(viewport.engagedLink == nil)
    pressed = viewport.pressLink(at: at(0, 1))
    let engaged = viewport.engagedLink
    viewport.releaseLink(a)
    #expect(pressed && engaged?.pressed == true && engaged?.lifted == false && viewport.engagedLink == engaged)
    viewport.endPress()

    // A long press takes a finger's press on a link, and lets go of the link under the pointer until it next asks.
    viewport.engageLink(at: at(0, 1), linkModifier: true)
    _ = viewport.pressLink(at: at(0, 1))
    _ = viewport.pressWord(at: at(0, 1))
    #expect(viewport.engagedLink == nil)
    viewport.endPress()

    // A program that tracks the pointer takes the finger.
    viewport.display("\(esc)[?1000h", from: &terminal)
    pressed = viewport.pressLink(at: at(0, 1))
    #expect(!pressed && viewport.engagedLink == nil)
}

@Test func aReplayLetsGoOfTheLinksOfTheTerminalItReplaces() throws {
    func linking(to uri: String) -> Terminal {
        let terminal = Terminal(columns: 20, rows: 3,
                                "\(esc)]8;;\(uri)\u{7}docs\(esc)]8;;\u{7}\r\none\r\ntwo\r\nthree\r\n$ ")
        return terminal
    }
    let old = linking(to: "https://old.example"), next = linking(to: "https://new.example")
    var viewport = mac(old)
    viewport.scroll(by: -viewport.historyCount * viewport.rowHeight)
    var hit = viewport.link(at: at(0, 1))
    let held = try #require(hit)

    // The replay keeps the person's place, and numbers its own links from the start, so the same number is
    // another link there.
    for replacement in [Viewport.Replacement.replay, .newShell] {
        viewport.holdLink(held.number, lifted: true)
        viewport.replace(next.snapshot(), as: replacement)
        hit = viewport.link(at: at(0, 1))
        #expect(viewport.top == 0 && hit?.number == held.number && hit?.link.uri == "https://new.example")
        #expect(viewport.engagedLink == nil)
        viewport.engageLink(at: nil, linkModifier: false)
        #expect(viewport.engagedLink == nil)
    }
}
