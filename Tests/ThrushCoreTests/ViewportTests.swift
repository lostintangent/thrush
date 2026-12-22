import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func copyIncludesWholeAndConcealedGlyphsAndJoinsOnlySoftWraps() {
    var terminal = Terminal(size: .init(columns: 5, rows: 5))
    _ = terminal.write("abcd\u{1b}[8m翼🐦\u{1b}[28me\u{301}Z\r\nnext  ".utf8)
    let snapshot = terminal.snapshot()
    #expect(snapshot.text(in: .init(anchor: .init(row: 1, column: 1), head: .init(row: 1, column: 2))) == "翼🐦")
    #expect(snapshot.text(in: .init(anchor: .init(row: 4, column: 0), head: .init(row: 0, column: 0)))
            == "abcd翼🐦e\u{301}Z\nnext  ")
    #expect(snapshot.text(in: snapshot.line(through: 1)) == "abcd翼🐦e\u{301}Z")
    #expect(snapshot.text(in: snapshot.word(row: 1, column: 0)) == "abcd翼🐦e\u{301}Z")
}

@Test func lastLinesCountWrappedLinesOnceAndSkipBlankRowsBelow() {
    var terminal = Terminal(size: .init(columns: 5, rows: 6))
    _ = terminal.write("one\r\n\r\nwrapped on\r\n$ \r\n\r\n".utf8)
    let snapshot = terminal.snapshot()
    #expect(snapshot.text(lastLines: 2) == "wrapped on\n$ ")
    #expect(snapshot.text(lastLines: 9) == "one\n\nwrapped on\n$ ")
    #expect(snapshot.text(lastLines: 0) == "")
}

/// The text under a viewport's selection, whose rows count from the oldest in history.
private func selectedText(_ viewport: Viewport) -> String? { viewport.selection.flatMap { viewport.terminal?.text(in: $0) } }

@Test func scrollingAndSelectionStayOnTheSameRowsThroughRingEviction() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<1_100 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -5)
    viewport.selection = viewport.terminal?.line(through: viewport.top + 1)
    let firstLine = viewport.terminal?.text(in: .init(anchor: .init(row: viewport.top, column: 0),
                                                      head: .init(row: viewport.top, column: 19)))
    let selectedLine = selectedText(viewport)
    #expect(firstLine == "row 1092")
    #expect(selectedLine == "row 1093")
    for i in 1_100..<1_112 { _ = terminal.write("row \(i)\r\n".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.offset == 17)
    #expect(viewport.shown[0].text == firstLine)
    #expect(selectedText(viewport) == selectedLine)
    viewport.scroll(by: viewport.offset)
    #expect(selectedText(viewport) == selectedLine)
    _ = terminal.write("\u{1b}[?1049h".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.selection == nil)
    #expect(viewport.historyCount == 0)
}

@Test func aReleasedViewportShowsTheNextContentAtTheLatestUnlessAPlaceASelectionOrFindIsInIt() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<20 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.release()
    #expect(viewport.terminal == nil)
    for i in 20..<40 { _ = terminal.write("row \(i)\r\n".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.isAtLatest && viewport.shown[0].text == "row 37")

    viewport.scroll(by: -5)
    viewport.release()
    #expect(viewport.terminal != nil)
    viewport.scrollToLatest()
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    viewport.release()
    #expect(viewport.terminal != nil)
    viewport.selection = nil
    viewport.find("row 3", matchCase: false, next: true)
    viewport.scrollToLatest()
    viewport.release()
    #expect(viewport.terminal != nil)
}

@Test func reflowPreservesPlaceAndCopyAcrossTheNewWraps() {
    var terminal = Terminal(size: .init(columns: 18, rows: 4))
    _ = terminal.write("build log\r\n0128  units/café/界/long-source-path\r\nok\r\nnext\r\ndone\r\n$ ".utf8)
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -(viewport.historyCount - 1))
    viewport.selection = viewport.terminal?.line(through: viewport.top + 1)
    let selected = selectedText(viewport)
    #expect(selected == "0128  units/café/界/long-source-path")
    terminal.resize(to: .init(columns: 11, rows: 4))
    viewport.display(terminal.snapshot())
    #expect(viewport.shown[0].text == "0128  units")
    #expect(selectedText(viewport) == selected)
}

private func replayScreen(_ lines: [String], columns: Int = 12, rows: Int = 3) -> Terminal {
    var terminal = Terminal(size: .init(columns: columns, rows: rows))
    _ = terminal.write(lines.joined(separator: "\r\n").utf8)
    return terminal.snapshot()
}

@Test func replacingReplayRelocatesWrappedPlaceAndBackwardSelection() {
    var viewport = Viewport()
    viewport.display(replayScreen(["old", "0123456789abcdef", "after", "tail", "extra", "$"], columns: 8))
    viewport.scroll(by: -(viewport.historyCount - 2))
    viewport.selection = .init(anchor: .init(row: viewport.top, column: 3), head: .init(row: viewport.top, column: 0))
    #expect(selectedText(viewport) == "89ab")

    viewport.replace(replayScreen(["new", "old", "0123456789abcdef", "after", "tail", "extra", "$"], columns: 4))
    #expect(viewport.shown.first?.text == "89ab")
    #expect(viewport.selection == .init(anchor: .init(row: viewport.top, column: 3),
                                        head: .init(row: viewport.top, column: 0)))
    #expect(selectedText(viewport) == "89ab")
}

@Test func replacingReplayFindsNearestSurvivingNeighborOrOldestRow() {
    var viewport = Viewport()
    viewport.display(replayScreen(["apple", "birch", "cedar", "elm", "fern", "ivy"]))
    viewport.scroll(by: -(viewport.historyCount - 2))
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    viewport.replace(replayScreen(["first", "elm", "spruce", "birch", "end"]))
    #expect(viewport.shown.first?.text == "elm")
    #expect(viewport.selection == nil)

    viewport.replace(replayScreen(["from scratch", "row two", "three", "four", "five"]))
    #expect(viewport.offset == viewport.historyCount)
    #expect(viewport.shown.first?.text == "from scratch")
}

@Test func replacingReplayUsesUniqueNeighborsAndRejectsAmbiguousEndpoints() {
    var viewport = Viewport()
    viewport.display(replayScreen(["one", "repeat", "two", "tag", "repeat", "end", "live"]))
    viewport.scroll(by: -(viewport.historyCount - 1))
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    viewport.replace(replayScreen(["new", "one", "repeat", "two", "tag", "repeat", "end", "live"]))
    #expect(selectedText(viewport) == "repeat")
    #expect(viewport.shown[1].text == "two")

    // The rows the new terminal kept can't identify which of two identical
    // occurrences in the old one a person selected.
    viewport = Viewport()
    viewport.display(replayScreen(["a", "repeat", "b", "a", "repeat", "b", "live"]))
    viewport.scroll(by: -(viewport.historyCount - 1))
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    viewport.replace(replayScreen(["a", "repeat", "b", "live"]))
    #expect(viewport.selection == nil)
}

@Test func replacingReplayRequiresExactBytesBetweenUniqueSelectionEndpoints() {
    var viewport = Viewport()
    viewport.display(replayScreen(["head", "cafe\u{301}", "tail"]))
    viewport.selection = .init(anchor: .init(row: 0, column: 0), head: .init(row: 2, column: 3))
    viewport.replace(replayScreen(["head", "café", "tail"]))
    #expect(viewport.offset == 0)
    #expect(viewport.selection == nil)
}

@Test func adoptingNewShellKeepsRepeatedScreenRowsAndDropsUnusedSelection() {
    let size = Terminal.Size(columns: 12, rows: 10)
    var terminal = Terminal(size: size)
    _ = terminal.write("one\r\nsame\r\nend\r\none\r\nsame\r\nend".utf8)
    var selected = Viewport()
    selected.display(terminal.snapshot())
    selected.selection = .init(anchor: .init(row: 4, column: 0), head: .init(row: 4, column: 3))
    var padding = selected
    padding.selection = .init(anchor: .init(row: 9, column: 0), head: .init(row: 9, column: 1))
    terminal.startNewShell(at: size)
    let screen = terminal.snapshot()
    selected.replace(screen, as: .newShell)
    padding.replace(screen, as: .newShell)
    selected.scroll(by: -selected.historyCount)
    #expect(selected.selection == .init(anchor: .init(row: 4, column: 0), head: .init(row: 4, column: 3)))
    #expect(padding.selection == nil)
}

@Test func anotherTerminalsURLsAreFoundAfreshAndNumberedPastHeldOnes() throws {
    func replayed(_ text: String) -> Terminal {
        var original = Terminal(size: .init(columns: 32, rows: 2))
        _ = original.write(text.utf8)
        var resumed = Terminal(size: original.size)
        _ = resumed.write(original.replay())
        return resumed.snapshot()
    }
    let (old, plain, new) = (replayed("https://old.example.com/a"), replayed("completely harmless plain text"),
                             replayed("https://new.example.com/b"))
    // Each replay writes its first row once, so all three rows carry the same generation.
    #expect(Set([old, plain, new].map { $0.rows[0].generation }).count == 1)
    var viewport = Viewport()
    viewport.display(old)
    let held = try #require(viewport.foundLinks.first)
    #expect(held.link.uri == "https://old.example.com/a")

    viewport.replace(plain)
    #expect(viewport.foundLinks.isEmpty)
    viewport.replace(new)
    let renewed = viewport.foundLinks
    #expect(renewed.map(\.link.uri) == ["https://new.example.com/b"])
    viewport.reset()
    viewport.display(old)
    // A link held by its number never names one found later.
    let numbers = ([held] + renewed + viewport.foundLinks).map(\.number)
    #expect(numbers.count == 3 && Set(numbers).count == 3)
}

// MARK: Scrolling

/// A 40-row canvas of 10 px rows. The keyboard covers 19 of them, so a grid of 21 fits above it.
private let keyboard = 190

/// Cells 10 px square, from the canvas's top-left corner.
private let cells = GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0), advance: 10, ascent: 8,
                                xHeight: 5, ascender: 7)

/// An iPhone's viewport onto `terminal`, whose grid fits above `inset` unless `height` says otherwise.
private func phone(_ terminal: Terminal, inset: Int = keyboard, height: Int? = nil) -> Viewport {
    var viewport = Viewport(lifts: true)
    viewport.layout(height: height ?? terminal.size.rows * 10 + inset, metrics: cells, inset: inset)
    viewport.display(terminal.snapshot())
    return viewport
}

private extension Viewport {
    /// The keyboard rises, hides or changes height over the same canvas.
    mutating func cover(_ inset: Int) { layout(height: height, metrics: metrics!, inset: inset) }

    /// The program answers the resize: the terminal takes the grid that fits above the inset, with `columns` when a
    /// turn changes them, and the view shows it.
    mutating func answer(_ terminal: inout Terminal, columns: Int? = nil) {
        terminal.resize(to: .init(columns: columns ?? terminal.size.columns, rows: max(1, (height - inset) / rowHeight)))
        display(terminal.snapshot())
    }

    /// The lines above the inset, from the canvas's top: the rows the view draws at the offset, raised by the lift.
    var canvasLines: [String] {
        guard let terminal else { return [] }
        let rows = max(1, (height - inset) / rowHeight), first = rowsOnCanvas.lowerBound
        return (first..<(first + rows)).map { $0 < terminal.rowCount ? terminal.row(atAbsoluteIndex: $0).text : "" }
    }
}

private func shell(rows: Int = 21, lines: Int = 60) -> Terminal {
    var terminal = Terminal(size: .init(columns: 20, rows: rows))
    for i in 0..<lines { _ = terminal.write("row \(i)\r\n".utf8) }
    _ = terminal.write("$ ".utf8)
    return terminal
}

/// A coding agent's page: its conversation, an input box holding the cursor, a footer and a model line.
private func agent(rows: Int = 21, mouse: Bool = false) -> Terminal {
    var terminal = Terminal(size: .init(columns: 20, rows: rows))
    _ = terminal.write("\u{1b}[?1049h\(mouse ? "\u{1b}[?1000h" : "")".utf8)
    for row in 0..<rows - 3 { _ = terminal.write("\u{1b}[\(row + 1);1Hturn \(row)".utf8) }
    _ = terminal.write("\u{1b}[\(rows - 1);1Hfooter\u{1b}[\(rows);1Hmodel\u{1b}[\(rows - 2);1H> ".utf8)
    return terminal
}

@Test func latestShowsTheWholeScreenAboveTheKeyboard() {
    let viewport = phone(shell())
    #expect(viewport.isAtLatest && viewport.position == 400)
    // History fills the canvas under the keyboard, so the frame rests 19 rows up and the lift raises them away.
    #expect(viewport.offset == 19 && viewport.lift == keyboard)
    #expect(viewport.canvasLines == (40..<60).map { "row \($0)" } + ["$ "])

    let page = phone(agent())
    #expect(page.isAtLatest && page.position == 0 && page.lift == 0)
    #expect(page.canvasLines.first == "turn 0" && page.canvasLines.suffix(3) == ["> ", "footer", "model"])
}

@Test func aMovingCursorOrACompletionListAtTheLatestMovesNothing() {
    var terminal = Terminal(size: .init(columns: 20, rows: 21))
    _ = terminal.write("\u{1b}[?1049h\u{1b}[?25l".utf8)
    for row in 0..<21 { _ = terminal.write("\u{1b}[\(row + 1);1Hcpu \(row)".utf8) }
    var viewport = phone(terminal)
    for row in [16, 0, 16, 0] {
        _ = terminal.write("\u{1b}[\(row + 1);1H".utf8)
        viewport.display(terminal.snapshot())
        #expect(viewport.position == 0 && viewport.isAtLatest, "Cursor at row \(row)")
    }

    terminal = shell(lines: 10)
    viewport = phone(terminal)
    _ = terminal.write("\r\ncd\r\nls\u{1b}[2A\u{1b}[3G".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 0 && viewport.canvasLines[10...12] == ["$ ", "cd", "ls"])
}

@Test func aShorterGridsWaitKeepsTheCursorsRowAboveTheKeyboardAndTheAnswerMovesNothing() {
    // The prompt on the bottom row, higher up and near the top of the whole canvas as the keyboard rises.
    for (lines, top) in [(60, "row 40"), (30, "row 10"), (3, "row 0")] {
        var terminal = shell(rows: 40, lines: lines)
        var viewport = phone(terminal, inset: 0)
        viewport.cover(keyboard)
        #expect(viewport.isAtLatest && viewport.canvasLines.first == top && viewport.canvasLines.contains("$ "), "\(lines) lines")
        let (shown, lift) = (viewport.canvasLines, viewport.lift)
        viewport.answer(&terminal)
        #expect(viewport.isAtLatest && viewport.canvasLines == shown, "\(lines) lines")
        if lines == 60 { #expect(viewport.lift == lift, "A cursor on the bottom row leaves the lift as it was.") }
    }
}

@Test func aShorterGridsWaitFollowsTheCursorOnAFullScreenPage() {
    // Vim on the whole canvas as the keyboard rises.
    var terminal = Terminal(size: .init(columns: 20, rows: 40))
    _ = terminal.write("\u{1b}[?1049h".utf8)
    for row in 0..<39 { _ = terminal.write("\u{1b}[\(row + 1);1Hline \(row)".utf8) }
    _ = terminal.write("\u{1b}[40;1Hfile\u{1b}[H".utf8)
    var viewport = phone(terminal, inset: 0)
    viewport.cover(keyboard)
    // The shorter grid keeps the top rows while they hold the cursor, and otherwise the rows that end at its row.
    for (row, position) in [(0, 0), (20, 0), (25, 50), (3, 0), (25, 50)] {
        _ = terminal.write("\u{1b}[\(row + 1);1H".utf8)
        viewport.display(terminal.snapshot())
        #expect(viewport.position == position && viewport.isAtLatest, "Cursor at row \(row)")
        #expect(viewport.canvasLines.first == "line \(position / 10)", "Cursor at row \(row)")
    }
    let shown = viewport.canvasLines
    viewport.answer(&terminal)
    #expect(viewport.canvasLines == shown && viewport.position == 0 && viewport.lift == 0)
}

@Test func aTallerGridsWaitShowsTheHistoryItPullsBackAndTheAnswerMovesNothing() {
    // The prompt on the bottom row with history enough to fill the canvas and without, then higher up, as the
    // keyboard hides.
    for (lines, rowsUp, top, lift) in [(60, 0, "row 21", 0), (25, 0, "row 0", 0), (60, 4, "row 40", keyboard)] {
        var terminal = shell(lines: lines)
        if rowsUp > 0 { _ = terminal.write("\u{1b}[\(rowsUp)A".utf8) }
        var viewport = phone(terminal)
        viewport.cover(0)
        #expect(viewport.isAtLatest && viewport.lift == lift && viewport.canvasLines.first == top, "\(lines) lines")
        let shown = viewport.canvasLines
        viewport.answer(&terminal)
        #expect(viewport.isAtLatest && viewport.canvasLines == shown, "\(lines) lines")
    }
}

@Test func aTallerGridsWaitAddsBlankRowsBelowAFullScreenPage() {
    // less starts with the keyboard up and scrolls 5 rows off its page, which a taller grid can't pull back.
    var terminal = shell()
    _ = terminal.write("\u{1b}[?1049h\u{1b}[H".utf8)
    _ = terminal.write((0..<26).map { "page \($0)" }.joined(separator: "\r\n").utf8)
    var viewport = phone(terminal)
    viewport.cover(0)
    #expect(viewport.isAtLatest && viewport.lift == 0)
    #expect(viewport.canvasLines == (5..<26).map { "page \($0)" } + Array(repeating: "", count: 19))
    let shown = viewport.canvasLines
    viewport.answer(&terminal)
    #expect(viewport.isAtLatest && viewport.position == 0 && viewport.canvasLines == shown)
}

@Test func onMacAWaitShowsTheOldGridFromTheLatestWithoutALift() {
    // The window grows, and the rows of history the taller grid pulls back show above the screen.
    var terminal = shell()
    var viewport = Viewport()
    viewport.layout(height: 400, metrics: cells, inset: 0)
    viewport.display(terminal.snapshot())
    #expect(viewport.isAtLatest && viewport.offset == 19 && viewport.canvasLines.first == "row 21")
    let shown = viewport.canvasLines
    viewport.answer(&terminal)
    #expect(viewport.offset == 0 && viewport.canvasLines == shown)

    // The window shrinks, and the old grid shows from its top until the answer.
    viewport.layout(height: 210, metrics: cells, inset: 0)
    #expect(viewport.isAtLatest && viewport.offset == 0 && viewport.lift == 0 && viewport.canvasLines.first == "row 21")
    viewport.answer(&terminal)
    #expect(viewport.isAtLatest && viewport.canvasLines.first == "row 40")
}

@Test func onMacAShorterGridsWaitKeepsTheScreensTopRowUnderThePointer() {
    // The window shrinks under a shell with its cursor on the bottom row, and the latest moves past the screen's top
    // while the old grid still shows from it.
    var terminal = Terminal(size: .init(columns: 20, rows: 6))
    _ = terminal.write("see \u{1b}]8;;https://b.io\u{7}the docs\u{1b}]8;;\u{7}\r\n\n\n\n\n$ ".utf8)
    var viewport = Viewport()
    viewport.layout(height: 60, metrics: cells, inset: 0)
    viewport.display(terminal.snapshot())
    viewport.layout(height: 30, metrics: cells, inset: 0)
    #expect(viewport.isAtLatest && viewport.position == 30 && viewport.top == 0)
    #expect(viewport.cell(at: at(0, 1)) == .init(row: 0, column: 1))
    #expect(viewport.link(at: at(0, 5))?.link.uri == "https://b.io")
    _ = viewport.press(3, at(0, 1))
    #expect(selectedText(viewport) == "see the docs")
}

@Test func aClearedScreenRestsAtItsTopAndClearedHistoryTakesThePlaceWithIt() {
    var terminal = shell()
    var viewport = phone(terminal)
    _ = terminal.write("\u{1b}[H\u{1b}[2J$ ".utf8)
    viewport.display(terminal.snapshot())
    let screenTop = viewport.historyCount * 10
    #expect(viewport.position == screenTop && viewport.isAtLatest && viewport.canvasLines.first == "$ ")
    viewport.scroll(by: 50)
    #expect(viewport.position == screenTop)
    viewport.scroll(by: -50)
    #expect(viewport.position == screenTop - 50 && !viewport.isAtLatest)

    _ = terminal.write("\u{1b}[3J".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 0 && viewport.isAtLatest)
}

@Test func outputHoldsTheLineUnderAScrollAndAShortPullSettlesAtTheLatest() {
    var terminal = shell(rows: 10, lines: 30)
    var viewport = phone(terminal, inset: 0)
    #expect(viewport.position == 210)
    viewport.beginScroll()
    viewport.scroll(to: 150)
    for i in 30..<33 { _ = terminal.write("\r\nrow \(i)".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.position == 150 && viewport.canvasLines.first == "row 15")
    viewport.endScroll()
    #expect(viewport.position == 150 && !viewport.isAtLatest)

    viewport.beginScroll()
    viewport.scroll(to: 236)
    #expect(viewport.resting(at: 236) == 240 && viewport.resting(at: 234) == 234)
    viewport.endScroll()
    #expect(viewport.position == 240 && viewport.isAtLatest)
}

@Test func aScrollInAFullScreenProgramPassesAtOnce() {
    var viewport = phone(agent(mouse: true))
    viewport.beginScroll(offering: -25)
    #expect(viewport.passes)
    #expect(viewport.pass(-25) == -2)
    #expect(viewport.pass(-7) == -1)
    #expect(viewport.pass(4) == 0, "A turn back drops what the other way left over.")
    #expect(viewport.pass(8) == 1)
    viewport.endScroll()
    #expect(viewport.position == 0 && viewport.isAtLatest)
}

@Test func aScrollThatBeginsJustInsideHistoryScrollsHistoryWhileTheProgramTakesScrolling() {
    var terminal = shell()
    _ = terminal.write("\u{1b}[?1000h".utf8)
    var viewport = phone(terminal)
    let latest = viewport.position
    viewport.scroll(by: -7)
    viewport.beginScroll(offering: -10)
    #expect(!viewport.passes)
    viewport.scroll(to: latest - 17)
    viewport.endScroll()
    #expect(viewport.position == latest - 17 && !viewport.isAtLatest)
}

@Test func aTurnThatChangesTheHeightAndTheInsetTogetherHoldsAPlaceOrKeepsTheCursorsRowInView() {
    var terminal = shell()
    var viewport = phone(terminal)
    viewport.scroll(by: -50)
    #expect(viewport.canvasLines.first == "row 35" && !viewport.isAtLatest)
    viewport.beginHold()
    viewport.layout(height: 200, metrics: cells, inset: 120)
    #expect(viewport.canvasLines.first == "row 35" && !viewport.isAtLatest)
    viewport.endHold()
    viewport.layout(height: 400, metrics: cells, inset: keyboard)
    #expect(viewport.canvasLines.first == "row 35" && !viewport.isAtLatest)

    viewport.scrollToLatest()
    viewport.layout(height: 200, metrics: cells, inset: 120)
    #expect(viewport.isAtLatest && viewport.canvasLines == (53..<60).map { "row \($0)" } + ["$ "])
    let shown = viewport.canvasLines
    viewport.answer(&terminal)
    #expect(viewport.isAtLatest && viewport.canvasLines == shown)
}

@Test func aTurnDrawsTheRowsItsNewCanvasShowsPastTheHeldGridUntilItEnds() {
    // A phone turns from landscape's 20 rows to portrait's 40 with the prompt on the bottom row.
    var terminal = shell(rows: 20)
    var viewport = phone(terminal, inset: 0)
    viewport.beginHold()
    viewport.layout(height: 400, metrics: cells, inset: 0)
    // The wait pulls 20 rows of history above the held grid's top, and the 20 the canvas shows past its bottom draw
    // around it.
    #expect(viewport.isAtLatest && viewport.lift == 0 && viewport.rowsAround == 20)
    // They only grow while the turn lasts, so a canvas that swings back keeps them.
    viewport.layout(height: 200, metrics: cells, inset: 0)
    #expect(viewport.rowsAround == 20)
    viewport.endHold()
    #expect(viewport.rowsAround == 0)
    viewport.layout(height: 400, metrics: cells, inset: 0)
    #expect(viewport.rowsAround == 0, "Without a turn the frame fits the canvas")

    // A shorter grid's wait lifts the held grid by the rows it sends to history, so the held grid fills the canvas.
    terminal = shell(rows: 40)
    viewport = phone(terminal, inset: 0)
    viewport.beginHold()
    viewport.layout(height: 200, metrics: cells, inset: 0)
    #expect(viewport.lift == 200 && viewport.rowsAround == 0)

    // With the keyboard up after the turn, output during it adds history the rows at rest rest on, which raises the
    // lift and the rows the canvas shows past the held grid.
    terminal = shell(rows: 20, lines: 19)
    viewport = phone(terminal, inset: 0)
    viewport.beginHold()
    viewport.layout(height: 400, metrics: cells, inset: 150)
    #expect(viewport.historyCount == 0 && viewport.lift == 0 && viewport.rowsAround == 20)
    for i in 0..<10 { _ = terminal.write("\r\nmore \(i)".utf8) }
    viewport.display(terminal.snapshot())
    #expect(viewport.historyCount == 10 && viewport.lift == 50 && viewport.rowsAround == 25)
}

@Test func aGrowingTurnHoldsThePromptWhereTheTallerGridPullsIt() {
    var previousShell = shell(rows: 20)
    previousShell.startNewShell(at: previousShell.size)
    _ = previousShell.write(((0..<22).map { "fresh \($0)" } + ["new$ "]).joined(separator: "\r\n").utf8)
    // A little history all comes back, plenty of it fills the taller grid, and a new shell pulls back only its own.
    for (name, from) in [("19 lines", shell(rows: 20, lines: 19)), ("60 lines", shell(rows: 20)),
                         ("a new shell", previousShell)] {
        var terminal = from
        var viewport = Viewport(lifts: true)
        viewport.layout(height: 200, metrics: cells, inset: 0)
        viewport.replace(terminal.snapshot(), as: .newShell)
        viewport.beginHold()
        viewport.layout(height: 400, metrics: cells, inset: 0)
        let shown = viewport.canvasLines
        #expect(viewport.isAtLatest && shown.contains(terminal.snapshot().rows[19].text), "\(name)")
        viewport.answer(&terminal, columns: 30)
        viewport.endHold()
        #expect(viewport.isAtLatest && viewport.canvasLines == shown, "\(name)")
    }
}

@Test func aShrinkingTurnKeepsTheCursorsRowAtTheCanvasBottomAndAKeyboardUpTurnAboveTheKeyboard() {
    // Portrait's 40 rows turn to landscape's 20 with the keyboard down, and with the keyboard up, landscape's 12 rows
    // turn to portrait's 25 and back.
    for (rows, before, after) in [(40, (400, 0), (200, 0)), (12, (200, 80), (400, 150)), (25, (400, 150), (200, 80))] {
        var terminal = shell(rows: rows)
        var viewport = phone(terminal, inset: before.1, height: before.0)
        viewport.beginHold()
        viewport.layout(height: after.0, metrics: cells, inset: after.1)
        let shown = viewport.canvasLines
        #expect(viewport.isAtLatest && shown.last == "$ ", "\(rows) rows")
        viewport.answer(&terminal, columns: 30)
        viewport.endHold()
        #expect(viewport.isAtLatest && viewport.canvasLines == shown, "\(rows) rows")
    }
}

@Test func aKeyboardTallerThanTheCanvasLeavesTheCursorsRowInView() {
    var terminal = shell()
    var viewport = phone(terminal, inset: 500, height: 400)
    #expect(viewport.isAtLatest && viewport.canvasLines == ["$ "])
    viewport.answer(&terminal)
    #expect(terminal.size.rows == 1 && viewport.isAtLatest && viewport.canvasLines == ["$ "])
}

@Test func aPassGoesQuietWhenTheProgramStopsTakingScrollingAndAScrollFromHistoryStaysOnTheView() {
    var terminal = shell(rows: 10, lines: 30)
    _ = terminal.write("\u{1b}[?1000h".utf8)
    var viewport = phone(terminal, inset: 0)
    viewport.beginScroll(offering: 30)
    #expect(viewport.passes && viewport.pass(30) == 3)
    _ = terminal.write("\u{1b}[?1000l".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.pass(30) == 0)
    viewport.endScroll()

    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -120)
    #expect(viewport.scroll(by: 40, offeringToProgram: true) == 0)
    #expect(viewport.position == 130)
}

@Test func aScreenSwitchEndsTheScrollAndGoesToTheLatestFromTheNewScreensTop() {
    var terminal = shell()
    var viewport = phone(terminal)
    viewport.beginScroll()
    viewport.scroll(to: 50)
    _ = terminal.write("\u{1b}[?1049h\u{1b}[H".utf8)
    for row in 0..<18 { _ = terminal.write("\u{1b}[\(row + 1);1Hturn \(row)".utf8) }
    _ = terminal.write("\u{1b}[20;1Hfooter\u{1b}[19;1H> ".utf8)
    viewport.display(terminal.snapshot())
    #expect(!viewport.isScrolling && viewport.position == 0 && viewport.canvasLines.first == "turn 0")
    _ = terminal.write("\u{1b}[?1049l".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.lift == keyboard && viewport.isAtLatest)
}

@Test func aScrollEndsOnce() {
    var viewport = phone(shell())
    viewport.beginScroll()
    viewport.scroll(to: 100)
    viewport.endScroll()
    viewport.endScroll()
    #expect(viewport.position == 100 && !viewport.isAtLatest)
    viewport.beginScroll()
    viewport.scrollToLatest()
    #expect(!viewport.isScrolling && viewport.isAtLatest)
    viewport.endScroll()
    #expect(viewport.isAtLatest)
}

@Test func hidingTheKeyboardHoldsAPlaceInHistoryAndBringsOneNearTheScreenToTheLatest() {
    var viewport = phone(shell())
    viewport.scroll(by: -140)
    #expect(viewport.position == 260 && !viewport.isAtLatest)
    viewport.cover(0)
    // The taller grid's latest pulls 19 rows of history back, past the place.
    #expect(viewport.position == 210 && viewport.isAtLatest)

    viewport.cover(keyboard)
    viewport.scroll(by: -300)
    viewport.cover(0)
    #expect(viewport.position == 100 && !viewport.isAtLatest)
}

@Test func aResizeThatEditsTheTopLineHoldsThePlaceNearIt() {
    var old = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<24 { _ = old.write("Line \(i)\r\n".utf8) }
    var viewport = Viewport()
    viewport.display(old.snapshot())
    viewport.scroll(by: -2)
    #expect(viewport.canvasLines.first == "Line 19")

    var next = Terminal(size: .init(columns: 20, rows: 5))
    for i in 0..<24 { _ = next.write("\(i == 19 ? "Changed 19" : "Line \(i)")\r\n".utf8) }
    viewport.display(next.snapshot())
    // The edited line is gone, so the view rests on the nearest line that remains, not history's oldest.
    #expect(viewport.canvasLines.first == "Line 20")
}

// MARK: Pointer

/// A Mac's viewport onto `terminal` at the latest, with every row on the canvas.
private func mac(_ terminal: Terminal) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, metrics: cells, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

/// The middle of the cell at a row and column on the canvas.
private func at(_ row: Int, _ column: Int) -> (x: Double, y: Double) { (Double(column * 10 + 5), Double(row * 10 + 5)) }

/// The edge before the cell at a row and column on the canvas, halfway down the row.
private func before(_ row: Int, _ column: Int) -> (x: Double, y: Double) { (Double(column * 10), Double(row * 10 + 5)) }

/// What an outcome asks the host to do, as a test names it.
private func named(_ outcome: Viewport.PointerOutcome) -> String {
    switch outcome {
    case .none: "none"
    case .report: "report"
    case .select: "select"
    case .menu: "menu"
    case .open(_, let link): "open \(link.uri)"
    case .click: "click"
    case .arrows(let key, let count): "\(key) \(count)"
    }
}

/// The bytes a reported outcome sends the program.
private func sent(_ outcome: Viewport.PointerOutcome, to terminal: Terminal) -> String? {
    guard case .report(let pointer) = outcome else { return nil }
    return String(decoding: terminal.encode(.pointer(pointer)), as: UTF8.self)
}

private extension Viewport {
    mutating func press(_ clicks: Int = 1, _ point: (x: Double, y: Double), modifiers: Terminal.Input.Modifiers = [],
                        button: Terminal.Input.Pointer.Button = .left, linkModifier: Bool = false) -> PointerOutcome {
        press(button, clicks: clicks, modifiers: modifiers, linkModifier: linkModifier, at: point)
    }

    mutating func drag(_ point: (x: Double, y: Double), button: Terminal.Input.Pointer.Button = .left,
                       modifiers: Terminal.Input.Modifiers = []) -> PointerOutcome {
        drag(button, modifiers: modifiers, at: point)
    }

    mutating func release(_ point: (x: Double, y: Double), button: Terminal.Input.Pointer.Button = .left,
                          modifiers: Terminal.Input.Modifiers = [], linkModifier: Bool = false,
                          cancelled: Bool = false) -> PointerOutcome {
        release(button, modifiers: modifiers, linkModifier: linkModifier, at: point, cancelled: cancelled)
    }
}

@Test func aPointFindsTheCellUnderItAndTheNearestOneBesideOrBelowTheGrid() {
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    _ = terminal.write("\u{1b}]8;;https://a.io\u{7}ab\u{1b}]8;;\u{7}".utf8)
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
    var terminal = Terminal(size: .init(columns: 30, rows: 8))
    for i in 0..<16 { _ = terminal.write("row \(i)\r\n".utf8) }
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
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    _ = terminal.write("alpha beta gamma\r\ndelta epsilon".utf8)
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
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    _ = terminal.write("alpha beta gamma\r\ndelta epsilon".utf8)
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

    _ = viewport.press(1, at(0, 0))
    #expect(viewport.selection == nil)
    _ = viewport.press(1, at(1, 4), modifiers: .shift)
    #expect(viewport.selection == nil)
}

@Test func aSecondaryPressThatSelectsAWordForItsMenuLeavesNoPressToDrag() {
    var terminal = Terminal(size: .init(columns: 20, rows: 2))
    _ = terminal.write("alpha beta gamma".utf8)
    var viewport = mac(terminal)
    #expect(named(viewport.press(1, at(0, 7), button: .right)) == "menu")
    viewport.selectWord(at: at(0, 7))
    #expect(named(viewport.drag(at(0, 13))) == "none" && selectedText(viewport) == "beta")
}

@Test func aDragStaysOnItsTextAsOutputMovesItAndEndsWhenHistoryDropsIt() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<5 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = mac(terminal)
    _ = viewport.press(1, before(0, 0))
    #expect(viewport.terminal?.row(atAbsoluteIndex: viewport.top).text == "row 2")
    _ = terminal.write("row 5\r\nrow 6\r\n".utf8)
    viewport.display(terminal.snapshot())
    _ = viewport.drag(at(2, 4))
    #expect(selectedText(viewport) == "row 2\nrow 3\nrow 4\nrow 5\nrow 6")

    // A double click's word stays whole as output moves it.
    _ = viewport.press(2, at(0, 0))
    #expect(selectedText(viewport) == "row")
    _ = terminal.write("row 7\r\n".utf8)
    viewport.display(terminal.snapshot())
    _ = viewport.drag(at(2, 4))
    #expect(selectedText(viewport) == "row 4\nrow 5\nrow 6\nrow 7")

    // At the oldest line, history drops the pressed row's neighbor above, then the row itself.
    for i in 7..<terminal.history.limit + 10 { _ = terminal.write("row \(i)\r\n".utf8) }
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -viewport.position)
    #expect(viewport.top == 0)
    let first = viewport.terminal?.row(atAbsoluteIndex: viewport.top + 1).text
    _ = viewport.press(1, before(1, 0))
    _ = terminal.write("next\r\n".utf8)
    viewport.display(terminal.snapshot())
    _ = viewport.drag(at(3, 2))
    #expect(selectedText(viewport)?.hasPrefix(first ?? "?") == true)
    _ = terminal.write("next\r\n".utf8)
    viewport.display(terminal.snapshot())
    #expect(named(viewport.drag(at(3, 3))) == "none")
}

@Test func aDragEndsWhenTheGridOrTheScreenChanges() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("one two\r\nthree".utf8)
    var viewport = mac(terminal)
    _ = viewport.press(1, at(0, 0))
    terminal.resize(to: .init(columns: 20, rows: 3))
    viewport.display(terminal.snapshot())
    #expect(named(viewport.drag(at(1, 2))) == "none")

    _ = viewport.press(1, at(0, 0))
    _ = terminal.write("\u{1b}[?1049h".utf8)
    viewport.display(terminal.snapshot())
    #expect(named(viewport.drag(at(1, 2))) == "none")
}

@Test func aResetEndsTheSelectionTheDragAndTheLinkItHeld() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<10 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = mac(terminal)
    _ = viewport.press(1, at(0, 0))
    _ = viewport.drag(at(1, 2))
    _ = terminal.write("\u{1b}cone\r\ntwo\r\nthree\r\nfour".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.selection == nil)
    #expect(named(viewport.drag(at(1, 2))) == "none" && viewport.selection == nil)

    // The new screen's first link takes the number of the link the press holds.
    _ = terminal.write("\u{1b}c\u{1b}]8;;https://old.example\u{7}old\u{1b}]8;;\u{7}".utf8)
    viewport.display(terminal.snapshot())
    let number = viewport.terminal!.rows[0][0].style.link
    _ = viewport.press(1, at(0, 1), linkModifier: true)
    _ = terminal.write("\u{1b}c\u{1b}]8;;https://new.example\u{7}new\u{1b}]8;;\u{7}".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.terminal!.rows[0][0].style.link == number)
    #expect(viewport.engagedLink == nil)
    #expect(named(viewport.release(at(0, 1), linkModifier: true)) == "none")
}

@Test func aLinkPressedWithTheLinkModifierOpensOnlyWhereItCameUpOnceAndUncancelled() {
    var terminal = Terminal(size: .init(columns: 20, rows: 2))
    _ = terminal.write("\u{1b}]8;;https://b.io\u{7}docs\u{1b}]8;;\u{7} more".utf8)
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
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    viewport.display(terminal.snapshot())
    #expect(named(viewport.press(1, at(0, 1), linkModifier: true)) == "none")
    #expect(named(viewport.release(at(0, 1), linkModifier: true)) == "open https://b.io")
    #expect(selectedText(viewport) == "docs")
    #expect(named(viewport.press(1, at(0, 6), linkModifier: true)) == "report")
}

@Test func aClickIsOnePlainPressAndReleaseThatDidntMoveOrGetCancelled() {
    let terminal = Terminal(size: .init(columns: 20, rows: 2))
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
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    _ = terminal.write("alpha beta\r\nab翼cd".utf8)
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
    #expect(selectedText(viewport) == "ab翼")
}

@Test func blankCellsPastARowsTextAreItsEnd() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("alpha beta\r\nab\r\n\r\ngamma".utf8)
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
    var terminal = Terminal(size: .init(columns: 30, rows: 10))
    for i in 0..<12 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = mac(terminal)
    #expect(named(viewport.press(1, at(2, 3))) == "select")
    _ = viewport.release(at(2, 3))
    _ = terminal.write("\u{1b}[?1000;1002;1003;1006h".utf8)
    viewport.display(terminal.snapshot())
    #expect(sent(viewport.hover(modifiers: [], at: at(2, 3)), to: terminal) == "\u{1b}[<35;4;3M")
    #expect(named(viewport.hover(modifiers: [], at: (38, 28))) == "none")
    #expect(named(viewport.press(1, at(2, 3), modifiers: .shift)) == "select")
    _ = viewport.release(at(2, 3), modifiers: .shift)
    #expect(sent(viewport.press(1, at(1, 4)), to: terminal) == "\u{1b}[<0;5;2M")
    #expect(sent(viewport.drag(at(1, 5), modifiers: .shift), to: terminal) == "\u{1b}[<36;6;2M")
    #expect(named(viewport.hover(modifiers: [], at: at(1, 6))) == "none")
    #expect(sent(viewport.release(at(1, 5), modifiers: .shift), to: terminal) == "\u{1b}[<4;6;2m")
    #expect(sent(viewport.hover(modifiers: [], at: at(1, 6)), to: terminal) == "\u{1b}[<35;7;2M")

    // History isn't the program's, so a button it holds goes quiet there.
    #expect(sent(viewport.press(1, at(2, 3)), to: terminal) == "\u{1b}[<0;4;3M")
    viewport.scroll(by: -10)
    #expect(!viewport.reportsPointer && named(viewport.drag(at(1, 5))) == "none")
    #expect(named(viewport.release(at(1, 5))) == "none")
    #expect(named(viewport.press(1, at(2, 3))) == "select")
    viewport.scrollToLatest()
    viewport.programListens = false
    #expect(named(viewport.press(1, at(2, 3))) == "select")
}

@Test func aButtonTheProgramHeardPressedAlwaysComesUp() {
    var terminal = Terminal(size: .init(columns: 30, rows: 10))
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    var viewport = mac(terminal)
    #expect(sent(viewport.press(1, at(2, 3)), to: terminal) == "\u{1b}[<0;4;3M")
    #expect(sent(viewport.release(at(2, 3), cancelled: true), to: terminal) == "\u{1b}[<0;4;3m")
    _ = viewport.press(1, at(2, 3), button: .right)
    #expect(sent(viewport.release(at(2, 3), button: .right, modifiers: .shift), to: terminal) == "\u{1b}[<6;4;3m")
    // Each button comes up on its own, so the left one stays down while the right one comes up.
    _ = viewport.press(1, at(2, 3))
    _ = viewport.press(1, at(2, 3), button: .right)
    _ = viewport.release(at(2, 3), button: .right)
    #expect(sent(viewport.release(at(2, 3), modifiers: .shift), to: terminal) == "\u{1b}[<4;4;3m")

    // Once the program tracks the pointer another way, or stops hearing it, it holds no buttons, so Shift keeps the
    // release for the person.
    _ = viewport.press(1, at(2, 3))
    _ = terminal.write("\u{1b}[?1002h".utf8)
    viewport.display(terminal.snapshot())
    #expect(named(viewport.release(at(2, 3), modifiers: .shift)) == "none")
    _ = viewport.press(1, at(2, 3))
    viewport.programListens = false
    viewport.programListens = true
    #expect(named(viewport.release(at(2, 3), modifiers: .shift)) == "none")
}

@Test func aWheelScrollsTheProgramAtThePointUpToSixtyFourRowsAtATime() {
    var terminal = Terminal(size: .init(columns: 30, rows: 10))
    var viewport = mac(terminal)
    #expect(viewport.wheel(-3, modifiers: [], at: at(2, 3)).isEmpty)
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    viewport.display(terminal.snapshot())
    let up = viewport.wheel(-3, modifiers: [], at: at(2, 3))
    #expect(up.count == 3 && up.allSatisfy { String(decoding: terminal.encode(.pointer($0)), as: UTF8.self) == "\u{1b}[<64;4;3M" })
    #expect(viewport.wheel(100, modifiers: .alt, at: at(2, 3)).count == 64)
    #expect(viewport.wheel(100, modifiers: .alt, at: at(2, 3)).first?.button == .wheelDown)
    #expect(viewport.wheel(3, modifiers: .shift, at: at(2, 3)).isEmpty)
    viewport.programListens = false
    #expect(viewport.wheel(3, modifiers: [], at: at(2, 3)).isEmpty)
}

@Test func aPageScrollsHistoryOrGoesToAProgramThatTakesScrolling() {
    var viewport = phone(shell(), inset: 0, height: 210)
    #expect(viewport.scrollPage(by: 1, offeringToProgram: true).isEmpty)
    #expect(viewport.isAtLatest)
    // A page is the screen's rows less one, so the line at the edge stays in view.
    #expect(viewport.scrollPage(by: -1, offeringToProgram: true).isEmpty)
    #expect(viewport.canvasLines.first == "row 20")
    viewport.scrollPage(by: 1)
    #expect(viewport.isAtLatest)

    // A full-screen program gets each row of the page as a wheel step at the middle of its screen, and the
    // view stays put.
    for mouse in [false, true] {
        var terminal = agent(rows: 6, mouse: mouse)
        if mouse { _ = terminal.write("\u{1b}[?1006h".utf8) }
        var page = phone(terminal, inset: 0)
        let steps = page.scrollPage(by: 1, offeringToProgram: true)
        let sent = steps.map { String(decoding: terminal.encode(.pointer($0)), as: UTF8.self) }
        #expect(sent == Array(repeating: mouse ? "\u{1b}[<65;11;4M" : "\u{1b}[B", count: 5))
        #expect(page.isAtLatest && page.position == 0)
    }
}

@Test func shiftPageScrollsHistoryEvenWhileTheProgramIsntListeningAndInputReturnsToTheLatest() {
    var viewport = mac(shell(rows: 11))
    viewport.programListens = false
    #expect(Viewport.pages(for: .key(.pageUp, modifiers: .shift)) == -1 && Viewport.pages(for: .key(.pageDown, modifiers: .shift)) == 1)
    #expect(Viewport.pages(for: .key(.pageUp, modifiers: [])) == nil)
    viewport.scrollPage(by: -1)
    #expect(viewport.canvasLines.first == "row 40" && !viewport.isAtLatest)
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    viewport.prepareForInput()
    #expect(viewport.isAtLatest && viewport.selection == nil)
}

@Test func inputSaysWhetherGoingToTheLatestChangesWhatShows() {
    var viewport = mac(shell(rows: 11))
    var changes = [viewport.prepareForInput()]
    viewport.scrollPage(by: -1)
    changes.append(viewport.prepareForInput())
    viewport.selection = viewport.terminal?.line(through: viewport.top)
    changes.append(viewport.prepareForInput())
    changes.append(viewport.prepareForInput())
    #expect(changes == [false, true, true, false])
}

// MARK: Long presses, handles and holds

@Test func aLongPressKeepsItsWordAndExtendsByCellEitherWayWhileOutputScrolls() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("one\r\nalpha beta gamma\r\ndelta\r\n".utf8)
    var viewport = mac(terminal)
    let pressed = viewport.pressWord(at: at(1, 7))
    #expect(pressed && selectedText(viewport) == "beta")
    // Output scrolls the word up a row under the finger, and the drag still extends from it.
    _ = terminal.write("epsilon\r\n".utf8)
    viewport.display(terminal.snapshot())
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
    var terminal = Terminal(size: .init(columns: 20, rows: 2))
    _ = terminal.write("alpha beta gamma\r\ndelta epsilon zeta".utf8)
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

// MARK: Past the edges

@Test func aSelectionDraggedPastTheTopOrBottomScrollsHistoryFasterTheFurtherPastAndStopsAtEitherEnd() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<100 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = mac(terminal)
    let latest = viewport.position
    _ = viewport.press(1, at(1, 2))

    // At 60 Hz, each step at the edge owes under a fifth of a row, and history scrolls once a whole row is due, so the
    // view moves clear of the half row by the latest instead of resting back on it.
    _ = viewport.drag((45, -1))
    for step in 0...6 { _ = viewport.scrollSelection(at: Double(step) / 60) }
    #expect(viewport.position == latest - 10)
    _ = viewport.drag(at(3, 4))
    var scrolls = viewport.scrollSelection(at: 0.2)
    #expect(!viewport.scrollsSelection && !scrolls)

    // The first step only marks the time, a step counts at most a twentieth of a second, the part of a row it owes
    // waits for the next, and the selection takes the rows that move under the pointer.
    var distances: [Int] = []
    for (y, time) in [(-10.0, 1.0), (-10, 1.05), (-10, 3), (-20, 3.05), (-30, 3.1)] {
        _ = viewport.drag((42, y))
        let before = viewport.position
        #expect(viewport.scrollsSelection)
        scrolls = viewport.scrollSelection(at: time)
        #expect(scrolls)
        distances.append(viewport.position - before)
        #expect(viewport.selection?.head == .init(row: viewport.top, column: 4))
    }
    #expect(distances == [0, -10, -10, -10, -20])
    var time = 3.1, steps = 0
    while viewport.scrollSelection(at: time), steps < 200 { (time, steps) = (time + 0.05, steps + 1) }
    #expect(viewport.position == 0 && selectedText(viewport)?.hasPrefix("0\nrow 1\n") == true)
    #expect(selectedText(viewport)?.hasSuffix("row 97\nrow") == true)

    _ = viewport.drag((42, 50))
    steps = 0
    while viewport.scrollSelection(at: time), steps < 200 { (time, steps) = (time + 0.05, steps + 1) }
    #expect(viewport.position == latest && selectedText(viewport) == " 98\nrow 99\n")
    _ = viewport.release(at(3, 4))
    #expect(!viewport.scrollsSelection)

    // A program that takes scrolling never hears it.
    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport.display(terminal.snapshot())
    viewport.selection = nil
    _ = viewport.press(1, at(1, 2), modifiers: .shift)
    _ = viewport.drag((45, -10))
    _ = viewport.scrollSelection(at: 0)
    _ = viewport.scrollSelection(at: 0.05)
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
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    for i in 0..<10 { _ = terminal.write("row \(i)\r\n".utf8) }
    var viewport = mac(terminal)
    viewport.selectWord(at: at(1, 1))
    var start = viewport.moveSelectionEnd(movingStart: true, to: (2, -10))
    _ = viewport.scrollSelection(at: 0)
    var scrolls = viewport.scrollSelection(at: 0.05)
    #expect(start && scrolls && selectedText(viewport) == "row 6\nrow 7\nrow")

    // Dragged down past the other end and the rows' bottom, it moves the end, and the start stays where it was.
    start = viewport.moveSelectionEnd(movingStart: true, to: (25, 50))
    scrolls = viewport.scrollSelection(at: 0.1)
    #expect(!start && scrolls)
    #expect(selectedText(viewport) == " 8\nrow 9\n")
    scrolls = viewport.scrollSelection(at: 0.15)
    #expect(!scrolls)
    _ = viewport.moveSelectionEnd(movingStart: false, to: (5, -10))
    viewport.endPress()
    scrolls = viewport.scrollSelection(at: 0.2)
    #expect(!viewport.scrollsSelection && !scrolls)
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
    _ = viewport.scrollSelection(at: 0)
    let scrolls = viewport.scrollSelection(at: 0.05)
    #expect(scrolls && Double(viewport.lift) == lift + 10)
    last = viewport.selection.flatMap { viewport.terminal?.row(atAbsoluteIndex: $0.head.row).text }
    #expect(last == viewport.canvasLines.last)
    var time = 0.05, steps = 0
    while viewport.scrollSelection(at: time), steps < 200 { (time, steps) = (time + 0.05, steps + 1) }
    lift = Double(viewport.lift)
    last = viewport.selection.flatMap { viewport.terminal?.row(atAbsoluteIndex: $0.head.row).text }
    #expect(viewport.isAtLatest && lift == 190)
    #expect(last == viewport.canvasLines.last && last?.hasPrefix("$") == true)
}

@Test func theSelectionsEdgesTakeWideGlyphsWholeAndOnlyShowOnTheCanvas() {
    var terminal = Terminal(size: .init(columns: 6, rows: 3))
    _ = terminal.write("h0\r\nh1\r\ny\r\nab翼cd\r\nz".utf8)
    var viewport = mac(terminal)
    #expect(viewport.top == 2)
    viewport.selection = Selection(anchor: .init(row: 3, column: 3), head: .init(row: 3, column: 3))
    var edges = viewport.selectionEdges()
    #expect(edges.start! == (20, 10, 20) && edges.end! == (40, 10, 20))
    #expect(viewport.bounds(of: viewport.selection!)! == (20, 10, 40, 20))
    #expect(viewport.isSelected(at: at(1, 2)))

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
    var terminal = Terminal(size: .init(columns: 40, rows: 21))
    let named = "\u{1b}]8;;https://x.io/named\u{7}named\u{1b}]8;;\u{7}"
    for i in 0..<60 { _ = terminal.write("\(i) https://x.io/\(i) \(named)\r\n".utf8) }
    _ = terminal.write("$ ".utf8)
    var viewport = phone(terminal)
    #expect(viewport.rowsOnCanvas.lowerBound == viewport.top + 19)
    #expect(viewport.link(in: Viewport.Cell(row: viewport.top + 5, column: 3)) != nil)
    #expect(viewport.visibleLinks().flatMap(\.runs).map(\.row).min() == viewport.top + 19)
    #expect(viewport.cell(at: at(5, 3)) == .init(row: viewport.top + 19, column: 3))
    #expect(viewport.link(at: at(5, 3)) == nil)
}

@Test func aFingerPressesALinkAndAMenuHoldsItsLinkUntilThatMenuCloses() {
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    let files = "\u{1b}]8;;file:///a.txt\u{7}a.txt\u{1b}]8;;\u{7} \u{1b}]8;;file:///b.txt\u{7}b.txt\u{1b}]8;;\u{7}"
    _ = terminal.write(files.utf8)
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

    // A reset takes the menu's link, and its close comes too late to let go of a finger's press on the new screen.
    viewport.holdLink(a, lifted: true)
    _ = terminal.write("\u{1b}c\(files)".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.engagedLink == nil)
    pressed = viewport.pressLink(at: at(0, 1))
    let engaged = viewport.engagedLink
    viewport.releaseLink(a)
    #expect(pressed && engaged?.pressed == true && engaged?.lifted == false && viewport.engagedLink == engaged)
    viewport.endPress()

    // A program that tracks the pointer takes the finger.
    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport.display(terminal.snapshot())
    pressed = viewport.pressLink(at: at(0, 1))
    #expect(!pressed && viewport.engagedLink == nil)
}

@Test func aReplayLetsGoOfTheLinksOfTheTerminalItReplaces() throws {
    func linking(to uri: String) -> Terminal {
        var terminal = Terminal(size: .init(columns: 20, rows: 3))
        _ = terminal.write("\u{1b}]8;;\(uri)\u{7}docs\u{1b}]8;;\u{7}\r\none\r\ntwo\r\nthree\r\n$ ".utf8)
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

@Test func contentThatWouldLowerTheLiftShowsOnlyWhenAsked() {
    var terminal = shell()
    var viewport = phone(terminal)
    _ = terminal.write("ls".utf8)
    var shown = viewport.showIfLiftHolds(terminal.snapshot())
    #expect(shown && viewport.lift == keyboard && viewport.canvasLines.last == "$ ls")
    _ = terminal.write("\u{1b}[?1049h".utf8)
    shown = viewport.showIfLiftHolds(terminal.snapshot()) || viewport.showIfLiftHolds(agent().snapshot(), as: .replay)
    #expect(!shown && viewport.lift == keyboard && viewport.canvasLines.last == "$ ls")
    viewport.display(terminal.snapshot())
    #expect(viewport.lift == 0)
}

// MARK: Commands

private extension Viewport {
    /// ⌘↑, or ⌘↓ unless `older`, with Reduce Motion: a jump to where the command lands. Returns whether it moved.
    @discardableResult
    mutating func jump(older: Bool, barHeight: Int = 0) -> Bool {
        guard let target = landOnCommand(older: older, barHeight: barHeight) else { return false }
        scroll(to: target)
        land()
        return true
    }
}

/// A shell marking its commands as zsh's and bash's integrations do, at 20 × 4. `ls` prints two lines, `false` fails
/// and prints nothing, and `printf hi` leaves the cursor after its output, so the next prompt starts a fresh line.
/// Then `seq 6` prints six lines, and the last prompt waits for the next command. The prompts start on rows 0, 3, 4,
/// 6 and 13.
private func commandSession(historyLimit: Int = 1_000) -> Terminal {
    let a = "\u{1b}]133;A\u{7}", c = "\u{1b}]133;C\u{7}"
    func d(_ status: Int) -> String { "\u{1b}]133;D;\(status)\u{7}" }
    var terminal = Terminal(size: .init(columns: 20, rows: 4), historyLimit: historyLimit)
    _ = terminal.write(("\(a)$ ls\r\n\(c)one\r\ntwo\r\n\(d(0))\(a)$ false\r\n\(c)\(d(1))\(a)$ printf hi\r\n\(c)hi\(d(0))"
        + "\(a)$ seq 6\r\n\(c)1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n\(d(0))\(a)$ ").utf8)
    return terminal
}

/// Cells 10 px square, with 12 px of padding at the left, as on a Mac, where the command bar fits.
private let padded = GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 12), advance: 10, ascent: 8,
                                 xHeight: 5, ascender: 7)

/// A Mac's viewport onto `terminal` with room for the command bar.
private func barred(_ terminal: Terminal) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, metrics: padded, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

@Test func commandsAreStopsAndEachFinishedCommandsOutputSelectsWhole() {
    let terminal = commandSession()
    var viewport = mac(terminal)
    #expect(viewport.canvasLines == ["4", "5", "6", "$ "])

    var stops: [String] = []
    while viewport.jump(older: true) { stops.append(viewport.canvasLines[0]) }
    #expect(stops == ["$ seq 6", "$ printf hi", "$ false", "$ ls"])
    stops = []
    while viewport.jump(older: false) { stops.append(viewport.canvasLines[0]) }
    // The last command is on the screen, which rests at the latest.
    #expect(stops == ["$ false", "$ printf hi", "$ seq 6", "4"] && viewport.isAtLatest)

    func output(at point: (x: Double, y: Double)) -> String? {
        viewport.output(at: point).map { viewport.terminal?.text(in: $0) ?? "" }
    }
    #expect(output(at: at(1, 0)) == "1\n2\n3\n4\n5\n6")
    // The last command hasn't finished.
    #expect(output(at: at(3, 0)) == nil)
    viewport.jump(older: true)
    viewport.jump(older: true)
    #expect(viewport.canvasLines == ["$ printf hi", "hi", "$ seq 6", "1"])
    #expect(output(at: at(1, 5)) == "hi")
    // `false` printed nothing.
    viewport.jump(older: true)
    #expect(output(at: at(0, 0)) == nil)
    viewport.jump(older: true)
    #expect(output(at: at(2, 19)) == "one\ntwo")
    #expect(terminal.row(atAbsoluteIndex: 0).mark == .prompt(failed: false))
    #expect(terminal.row(atAbsoluteIndex: 3).mark == .prompt(failed: true))
}

@Test func theNextCommandPastTheLastIsTheLatest() {
    // A command still printing, read from its prompt, has no prompt below it yet.
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\u{1b}]133;A\u{7}$ seq 9\r\n\u{1b}]133;C\u{7}1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\r\n8\r\n9".utf8)
    var viewport = mac(terminal)
    var moved = viewport.jump(older: true)
    #expect(moved && viewport.canvasLines[0] == "$ seq 9")
    moved = viewport.jump(older: false)
    #expect(moved && viewport.isAtLatest && viewport.canvasLines == ["6", "7", "8", "9"])
    moved = viewport.jump(older: false)
    #expect(!moved)

    // A shell that marks no commands leaves nothing to move between.
    terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("1\r\n2\r\n3\r\n4\r\n5\r\n6".utf8)
    viewport = mac(terminal)
    viewport.scroll(by: -20)
    moved = viewport.jump(older: false)
    #expect(!moved && !viewport.isAtLatest)
}

@Test func eachCommandStartsAndEndsOnceAsItsWriteReports() {
    let a = "\u{1b}]133;A\u{7}", c = "\u{1b}]133;C\u{7}"
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("\(a)$ make\r\n\(c)\(c)building\r\n\u{1b}]133;D;2\u{7}\u{1b}]133;D;0\u{7}\(a)$ ".utf8)
    #expect(terminal.events.commands == [.start, .end(status: 2)])
    _ = terminal.write("quiet".utf8)
    #expect(terminal.events.commands.isEmpty)

    // A build that clears the screen still runs, and ends once, at its exit, in a later write.
    _ = terminal.write("sleep 60\r\n\(c)\u{1b}[H\u{1b}[2J".utf8)
    #expect(terminal.events.commands == [.start])
    _ = terminal.write("\u{1b}]133;D;23\u{7}\(a)$ ls\r\n\(c)".utf8)
    #expect(terminal.events.commands == [.end(status: 23), .start])

    // A prompt ends a command whose D never came, and a D with no number ends one with no status.
    _ = terminal.write("^C\r\n\(a)$ true\r\n\(c)\u{1b}]133;D\u{7}\(a)$ odd\r\n\(c)\u{1b}]133;D;1x\u{7}".utf8)
    #expect(terminal.events.commands == [.end(status: nil), .start, .end(status: nil), .start, .end(status: nil)])
}

@Test func aCommandsEndAndItsPromptReadOneStatus() {
    // Leading zeros don't change a status, one past the largest saturates, and a field that isn't a number is no
    // status, which marks the prompt neither way.
    let statuses: [(field: String, status: Int32?, failed: Bool?)] =
        [("00", 0, false), ("0130", 130, false), ("x", nil, nil), ("99999999999", .max, true)]
    for (field, status, failed) in statuses {
        var terminal = Terminal(size: .init(columns: 20, rows: 4))
        _ = terminal.write("\u{1b}]133;A\u{7}$ run\r\n\u{1b}]133;C\u{7}\u{1b}]133;D;\(field)\u{7}".utf8)
        #expect(terminal.events.commands == [.start, .end(status: status)], "\(field)")
        #expect(terminal.row(atAbsoluteIndex: 0).mark == .prompt(failed: failed), "\(field)")
    }
}

@Test func aPointInTheLeadingPaddingFindsTheFinishedCommandBesideIt() {
    var viewport = barred(commandSession())
    func commands(x: Double = 6) -> [Int?] { (0..<4).map { viewport.command(at: (x, Double($0 * 10 + 5)))?.lowerBound } }
    // At the latest, `seq 6`'s output, then the prompt waiting for the next command, which has no bar to click.
    #expect(commands() == [6, 6, 6, nil])
    // Only the padding finds one.
    #expect(commands(x: 0) == [6, 6, 6, nil] && commands(x: 11.9) == [6, 6, 6, nil])
    #expect(commands(x: 12) == [nil, nil, nil, nil] && commands(x: -1) == [nil, nil, nil, nil])
    // The bar runs the height of the command, so a point beside any of its rows finds it.
    viewport.scroll(by: -70)
    #expect(viewport.canvasLines == ["$ false", "$ printf hi", "hi", "$ seq 6"] && commands() == [3, 4, 4, 6])

    // Padding too narrow for the bar finds none, and neither does a full-screen program.
    var narrow = Viewport()
    narrow.layout(height: 40, metrics: GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 6),
                                                   advance: 10, ascent: 8, xHeight: 5, ascender: 7), inset: 0)
    narrow.display(commandSession().snapshot())
    #expect(narrow.command(at: (3, 5)) == nil)
    var terminal = commandSession()
    _ = terminal.write("\u{1b}[?1049h".utf8)
    viewport.display(terminal.snapshot())
    #expect(commands() == [nil, nil, nil, nil])
}

@Test func aClickOnACommandsBarSelectsItsOutputAndADragSelectsText() {
    var viewport = barred(commandSession())
    viewport.scroll(by: -70)
    func click(_ point: (x: Double, y: Double), modifiers: Terminal.Input.Modifiers = [],
               finger: Bool = false) -> Viewport.PointerOutcome {
        _ = viewport.press(.left, clicks: 1, modifiers: modifiers, linkModifier: false, at: point)
        return viewport.release(.left, modifiers: modifiers, linkModifier: false, at: point, finger: finger)
    }
    // No bar shows under a finger, so its tap there only focuses.
    guard case .click = click((6, 25), finger: true) else { Issue.record("A tap on the bar is a click"); return }
    #expect(viewport.selection == nil)
    // Beside `hi`, which `printf hi` printed.
    guard case .select = click((6, 25)) else { Issue.record("A click on the bar selects"); return }
    #expect(selectedText(viewport) == "hi")
    // `false` printed nothing, so its click selects nothing, and a click with a modifier selects no output.
    guard case .click = click((6, 5)) else { Issue.record("A click that selects nothing is a click"); return }
    #expect(viewport.selection == nil)
    _ = click((6, 25), modifiers: .alt)
    #expect(viewport.selection == nil)
    // A press that drags selects text as it always does, from the first cell beside the bar.
    _ = viewport.press(.left, clicks: 1, modifiers: [], linkModifier: false, at: (6, 15))
    _ = viewport.drag(.left, modifiers: [], at: (95, 25))
    _ = viewport.release(.left, modifiers: [], linkModifier: false, at: (95, 25))
    #expect(selectedText(viewport) == "$ printf hi\nhi")
}

/// zsh at 10 × 3 with one row of history, after `1` to `3`. Its prompt `$ ` ends with B, and `abc界defghij` wraps onto a
/// second row, so it scrolls the screen and history drops a row. The cursor is after `j`.
private func commandLine() -> Terminal {
    var terminal = Terminal(size: .init(columns: 10, rows: 3), historyLimit: 1)
    _ = terminal.write("1\r\n2\r\n3\r\n\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}abc界defghij".utf8)
    return terminal
}

@Test func aClickOnTheCommandLineWalksTheShellsCursorThereByCharacter() {
    var terminal = commandLine()
    #expect(terminal.commandLineStart == .init(row: 2, column: 2) && terminal.history.count == 1)
    var viewport = mac(terminal)
    #expect(viewport.canvasLines == ["3", "$ abc界def", "ghij"])
    func click(_ row: Int, _ column: Int) -> String {
        _ = viewport.press(1, at(row, column))
        return named(viewport.release(at(row, column)))
    }
    // From after `j`, to `b`, to either half of `界`, which is one character, and to `h` on the row the line wraps onto.
    #expect([click(1, 3), click(1, 5), click(1, 6), click(2, 1)] == ["left 10", "left 8", "left 8", "left 3"])
    // The prompt, the row above it and the cursor's own cell aren't on the walk, and past the text is its end.
    #expect([click(1, 1), click(0, 5), click(2, 4), click(2, 8)] == ["click", "click", "click", "click"])
    _ = terminal.write("\u{1b}[2;3H".utf8)
    viewport.display(terminal.snapshot())
    #expect([click(1, 9), click(2, 8)] == ["right 6", "right 11"])

    // A right prompt the shell moved to rather than printed toward isn't part of the text.
    terminal = Terminal(size: .init(columns: 10, rows: 1))
    _ = terminal.write("\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}ab\u{1b}[9Grp\u{1b}[3G".utf8)
    viewport = mac(terminal)
    #expect([click(0, 6), click(0, 9)] == ["right 2", "right 2"])
}

@Test func aClickWalksTheCursorOnlyAtAPromptThatWaitsForAPlainClick() {
    var terminal = commandLine()
    var viewport = mac(terminal)
    func click(_ row: Int, _ column: Int, clicks: Int = 1, modifiers: Terminal.Input.Modifiers = [],
               drag: Bool = false) -> String {
        _ = viewport.press(clicks, at(row, column), modifiers: modifiers)
        if drag { _ = viewport.drag(at(row, column + 1)) }
        return named(viewport.release(at(row, column + (drag ? 1 : 0)), modifiers: modifiers))
    }
    #expect(click(1, 3) == "left 10")
    #expect([click(1, 3, clicks: 2), click(1, 3, modifiers: .alt), click(1, 3, drag: true)] == ["none", "none", "none"])
    // The program tracks the pointer, so it hears the click.
    _ = terminal.write("\u{1b}[?1000h".utf8)
    viewport.display(terminal.snapshot())
    _ = viewport.press(1, at(1, 3))
    #expect(named(viewport.release(at(1, 3))) == "report")
    _ = terminal.write("\u{1b}[?1000l".utf8)
    viewport.display(terminal.snapshot())
    viewport.programListens = false
    #expect(click(1, 3) == "click")
    viewport.programListens = true
    // A continuation line is a new logical line, which the shell's cursor is on.
    var continued = terminal
    _ = continued.write("\r\n> x".utf8)
    viewport.display(continued.snapshot())
    #expect(click(0, 3) == "click")
    // The command runs, and then a full-screen program shows.
    for output in ["\r\n\u{1b}]133;C\u{7}", "\u{1b}]133;C\u{7}\u{1b}]133;B\u{7}", "\u{1b}[?1049h\u{1b}]133;B\u{7}"] {
        var ran = terminal
        _ = ran.write(output.utf8)
        #expect(ran.commandLineStart == nil)
    }
    var full = terminal
    _ = full.write("\u{1b}[?1049h".utf8)
    #expect(full.commandLineStart == nil)
    _ = full.write("\u{1b}[?1049l".utf8)
    #expect(full.commandLineStart == .init(row: 2, column: 2))
    // A new prompt, a resize and a reset forget the command line until the shell marks it again.
    for forget in ["\u{1b}]133;A\u{7}", "\u{1b}c"] {
        var next = terminal
        _ = next.write(forget.utf8)
        #expect(next.commandLineStart == nil)
    }
    terminal.resize(to: .init(columns: 12, rows: 3))
    #expect(terminal.commandLineStart == nil)
}

/// A resumed terminal walks the cursor as the live one does, from a command line that starts at the pending wrap too,
/// and after a prompt that marks only its end, as a bash `PS1` can.
@Test func aResumedTerminalWalksTheShellsCursorAsALiveOneDoes() {
    let a = "\u{1b}]133;A\u{7}", b = "\u{1b}]133;B\u{7}"
    let cases: [(Terminal.Size, String, String)] = [
        (.init(columns: 10, rows: 3), "1\r\n2\r\n3\r\n\(a)$ \(b)abc界defghij", "\u{1b}[2;3H"),
        (.init(columns: 4, rows: 3), "\(a)$ ab\(b)", "cd\u{8}"),
        (.init(columns: 10, rows: 3), "$ \(b)echo hi", "\u{8}"),
    ]
    func walks(_ terminal: Terminal) -> [String] {
        let viewport = mac(terminal)
        return (0..<terminal.size.rows).flatMap { row in
            (0..<terminal.size.columns).map { column in
                viewport.arrows(to: at(row, column)).map { "\($0.key) \($0.count)" } ?? "-"
            }
        }
    }
    for (size, prefix, suffix) in cases {
        var original = Terminal(size: size, historyLimit: 1)
        _ = original.write(prefix.utf8)
        var resumed = Terminal(size: size, historyLimit: 1)
        _ = resumed.write(original.replay())
        _ = original.write(suffix.utf8)
        _ = resumed.write(suffix.utf8)
        #expect(walks(original).contains { $0 != "-" } && walks(resumed) == walks(original))
    }
}

/// fish 4 asks on its prompt's mark to hear a click on its command line, and moves its cursor to the press the click
/// sends, as its recording shows. A resumed terminal sends the same, and a click above the prompt or while a command
/// runs stays the person's.
@Test func aClickOnFishsCommandLineSendsThePressFishMovesItsCursorTo() throws {
    let fixture = try Recording.load(named: "fish-click")
    let click = try #require(fixture.events.firstIndex { $0.name == "Click on world" && !$0.input.isEmpty })
    var live = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
    for event in fixture.events[..<click] { _ = live.write(event.bytes) }
    var resumed = Terminal(size: live.size), running = live
    _ = resumed.write(live.replay())
    _ = running.write("\r\n\u{1b}]133;C\u{7}".utf8)
    func sends(_ terminal: Terminal, _ row: Int, _ column: Int) -> String? {
        var viewport = mac(terminal)
        _ = viewport.press(1, at(row, column))
        return sent(viewport.release(at(row, column)), to: terminal)
    }
    // `w` in `echo world`, at the second prompt, and `one` above it, which the first command printed.
    let press = String(decoding: fixture.events[click].input, as: UTF8.self)
    #expect(sends(live, 2, 13) == press && sends(resumed, 2, 13) == press)
    #expect(sends(live, 1, 0) == nil && sends(running, 2, 13) == nil)
}

@Test func aJumpLandsBelowTheStripAndGoesOnFromWhereAScrollIsHeaded() {
    var viewport = mac(commandSession())
    // The strip covers the canvas's top 15 px, so a prompt lands at 15 px, below it.
    #expect(viewport.landOnCommand(older: true, barHeight: 15) == 45 && viewport.landedCommand?.prompt == 6)
    // A press during the scroll goes on from where it was headed, while the view is still at the latest.
    #expect(viewport.landOnCommand(older: true, barHeight: 15) == 25 && viewport.landedCommand?.prompt == 4)
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == 45 && viewport.landedCommand?.prompt == 6)
    #expect(viewport.isAtLatest)
    // The waiting prompt is the last command, and it lands on the latest.
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == 100 && viewport.landedCommand?.prompt == 13)
    #expect(viewport.landOnCommand(older: false, barHeight: 15) == nil)
    // A scroll that rests a pixel from where a jump sent it, as a browser's whole CSS pixels leave it, is still there.
    for (position, older, target) in [(44, false, 100), (46, true, 25)] {
        viewport.beginScroll()
        viewport.scroll(to: position)
        viewport.land()
        #expect(viewport.position == position && viewport.landOnCommand(older: older, barHeight: 15) == target)
    }
}

@Test func aScrollHeadedForTheLatestLandsThereWhileOutputArrivesUnlessItStopsShort() {
    // History is full, so each new row drops the oldest and the latest stays 10 rows down.
    var terminal = Terminal(size: .init(columns: 20, rows: 4), historyLimit: 10)
    _ = terminal.write((0..<20).map { "row \($0)" }.joined(separator: "\r\n").utf8)
    var viewport = mac(terminal)
    viewport.scroll(by: -60)
    #expect(viewport.head(for: 96) == 100 && viewport.head(for: 94) == 94 && viewport.head(for: 100) == 100)
    viewport.scroll(to: 80)
    _ = terminal.write("\r\nrow 20\r\nrow 21".utf8)
    viewport.display(terminal.snapshot())
    // The rows it was headed for moved up two, where a glide that was already on its way stops.
    #expect(viewport.position == 60)
    viewport.scroll(to: 80)
    viewport.land()
    #expect(viewport.position == 100 && !viewport.isScrolling)

    // One that a touch stops short ends where it is, and so does one a person takes over.
    for takesOver in [false, true] {
        viewport.scroll(by: -60)
        _ = viewport.head(for: 100)
        if takesOver { viewport.beginScroll() }
        viewport.scroll(to: takesOver ? 94 : 70)
        viewport.land()
        #expect(viewport.position == (takesOver ? 94 : 70) && !viewport.isScrolling)
    }
}

@Test func selectOutputTakesTheCommandAtTheTopOrTheLastFinishedAtTheLatest() {
    var viewport = mac(commandSession())
    func output(barHeight: Int = 0) -> String? {
        viewport.output(barHeight: barHeight).map { viewport.terminal?.text(in: $0) ?? "" }
    }
    #expect(output() == "1\n2\n3\n4\n5\n6")
    viewport.scroll(by: -75)
    #expect(viewport.canvasLines[0] == "two" && output() == "one\ntwo")
    // Below a strip that covers what shows of `two`, the command at the top is `false`, which printed nothing.
    #expect(output(barHeight: 5) == nil)
    // Below one that covers `$ false` as well, it's `printf hi`.
    #expect(output(barHeight: 15) == "hi")
}

@Test func theHoveredAndLandedCommandsFollowTheirPromptsAsHistoryDropsRows() {
    // History is full, so each new row drops the oldest.
    var terminal = commandSession(historyLimit: 10)
    var viewport = barred(terminal)
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.landOnCommand(older: true) != nil)
    #expect(viewport.hoveredCommand?.rows.lowerBound == 6 && viewport.landedCommand?.prompt == 6)
    _ = terminal.write("ls\r\n".utf8)
    viewport.display(terminal.snapshot())
    #expect(terminal.row(atAbsoluteIndex: 5).text == "$ seq 6")
    #expect(viewport.hoveredCommand?.rows.lowerBound == 5 && viewport.landedCommand?.prompt == 5)
    _ = terminal.write("\r\n\r\n\r\n\r\n\r\n\r\n".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.hoveredCommand == nil && viewport.landedCommand == nil)
}

@Test func theHoveredCommandKeepsItsRowsUntilTheScreenRewritesItsMarks() {
    var terminal = commandSession()
    var viewport = barred(terminal)
    // Beside `4` at the latest, `seq 6` runs from its prompt in history through `6` on the screen.
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.hoveredCommand?.rows == 6...12)
    // Typing at the waiting prompt leaves its mark, so the bar stays.
    _ = terminal.write("ls".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.hoveredCommand?.rows == 6...12 && viewport.command(at: (6, 25)) == 6...12)
    // ⌃L erases the screen and draws the prompt again at the top, so `seq 6` now ends above it.
    _ = terminal.write("\u{1b}[H\u{1b}[2J$ ".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.hoveredCommand?.rows == 6...9)
    // A full-screen program has no commands, so the bar goes.
    _ = terminal.write("\u{1b}[?1049h".utf8)
    viewport.display(terminal.snapshot())
    #expect(viewport.hoveredCommand == nil)
}

@Test func aCommandsBarIsGoneOnceItHasFadedOut() {
    var viewport = barred(commandSession())
    func settle() {
        for refresh in 0..<120 { _ = viewport.frame(width: 212, height: 40, theme: .dark, at: Double(refresh) / 60) }
    }
    #expect(viewport.hoverCommand(at: (6, 5)) && viewport.landOnCommand(older: true) == 60)
    settle()
    // The pointer is still there, and the landing's second is over.
    #expect(viewport.hoveredCommand?.rows.lowerBound == 6 && viewport.landedCommand == nil)
    #expect(!viewport.hoverCommand(at: (20, 5)) && viewport.hoveredCommand?.left == true)
    settle()
    #expect(viewport.hoveredCommand == nil)
}

// MARK: Erased text

/// Plays a session in a viewport 40 columns by 8 rows: each step sends its key to the viewport, if any, then shows what
/// the program wrote back. It returns, for each step, the text that fades in the next frame, in its cells with a space
/// between where none draws, and lets each fade play out before the next step.
private func fadingText(_ steps: [(key: Terminal.Input?, echo: String)]) -> [String] {
    var terminal = Terminal(size: .init(columns: 40, rows: 8))
    var viewport = mac(terminal)
    var time = 0.0
    return steps.map { step in
        if let key = step.key { viewport.prepareForInput(key) }
        _ = terminal.write(step.echo.utf8)
        viewport.display(terminal.snapshot())
        let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
        var cells: [Int: String] = [:]
        for quad in frame?.overlays.flatMap(\.quads) ?? [] where quad.material == Material.glyph {
            if case .text(let text, _, _, _, _) = viewport.rows.key(quad.glyph) { cells[Int(quad.x) / 10] = text }
        }
        while viewport.nextFrame(after: time) != nil {
            time += 1.0 / 60
            _ = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
        }
        guard let first = cells.keys.min(), let last = cells.keys.max() else { return "" }
        return (first...last).map { cells[$0] ?? " " }.joined()
    }
}

private let backspace = Terminal.Input.key(.backspace), optionBackspace = Terminal.Input.key(.backspace, modifiers: .alt)
private let controlW = Terminal.Input.key(.character("w"), modifiers: .control)
private let controlU = Terminal.Input.key(.character("u"), modifiers: .control)
private let controlE = Terminal.Input.key(.character("e"), modifiers: .control)

// The echoes in these tests are what each program wrote back to its keys through a pseudoterminal 40 columns by 8 rows:
// bash 5.3, zsh 5.9 with zsh-syntax-highlighting 0.8, Vim 9.1 and Neovim 0.12, each with no configuration of its own.

@Test func whatBashErasesForEachDeleteKeyFadesButNotAMidLineDeleteOrAPasswordPrompt() {
    let faded = fadingText([
        (nil, "\u{1b}[?2004hbash-5.3$ "),
        (.text("PS1='$ '\r"), "PS1='$ '\r\n\u{1b}[?2004l\r\u{1b}[?2004h$ "),
        (.text("echo hello world"), "echo hello world"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        // Bash deletes the `o` of `hello` and shifts the rest of the line over it, so a space comes under the cursor.
        (backspace, "\u{8}\u{1b}[1P"),
        (controlE, "\u{1b}[C\u{1b}[C\u{1b}[C\u{1b}[C\u{1b}[C\u{1b}[C"),
        (backspace, "\u{8}\u{1b}[K"),
        (optionBackspace, "\u{8}\u{8}\u{8}\u{8}\u{1b}[K"),
        (controlW, "\u{8}\u{8}\u{8}\u{8}\u{8}\u{1b}[K"),
        (.text("brave new"), "brave new"),
        (controlU, "\r\u{1b}[C\u{1b}[C\u{1b}[K"),
        // A password prompt echoes nothing, and its Return writes the next prompt after it.
        (.text("read -s -p 'Password: ' p\r"), "read -s -p 'Password: ' p\r\n\u{1b}[?2004l\rPassword: "),
        (.text("secret"), ""),
        (backspace, ""),
        (.key(.enter), "\u{1b}[?2004h$ "),
    ])
    #expect(faded == ["", "", "", "", "", "", "d", "worl", "hell", "", "echo brave new", "", "", "", ""])
}

@Test func whatZshErasesFadesThroughItsHighlightingButNotAMidLineDelete() {
    let faded = fadingText([
        (nil, "\u{1b}[1m\u{1b}[7m%\u{1b}[27m\u{1b}[1m\u{1b}[0m" + String(repeating: " ", count: 39)
            + "\r \r\r\u{1b}[0m\u{1b}[27m\u{1b}[24m\u{1b}[J% \u{1b}[K\u{1b}[?2004h"),
        (.text("echo hello world"), "e\u{8}echo hello worl\u{1b}[15D\u{1b}[32me\u{1b}[32mc\u{1b}[32mh\u{1b}[32mo"
            + "\u{1b}[39m\u{1b}[11Cd"),
        (.key(.left), "\u{1b}[16D\u{1b}[39me\u{1b}[39mc\u{1b}[39mh\u{1b}[39mo\u{1b}[11C\u{8}\u{8}\u{8}\u{8}"
            + "\u{1b}[11D\u{1b}[32me\u{1b}[32mc\u{1b}[32mh\u{1b}[32mo\u{1b}[39m\u{1b}[6C"),
        // Zsh deletes the `o` of `hello` and writes the rest of the line again over it.
        (backspace, "\u{8} world \u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        (controlE, "\u{1b}[6C"),
        (backspace, "\u{8} \u{8}"),
        (optionBackspace, "\u{8}\u{8}\u{8}\u{8}    \u{8}\u{8}\u{8}\u{8}"),
        (controlW, "\u{8}\u{8}\u{8}\u{8}\u{8}    \u{8}\u{8}\u{8}\u{8}"),
        (controlU, "\u{8}\u{8}\u{8}\u{8}\u{8}\u{1b}[39m \u{1b}[39m \u{1b}[39m \u{1b}[39m \u{8}\u{8}\u{8}\u{8}"),
        (.text("lss"), "l\u{8}ls\u{8}\u{8}\u{1b}[1m\u{1b}[31ml\u{1b}[1m\u{1b}[31ms\u{1b}[1m\u{1b}[31ms\u{1b}[0m\u{1b}[39m"),
        // Deleting a letter makes `ls` a command, so zsh draws it again in green as it erases the letter.
        (backspace, "\u{8}\u{8}\u{8}\u{1b}[0m\u{1b}[32ml\u{1b}[0m\u{1b}[32ms\u{1b}[39m\u{1b}[0m\u{1b}[39m \u{8}"),
    ])
    #expect(faded == ["", "", "", "", "", "d", "worl", "hell", "echo", "", "s"])
}

@Test func whatVimAndNeovimEraseInInsertModeFadesButNotAMidLineDeleteOrNormalModesBackspace() {
    // Each starts on the alternate screen, which the tests clear.
    let start = "\u{1b}[?1049h\u{1b}[H\u{1b}[2J"
    let vim = fadingText([
        (nil, start),
        (.text("ihello world"), "\u{1b}[?25l\u{1b}[m\u{1b}[8;1H\u{1b}[1m-- INSERT --\u{1b}[m\u{1b}[1;1Hhello world"
            + "\u{1b}[?25h"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        // Vim deletes the `o` of `hello` and writes the rest of the line again over it.
        (backspace, "\u{1b}[?25l\u{8} world\u{1b}[1;11H\u{1b}[K\u{1b}[1;5H\u{1b}[?25h"),
        (.key(.escape), "\u{1b}[8;1H\u{1b}[K\u{1b}[1;4H\u{1b}[?25l\u{1b}[8;30H^[\u{1b}[1;4H\u{1b}[?25h"),
        (.text("A"), "\u{1b}[?25l\u{1b}[8;30H  \u{1b}[1;5H\u{8}\u{1b}[?25h\u{1b}[?25l\u{1b}[8;30HA\u{1b}[1;4H"
            + "\u{1b}[8;30H \u{1b}[1;11H\u{1b}[8;1H\u{1b}[1m-- INSERT --\u{1b}[1;11H\u{1b}[?25h"),
        (backspace, "\u{1b}[?25l\u{1b}[m\u{1b}[1;10H\u{1b}[K\u{1b}[1;10H\u{1b}[?25h"),
        (controlW, "\u{1b}[?25l\u{1b}[1;6H\u{1b}[K\u{1b}[1;6H\u{1b}[?25h"),
        (.key(.escape), "\u{1b}[8;1H\u{1b}[K\u{1b}[1;5H\u{1b}[?25l\u{1b}[8;30H^[\u{1b}[1;5H\u{1b}[?25h"),
        // In normal mode, Backspace only moves left.
        (backspace, "\u{1b}[?25l\u{1b}[8;30H  \u{1b}[1;6H\u{8}\u{1b}[?25h\u{1b}[?25l\u{1b}[8;30H~@k\u{1b}[1;5H"
            + "\u{1b}[8;30H   \u{1b}[1;4H\u{1b}[?25h"),
    ])
    #expect(vim == ["", "", "", "", "", "", "d", "worl", "", ""])
    let neovim = fadingText([
        (nil, start),
        (.text("ihello world"), "\u{1b}[?25l\u{1b}[7B\u{1b}(B\u{1b}[m\u{1b}[92m-- INSERT --\u{1b}(B\u{1b}[m\u{1b}[K"
            + "\u{1b}[Hhello world\u{1b}[7;11H\u{1b}(B\u{1b}[0;7m[+]         1,12 \u{1b}[6 q\u{1b}[1;12H\u{1b}[?25h"),
        (.key(.left), "\u{1b}[?25l\u{1b}[7;25H6 \u{1b}[1;6H\u{1b}[?25h"),
        (backspace, "\u{1b}[?25l\u{8}\u{1b}(B\u{1b}[m world \u{1b}[7;25H\u{1b}(B\u{1b}[0;7m5\u{1b}[1;5H\u{1b}[?25h"),
        (.key(.escape), "\u{1b}[?25l\u{1b}(B\u{1b}[m\r\u{1b}[7B\u{1b}[12X\u{1b}[7;25H\u{1b}(B\u{1b}[0;7m4"
            + "\u{1b}[2 q\u{1b}[1;4H\u{1b}[?25h"),
        (.text("A"), "\u{1b}[?25l\u{1b}[8;30H\u{1b}(B\u{1b}[mA\u{1b}[1;4H\u{1b}[?25h\u{1b}[?25l\u{1b}[8;30H \r"
            + "\u{1b}[8;1H\u{1b}[92m-- INSERT --\u{1b}[7;25H\u{1b}(B\u{1b}[0;7m11\u{1b}[6 q\u{1b}[1;11H\u{1b}[?25h"),
        (backspace, "\u{1b}[?25l\u{8}\u{1b}(B\u{1b}[m \u{1b}[7;26H\u{1b}(B\u{1b}[0;7m0\u{1b}[1;10H\u{1b}[?25h"),
        (controlW, "\u{1b}[?25l\u{1b}(B\u{1b}[m\u{8}\u{8}\u{8}\u{8}    \u{1b}[7;25H\u{1b}(B\u{1b}[0;7m6 "
            + "\u{1b}[1;6H\u{1b}[?25h"),
        (.key(.escape), "\u{1b}[?25l\u{1b}(B\u{1b}[m\r\u{1b}[7B\u{1b}[12X\u{1b}[7;25H\u{1b}(B\u{1b}[0;7m5"
            + "\u{1b}[2 q\u{1b}[1;5H\u{1b}[?25h"),
        (backspace, "\u{1b}[?25l\u{1b}[8;30H\u{1b}(B\u{1b}[m~@k\u{1b}[1;5H\u{1b}[?25h\u{1b}[?25l\u{1b}[8;30H   "
            + "\u{1b}[7;25H\u{1b}(B\u{1b}[0;7m4\u{1b}[1;4H\u{1b}[?25h"),
    ])
    #expect(neovim == vim)
    // A delete in the middle of a line leaves the space that ended it drawn past the new end, since it looks blank.
    // So Ctrl-U at the end erases a space Vim wrote and cells it never wrote, which read the same.
    let leftover = fadingText([
        (nil, start),
        (.text("iecho hello brave "), "\u{1b}[?25l\u{1b}[m\u{1b}[8;1H\u{1b}[1m-- INSERT --\u{1b}[m\u{1b}[1;1H"
            + "echo hello brave \u{1b}[?25h"),
        (.key(.left), "\u{8}\u{8}\u{8}\u{8}\u{8}\u{8}"),
        (backspace, "\u{1b}[?25l\u{8}brave \u{8}\u{8}\u{8}\u{8}\u{8}\u{8}\u{1b}[?25h"),
        (.key(.end), "brave "),
        (controlU, "\u{1b}[?25l\u{1b}[1;1H\u{1b}[K\u{1b}[1;1H\u{1b}[?25h"),
    ])
    #expect(leftover == ["", "", "", "", "", "echo hellobrave"])
}

@Test func erasedTextFadesOverAnEighthOfASecondEvenWhenTheViewReducesMotionAndOnlyWhileItsCellsStayBlank() {
    // A shell's prompt, as a view draws it before a key goes out.
    func prompt() -> (Terminal, Viewport) {
        var terminal = Terminal(size: .init(columns: 40, rows: 8))
        _ = terminal.write("$ echo hello".utf8)
        var viewport = mac(terminal)
        _ = viewport.frame(width: 400, height: 80, theme: .dark)
        return (terminal, viewport)
    }
    for reducesMotion in [false, true] {
        var (terminal, viewport) = prompt()
        viewport.prepareForInput(optionBackspace)
        _ = terminal.write("\u{8}\u{8}\u{8}\u{8}\u{8}\u{1b}[K".utf8)
        viewport.display(terminal.snapshot())
        // The fade plays over the frames at each refresh of a 60 Hz display, which its 0.12 s spans 7 of.
        let opacities = (0...8).map { refresh in
            let time = 3 + Double(refresh) / 60
            let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time, reducesMotion: reducesMotion)!
            #expect(viewport.nextFrame(after: time) == (frame.overlays.isEmpty ? nil : time) && !frame.moves)
            return frame.overlays.last?.opacity
        }
        #expect(opacities[0] == 1 && opacities[4]! < 0.5 && opacities[7]! < 0.05 && opacities[8] == nil)
    }
    // Holding Backspace fades each letter on its own clock, and a letter typed where one fades shows alone.
    var (terminal, viewport) = prompt()
    func fadingColumns(at time: Double) -> [[Int]] {
        viewport.frame(width: 400, height: 80, theme: .dark, at: time)!.overlays.compactMap { overlay in
            let columns = overlay.quads.filter { $0.material == Material.glyph }.map { Int($0.x) / 10 }
            return columns.isEmpty ? nil : columns
        }
    }
    for refresh in 0..<3 {
        viewport.prepareForInput(backspace)
        _ = terminal.write("\u{8}\u{1b}[K".utf8)
        viewport.display(terminal.snapshot())
        #expect(fadingColumns(at: Double(refresh) / 60) == (9...11).reversed().prefix(refresh + 1).map { [$0] })
    }
    viewport.prepareForInput(.text("p"))
    _ = terminal.write("p".utf8)
    viewport.display(terminal.snapshot())
    #expect(fadingColumns(at: 3 / 60) == [[11], [10]])
    // A letter typed quickly where a word fades ends only that cell's part.
    (terminal, viewport) = prompt()
    viewport.prepareForInput(optionBackspace)
    _ = terminal.write("\u{8}\u{8}\u{8}\u{8}\u{8}\u{1b}[K".utf8)
    viewport.display(terminal.snapshot())
    #expect(fadingColumns(at: 0) == [[7, 8, 9, 10, 11]])
    viewport.prepareForInput(.text("p"))
    _ = terminal.write("p".utf8)
    viewport.display(terminal.snapshot())
    #expect(fadingColumns(at: 1 / 60) == [[8, 9, 10, 11]])
}

@Test func aBlockCursorShowsTheLetterErasedUnderItFadingInTheCursorsTextColor() {
    var terminal = Terminal(size: .init(columns: 40, rows: 8))
    _ = terminal.write("$ echo hello".utf8)
    var viewport = mac(terminal)
    _ = viewport.frame(width: 400, height: 80, theme: .dark)
    viewport.prepareForInput(backspace)
    _ = terminal.write("\u{8}\u{1b}[K".utf8)
    viewport.display(terminal.snapshot())
    for time in [0, 3 / 60.0] {
        let frame = viewport.frame(width: 400, height: 80, theme: .dark, at: time)!
        // The cursor draws as an overlay that stays opaque, and the letter fades over it.
        #expect(frame.cursor == nil && frame.overlays.count == 2)
        let (cursor, letter) = (frame.overlays[0], frame.overlays[1])
        #expect(cursor.opacity == 1 && cursor.quads.map(\.paint) == [Paint.cursor])
        #expect(letter.quads.contains { $0.material == Material.glyph && $0.paint == Paint.cursorForeground })
        #expect(time == 0 ? letter.opacity == 1 : letter.opacity < 1)
    }
    let unfocused = viewport.frame(width: 400, height: 80, theme: .dark, focused: false, at: 4 / 60.0)!
    #expect(unfocused.cursor != nil && unfocused.overlays.count == 1)
    var time = 5 / 60.0
    while viewport.nextFrame(after: time) != nil {
        time += 1 / 60
        _ = viewport.frame(width: 400, height: 80, theme: .dark, at: time)
    }
    let after = viewport.frame(width: 400, height: 80, theme: .dark, at: time)!
    #expect(after.cursor != nil && after.overlays.isEmpty)
}

/// ⌘← and ⌘→ reach a shell's line editor as Control-A and Control-E, with ⇧ or without, and a full-screen program
/// as Home and End, with ⇧ to select to the line's ends.
@Test func lineKeysFollowTheScreen() {
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    #expect(terminal.encode(viewport.lineKey(end: false, shift: false)) == [1])
    #expect(terminal.encode(viewport.lineKey(end: true, shift: true)) == [5])
    _ = terminal.write("\u{1b}[?1049h\u{1b}[?1h".utf8)
    viewport.display(terminal.snapshot())
    #expect(terminal.encode(viewport.lineKey(end: false, shift: false)) == Array("\u{1b}OH".utf8))
    #expect(terminal.encode(viewport.lineKey(end: true, shift: false)) == Array("\u{1b}OF".utf8))
    #expect(terminal.encode(viewport.lineKey(end: false, shift: true)) == Array("\u{1b}[1;2H".utf8))
    #expect(terminal.encode(viewport.lineKey(end: true, shift: true)) == Array("\u{1b}[1;2F".utf8))
}
