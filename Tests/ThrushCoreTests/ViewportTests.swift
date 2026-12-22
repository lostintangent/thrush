import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func copyIncludesWholeAndConcealedGlyphsAndJoinsOnlySoftWraps() {
    let terminal = Terminal(columns: 5, rows: 5, "abcd\(esc)[8m翼🐦\(esc)[28me\u{301}Z\r\nnext  ")
    let snapshot = terminal.snapshot()
    #expect(snapshot.text(in: .init(anchor: .init(row: 1, column: 1), head: .init(row: 1, column: 2))) == "翼🐦")
    #expect(snapshot.text(in: .init(anchor: .init(row: 4, column: 0), head: .init(row: 0, column: 0)))
            == "abcd翼🐦e\u{301}Z\nnext  ")
    #expect(snapshot.text(in: snapshot.line(through: 1)) == "abcd翼🐦e\u{301}Z")
    #expect(snapshot.text(in: snapshot.word(row: 1, column: 0)) == "abcd翼🐦e\u{301}Z")
}

@Test func lastLinesCountWrappedLinesOnceAndSkipBlankRowsBelow() {
    let terminal = Terminal(columns: 5, rows: 6, "one\r\n\r\nwrapped on\r\n$ \r\n\r\n")
    let snapshot = terminal.snapshot()
    #expect(snapshot.text(lastLines: 2) == "wrapped on\n$ ")
    #expect(snapshot.text(lastLines: 9) == "one\n\nwrapped on\n$ ")
    #expect(snapshot.text(lastLines: 0) == "")
}

@Test func scrollingAndSelectionStayOnTheSameRowsThroughRingEviction() {
    var terminal = Terminal(columns: 20, rows: 4, numbered(0..<1_100))
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -5)
    viewport.selection = viewport.terminal?.line(through: viewport.top + 1)
    let firstLine = viewport.terminal?.text(in: .init(anchor: .init(row: viewport.top, column: 0),
                                                      head: .init(row: viewport.top, column: 19)))
    let selectedLine = selectedText(viewport)
    #expect(firstLine == "row 1092")
    #expect(selectedLine == "row 1093")
    terminal.write(numbered(1_100..<1_112))
    viewport.display(terminal.snapshot())
    #expect(viewport.offset == 17)
    #expect(viewport.shown[0].text == firstLine)
    #expect(selectedText(viewport) == selectedLine)
    viewport.scroll(by: viewport.offset)
    #expect(selectedText(viewport) == selectedLine)
    viewport.display("\(esc)[?1049h", from: &terminal)
    #expect(viewport.selection == nil)
    #expect(viewport.historyCount == 0)
}

@Test func aReleasedViewportShowsTheNextContentAtTheLatestUnlessAPlaceASelectionOrFindIsInIt() {
    var terminal = Terminal(columns: 20, rows: 4, numbered(0..<20))
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    viewport.release()
    #expect(viewport.terminal == nil)
    terminal.write(numbered(20..<40))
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
    var terminal = Terminal(columns: 18, rows: 4,
                            "build log\r\n0128  units/café/界/long-source-path\r\nok\r\nnext\r\ndone\r\n$ ")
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
    let terminal = Terminal(columns: columns, rows: rows, lines.joined(separator: "\r\n"))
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
    terminal.write("one\r\nsame\r\nend\r\none\r\nsame\r\nend")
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
        let original = Terminal(columns: 32, rows: 2, text)
        let resumed = Terminal(resuming: original)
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
    var terminal = Terminal(columns: 20, rows: 21, "\(esc)[?1049h\(esc)[?25l")
    for row in 0..<21 { terminal.write("\(esc)[\(row + 1);1Hcpu \(row)") }
    var viewport = phone(terminal)
    for row in [16, 0, 16, 0] {
        viewport.display("\(esc)[\(row + 1);1H", from: &terminal)
        #expect(viewport.position == 0 && viewport.isAtLatest, "Cursor at row \(row)")
    }

    terminal = shell(lines: 10)
    viewport = phone(terminal)
    viewport.display("\r\ncd\r\nls\(esc)[2A\(esc)[3G", from: &terminal)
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
    var terminal = Terminal(columns: 20, rows: 40, "\(esc)[?1049h")
    for row in 0..<39 { terminal.write("\(esc)[\(row + 1);1Hline \(row)") }
    terminal.write("\(esc)[40;1Hfile\(esc)[H")
    var viewport = phone(terminal, inset: 0)
    viewport.cover(keyboard)
    // The shorter grid keeps the top rows while they hold the cursor, and otherwise the rows that end at its row.
    for (row, position) in [(0, 0), (20, 0), (25, 50), (3, 0), (25, 50)] {
        viewport.display("\(esc)[\(row + 1);1H", from: &terminal)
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
        if rowsUp > 0 { terminal.write("\(esc)[\(rowsUp)A") }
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
    terminal.write("\(esc)[?1049h\(esc)[H")
    terminal.write((0..<26).map { "page \($0)" }.joined(separator: "\r\n"))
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
    let terminal = Terminal(columns: 20, rows: 6,
                            "see \(esc)]8;;https://b.io\u{7}the docs\(esc)]8;;\u{7}\r\n\n\n\n\n$ ")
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
    viewport.display("\(esc)[H\(esc)[2J$ ", from: &terminal)
    let screenTop = viewport.historyCount * 10
    #expect(viewport.position == screenTop && viewport.isAtLatest && viewport.canvasLines.first == "$ ")
    viewport.scroll(by: 50)
    #expect(viewport.position == screenTop)
    viewport.scroll(by: -50)
    #expect(viewport.position == screenTop - 50 && !viewport.isAtLatest)

    viewport.display("\(esc)[3J", from: &terminal)
    #expect(viewport.position == 0 && viewport.isAtLatest)
}

@Test func outputHoldsTheLineUnderAScrollAndAShortPullSettlesAtTheLatest() {
    var terminal = shell(rows: 10, lines: 30)
    var viewport = phone(terminal, inset: 0)
    #expect(viewport.position == 210)
    viewport.beginScroll()
    viewport.scroll(to: 150)
    for i in 30..<33 { terminal.write("\r\nrow \(i)") }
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
    terminal.write("\(esc)[?1000h")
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
    for i in 0..<10 { terminal.write("\r\nmore \(i)") }
    viewport.display(terminal.snapshot())
    #expect(viewport.historyCount == 10 && viewport.lift == 50 && viewport.rowsAround == 25)
}

@Test func aGrowingTurnHoldsThePromptWhereTheTallerGridPullsIt() {
    var previousShell = shell(rows: 20)
    previousShell.startNewShell(at: previousShell.size)
    previousShell.write(((0..<22).map { "fresh \($0)" } + ["new$ "]).joined(separator: "\r\n"))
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
    terminal.write("\(esc)[?1000h")
    var viewport = phone(terminal, inset: 0)
    viewport.beginScroll(offering: 30)
    #expect(viewport.passes && viewport.pass(30) == 3)
    viewport.display("\(esc)[?1000l", from: &terminal)
    #expect(viewport.pass(30) == 0)
    viewport.endScroll()

    viewport.display("\(esc)[?1000h", from: &terminal)
    viewport.scroll(by: -120)
    #expect(viewport.scroll(by: 40, offeringToProgram: true) == 0)
    #expect(viewport.position == 130)
}

@Test func aScreenSwitchEndsTheScrollAndGoesToTheLatestFromTheNewScreensTop() {
    var terminal = shell()
    var viewport = phone(terminal)
    viewport.beginScroll()
    viewport.scroll(to: 50)
    terminal.write("\(esc)[?1049h\(esc)[H")
    for row in 0..<18 { terminal.write("\(esc)[\(row + 1);1Hturn \(row)") }
    viewport.display("\(esc)[20;1Hfooter\(esc)[19;1H> ", from: &terminal)
    #expect(!viewport.isScrolling && viewport.position == 0 && viewport.canvasLines.first == "turn 0")
    viewport.display("\(esc)[?1049l", from: &terminal)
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
    var old = Terminal(columns: 20, rows: 4)
    for i in 0..<24 { old.write("Line \(i)\r\n") }
    var viewport = Viewport()
    viewport.display(old.snapshot())
    viewport.scroll(by: -2)
    #expect(viewport.canvasLines.first == "Line 19")

    var next = Terminal(columns: 20, rows: 5)
    for i in 0..<24 { next.write("\(i == 19 ? "Changed 19" : "Line \(i)")\r\n") }
    viewport.display(next.snapshot())
    // The edited line is gone, so the view rests on the nearest line that remains, not history's oldest.
    #expect(viewport.canvasLines.first == "Line 20")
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
        if mouse { terminal.write("\(esc)[?1006h") }
        var page = phone(terminal, inset: 0)
        let steps = page.scrollPage(by: 1, offeringToProgram: true)
        let sent = steps.map { terminal.sends(.pointer($0)) }
        #expect(sent == Array(repeating: mouse ? "\(esc)[<65;11;4M" : "\(esc)[B", count: 5))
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

@Test func contentThatWouldLowerTheLiftShowsOnlyWhenAsked() {
    var terminal = shell()
    var viewport = phone(terminal)
    terminal.write("ls")
    var shown = viewport.showIfLiftHolds(terminal.snapshot())
    #expect(shown && viewport.lift == keyboard && viewport.canvasLines.last == "$ ls")
    terminal.write("\(esc)[?1049h")
    shown = viewport.showIfLiftHolds(terminal.snapshot()) || viewport.showIfLiftHolds(agent().snapshot(), as: .replay)
    #expect(!shown && viewport.lift == keyboard && viewport.canvasLines.last == "$ ls")
    viewport.display(terminal.snapshot())
    #expect(viewport.lift == 0)
}

/// ⌘← and ⌘→ reach a shell's line editor as Control-A and Control-E, with ⇧ or without, and a full-screen program
/// as Home and End, with ⇧ to select to the line's ends.
@Test func lineKeysFollowTheScreen() {
    var terminal = Terminal(columns: 20, rows: 4)
    var viewport = Viewport()
    viewport.display(terminal.snapshot())
    #expect(terminal.sends(viewport.lineKey(end: false, shift: false)) == "\u{1}")
    #expect(terminal.sends(viewport.lineKey(end: true, shift: true)) == "\u{5}")
    viewport.display("\(esc)[?1049h\(esc)[?1h", from: &terminal)
    #expect(terminal.sends(viewport.lineKey(end: false, shift: false)) == "\(esc)OH")
    #expect(terminal.sends(viewport.lineKey(end: true, shift: false)) == "\(esc)OF")
    #expect(terminal.sends(viewport.lineKey(end: false, shift: true)) == "\(esc)[1;2H")
    #expect(terminal.sends(viewport.lineKey(end: true, shift: true)) == "\(esc)[1;2F")
}
