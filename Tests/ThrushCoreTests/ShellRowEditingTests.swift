import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func rowEditsMoveCompleteStyledCellsAndPreserveEarlierCopies() {
    var terminal = Terminal(columns: 8, rows: 2, "A\(esc)[1;31;44m界\u{301}BC\(esc)[0mDE")
    let original = terminal.snapshot()
    let wide = original.rows[0][1]
    let continuation = original.rows[0][2]
    #expect(wide.width == 2 && wide.text == "界\u{301}")
    #expect(continuation.width == 0 && continuation.style == wide.style)
    terminal.write("\(esc)[1;2H\(esc)[1;33;42m\(esc)[@")
    let inserted = terminal.snapshot()
    var eraseStyle = Terminal.Style()
    eraseStyle.background = .indexed(2)
    let blank = Terminal.Cell(text: "", width: 1, style: eraseStyle)
    #expect(inserted.rows[0][1] == blank)
    #expect(inserted.rows[0][2] == wide)
    #expect(inserted.rows[0][3] == continuation)
    #expect(inserted.rows[0][4] == original.rows[0][3])
    #expect(inserted.rows[0].text == "A 界\u{301}BCDE")
    #expect(inserted.cursorColumn == 1)
    #expect(inserted.rows[1].generation == original.rows[1].generation)
    #expect(inserted.rows[0].generation != original.rows[0].generation)

    terminal.write("\(esc)[0P")
    let deleted = terminal.snapshot()
    #expect(deleted.rows[0].text == original.rows[0].text)
    #expect(deleted.rows[0][1] == wide && deleted.rows[0][2] == continuation)
    #expect(deleted.rows[0][7] == blank)
    #expect(inserted.rows[0][1] == blank && original.rows[0][1] == wide)

    terminal.write("\(esc)[99999999999999999999999P")
    let clipped = terminal.snapshot()
    #expect(clipped.rows[0].text == "A")
    #expect(clipped.cursorColumn == 1)
    #expect((1..<8).allSatisfy { clipped.rows[0][$0] == blank })
}

@Test(arguments: [("x", 65_535), ("e\u{301}", 32_767)])
func repeatWritesAtMostSixtyFiveThousandScalars(text: String, repeats: Int) {
    let terminal = Terminal(columns: 10, rows: 2, text + "\(esc)[2147483647b")
    let snapshot = terminal.snapshot()
    #expect(snapshot.cursorRow == 1 && snapshot.cursorColumn == (1 + repeats) % 10)
    #expect(snapshot.rows[1][snapshot.cursorColumn - 1].text == text)
}

@Test func insertionAndDeletionRepairWideCellBoundaries() {
    var terminal = Terminal(columns: 6, rows: 2, "A界BCD\(esc)[1;3H\(esc)[0@")
    let row = terminal.snapshot().rows[0]
    // Insertion blanks both halves of the wide character it cuts.
    #expect((0..<6).map { row[$0].text } == ["A", "", "", "", "B", "C"])
    #expect((0..<6).allSatisfy { row[$0].width == 1 })

    for cursor in [2, 3] {
        let deletion = Terminal(columns: 6, rows: 2, "A界BCD\(esc)[1;\(cursor)H\(esc)[P")
        let row = deletion.snapshot().rows[0]
        #expect(row.text == "A BCD")
        #expect((0..<6).allSatisfy { row[$0].width == 1 })
    }
    terminal.write("\rABCD界\(esc)[1;2H\(esc)[@")
    #expect(terminal.text(inRow: 0) == "A BCD")
    #expect(terminal.snapshot().rows[0][5].width == 1)
}

@Test func tabsAndErasesRespectThePendingWrapColumn() {
    var terminal = Terminal(columns: 19, rows: 2, "123456789ABCDEFGHIJ")
    let original = terminal.snapshot().rows[0]
    terminal.write("\r")
    for column in [8, 16, 18, 18] {
        terminal.write("\t")
        #expect(terminal.snapshot().cursorColumn == column)
        #expect(terminal.snapshot().rows[0].generation == original.generation)
    }
    terminal.write("x\t")
    #expect(terminal.snapshot().cursorColumn == 19)
    terminal.write("\(esc)[2K")
    #expect(terminal.snapshot().cursorColumn == 19)
    #expect(terminal.text(inRow: 0).isEmpty)
    terminal.write("Z")
    #expect(terminal.snapshot().cursorRow == 1 && terminal.snapshot().rows[1].isWrapped)
    #expect(terminal.text(inRow: 1) == "Z")
    terminal.write("\(esc)[2K")
    #expect(terminal.snapshot().rows[1].isWrapped && terminal.snapshot().cursorColumn == 1)

    for operation in ["@", "P"] {
        let pending = Terminal(columns: 4, rows: 2, "ABCD" + "\(esc)[" + operation + "Z")
        #expect(pending.text(inRow: 0) == "ABCZ")
        #expect(pending.snapshot().cursorRow == 0)
    }
}

@Test func aLoneCombiningMarkAtThePendingWrapTakesACell() {
    let terminal = Terminal(columns: 4, rows: 2, "ABCD\(esc)[m\u{301}E")
    #expect(terminal.snapshot().rows[1].isWrapped)
    #expect(terminal.snapshot().rows[1][0].text == "\u{301}" && terminal.snapshot().rows[1][1].text == "E")
    #expect(terminal.snapshot().cursorColumn == 2)

    let unwrapped = Terminal(columns: 4, rows: 2, "\(esc)[?7lABCD\(esc)[m\u{301}")
    #expect(unwrapped.snapshot().rows[0][3].text == "\u{301}" && unwrapped.snapshot().cursorColumn == 4)
}

@Test func narrowingTheAlternateScreenDropsTheColumnsItNoLongerShows() {
    for (operation, result) in [("@", "A BC"), ("P", "ACD"), ("2K", "")] {
        var terminal = Terminal(columns: 8, rows: 2, "\(esc)[?1049hABCDEFGH")
        terminal.resize(to: .init(columns: 4, rows: 2))
        terminal.write("\(esc)[1;2H" + "\(esc)[" + operation)
        terminal.resize(to: .init(columns: 8, rows: 2))
        #expect(terminal.text(inRow: 0) == result)
        #expect(terminal.snapshot().cursorColumn == 1)
    }
}

@Test func eraseLineThroughCursorPreservesSoftWrapAndRepairsWideCells() {
    var terminal = Terminal(columns: 5, rows: 3, "ABCDE界\u{301}Z\(esc)[2;1H\(esc)[1;33;42m")
    let before = terminal.snapshot()
    terminal.write("\(esc)[1K")
    let frame = terminal.snapshot()
    var fill = Terminal.Style()
    fill.background = .indexed(2)
    let blank = Terminal.Cell(text: "", width: 1, style: fill)
    #expect(frame.rows[0].generation == before.rows[0].generation)
    #expect(frame.rows[1].isWrapped && frame.rows[1].text == "  Z")
    #expect(frame.rows[1][0] == blank && frame.rows[1][1] == blank)
    #expect(frame.rows[1][2] == before.rows[1][2])
    #expect(frame.cursorRow == 1 && frame.cursorColumn == 0)
    #expect(before.rows[1][0].text == "界\u{301}")
}

@Test func eraseDisplayThroughCursorRetainsHistoryAndErasesPrecedingRows() {
    var terminal = Terminal(columns: 5, rows: 3, "HIST\r\nFIRST\r\nABCDE界\u{301}Z\(esc)[3;1H\(esc)[1;33;42m")
    let before = terminal.snapshot()
    terminal.write("\(esc)[1J")
    let frame = terminal.snapshot()
    var fill = Terminal.Style()
    fill.background = .indexed(2)
    let blank = Terminal.Cell(text: "", width: 1, style: fill)
    #expect(frame.history.count == 1 && frame.history[0].text == "HIST")
    #expect(frame.history[0].generation == before.history[0].generation)
    #expect(frame.rows.map(\.text) == ["", "", "  Z"])
    #expect(frame.rows.allSatisfy { !$0.isWrapped })
    for row in frame.rows[0..<2] { #expect((0..<5).allSatisfy { row[$0] == blank }) }
    #expect(frame.rows[2][0] == blank && frame.rows[2][1] == blank)
    #expect(frame.rows[2][2] == before.rows[2][2])
    #expect(frame.cursorRow == 2 && frame.cursorColumn == 0)

    let wrapped = Terminal(columns: 3, rows: 3, "ABCDEFGHI\(esc)[2;3H\(esc)[1J")
    let top = wrapped.snapshot()
    #expect(top.rows.map(\.text) == ["", "", "GHI"])
    #expect(!top.rows[2].isWrapped)
}

@Test(arguments: [false, true])
func eraseAboveCompletesAtTheBottomWithoutHistory(pendingWrap: Bool) {
    var terminal = Terminal(columns: 3, rows: 3, "ABCDEFGHI")
    if !pendingWrap { terminal.write("\(esc)[3;3H") }
    terminal.write("\(esc)[1J")
    let frame = terminal.snapshot()
    #expect(frame.rows.allSatisfy { $0.text.isEmpty && !$0.isWrapped })
    #expect(frame.cursorRow == 2 && frame.cursorColumn == (pendingWrap ? 3 : 2))
    #expect(frame.history.isEmpty)
    terminal.write("Z")
    #expect(terminal.text(inRow: 2) == (pendingWrap ? "Z" : "  Z"))
}

// zsh crosses the right margin by printing a space past it, then returning to the new row's start and erasing it.
@Test(arguments: ["K", "J"])
func aCommandZshWrapsAtTheMarginReflowsAsOneLine(erase: String) {
    var terminal = Terminal(columns: 20, rows: 3, "% echo abcdefghijklm \r" + "\(esc)[" + erase + "nopqrstuvwxyz\r\n")
    #expect(terminal.snapshot().rows.map(\.isWrapped) == [false, true, false])
    terminal.resize(to: .init(columns: 40, rows: 3))
    #expect(terminal.snapshot().rows.map(\.text) == ["% echo abcdefghijklmnopqrstuvwxyz", "", ""])
}

// After output with no final newline, zsh's PROMPT_SP prints its `%` and pads past the margin, so the prompt that
// follows starts on a row that continues the output's. The prompt's mark ends that join.
@Test func aPromptAfterOutputWithNoFinalNewlineKeepsItsOwnLine() {
    var terminal = Terminal(columns: 20, rows: 3)
    let promptSP = "\(esc)[1m\(esc)[7m%\(esc)[27m\(esc)[0m" + String(repeating: " ", count: 19) + "\r \r"
    terminal.write("{\"ok\":true}" + promptSP + "\(esc)]133;A\u{7}% ")
    #expect(terminal.snapshot().rows.map(\.isWrapped) == [false, false, false])
    terminal.resize(to: .init(columns: 40, rows: 3))
    let rows = terminal.snapshot().rows.map(\.text)
    #expect(rows == ["{\"ok\":true}%" + String(repeating: " ", count: 8), "%" + String(repeating: " ", count: 10), ""])
}

// On a resize zsh moves up by the rows its prompt took at the old width, then erases below and draws the prompt
// again, with a new line of its own after one that exactly fills a row. So the prompt's rows keep their count.
@Test func aResizeKeepsThePromptRowsAShellRedrawsSoItsRedrawLandsOnThem() {
    func zsh(_ terminal: inout Terminal, up rows: Int, _ prompt: String) {
        terminal.write("\r\(esc)[\(rows)A\(esc)[J" + prompt)
    }
    let mark = "\(esc)]133;A;redraw=1\u{7}"

    var filled = Terminal(columns: 10, rows: 5, "out\r\n" + mark + "0123456789\r\n\(esc)[K")
    filled.resize(to: .init(columns: 8, rows: 5))
    #expect(filled.snapshot().rows.map(\.text) == ["out", "01234567", "", "", ""])
    zsh(&filled, up: 1, "0123456789")
    #expect(filled.snapshot().rows.map(\.text) == ["out", "01234567", "89", "", ""])

    var twoLines = Terminal(columns: 12, rows: 5, "out\r\n" + mark + "info-line\r\n% ")
    twoLines.resize(to: .init(columns: 6, rows: 5))
    zsh(&twoLines, up: 1, "info-line\r\n% ")
    #expect(twoLines.snapshot().rows.map(\.text) == ["out", "info-l", "ine", "% ", ""])
    twoLines.resize(to: .init(columns: 12, rows: 5))
    zsh(&twoLines, up: 2, "info-line\r\n% ")
    #expect(twoLines.snapshot().rows.map(\.text) == ["out", "info-line", "% ", "", ""])
    #expect(twoLines.snapshot().rows.map(\.mark) == [nil, .prompt(failed: nil), nil, nil, nil])
}

// Without redraw=1, as bash marks a prompt it draws again only from its last line, and once a command runs, the
// rows above the cursor's line reflow.
@Test(arguments: ["\(esc)]133;A\u{7}", "\(esc)]133;A;redraw=1\u{7}\(esc)]133;C\u{7}"])
func aResizeReflowsThePromptOfAShellThatDoesntRedrawIt(mark: String) {
    var terminal = Terminal(columns: 12, rows: 5, "out\r\n" + mark + "info-line\r\n% ")
    terminal.resize(to: .init(columns: 6, rows: 5))
    #expect(terminal.snapshot().rows.map(\.text) == ["out", "info-l", "ine", "% ", ""])
}

@Test(arguments: ["K", "2K"])
func erasingARowToItsEndEndsItsJoinWithTheRowBelow(erase: String) {
    let wrapped = Terminal(columns: 5, rows: 3, "ABCDEFGHIJK\(esc)[2;1H" + "\(esc)[" + erase)
    #expect(wrapped.snapshot().rows.map(\.isWrapped) == [false, true, false])

    var progress = Terminal(columns: 20, rows: 3,
                            "$ build\r\n10%\r" + "\(esc)[" + erase + "50%\r" + "\(esc)[" + erase + "100%")
    progress.resize(to: .init(columns: 40, rows: 3))
    #expect(progress.snapshot().rows.map(\.text) == ["$ build", "100%", ""])
    #expect(progress.snapshot().rows.allSatisfy { !$0.isWrapped })
}

@Test func eraseAboveSeparatesTheNextVisibleRowWithoutChangingHistoryWraps() {
    var terminal = Terminal(columns: 3, rows: 3, "ABCDEFGHIJKLMNOPQRSTU\(esc)[1;3H")
    let before = terminal.snapshot()
    terminal.write("\(esc)[1J")
    let frame = terminal.snapshot()
    #expect(frame.history.map(\.text) == ["ABC", "DEF", "GHI", "JKL"])
    #expect(frame.history.map(\.isWrapped) == [false, true, true, true])
    #expect(frame.history.map(\.generation) == before.history.map(\.generation))
    #expect(frame.rows.map(\.text) == ["", "PQR", "STU"])
    #expect(frame.rows.map(\.isWrapped) == [false, false, true])
    #expect(frame.rows[1].generation != before.rows[1].generation && before.rows[1].isWrapped)
    #expect(frame.cursorRow == 0 && frame.cursorColumn == 2)
}
