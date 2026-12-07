import Testing
@testable import ThrushCore

private let csi = "\u{1b}["

@Test func rowEditsMoveCompleteStyledCellsAndPreserveEarlierCopies() {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write(("A" + csi + "1;31;44m界\u{301}BC" + csi + "0mDE").utf8)
    let original = terminal.snapshot()
    let wide = original.rows[0][1]
    let continuation = original.rows[0][2]
    #expect(wide.width == 2 && wide.text == "界\u{301}")
    #expect(continuation.width == 0 && continuation.style == wide.style)
    _ = terminal.write((csi + "1;2H" + csi + "1;33;42m" + csi + "@").utf8)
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

    _ = terminal.write((csi + "0P").utf8)
    let deleted = terminal.snapshot()
    #expect(deleted.rows[0].text == original.rows[0].text)
    #expect(deleted.rows[0][1] == wide && deleted.rows[0][2] == continuation)
    #expect(deleted.rows[0][7] == blank)
    #expect(inserted.rows[0][1] == blank && original.rows[0][1] == wide)

    _ = terminal.write((csi + "99999999999999999999999P").utf8)
    let clipped = terminal.snapshot()
    #expect(clipped.rows[0].text == "A")
    #expect(clipped.cursorColumn == 1)
    #expect((1..<8).allSatisfy { clipped.rows[0][$0] == blank })
}

@Test(arguments: [("x", 65_535), ("e\u{301}", 32_767)])
func repeatWritesAtMostSixtyFiveThousandScalars(text: String, repeats: Int) {
    var terminal = Terminal(size: .init(columns: 10, rows: 2))
    _ = terminal.write((text + csi + "2147483647b").utf8)
    let snapshot = terminal.snapshot()
    #expect(snapshot.cursorRow == 1 && snapshot.cursorColumn == (1 + repeats) % 10)
    #expect(snapshot.rows[1][snapshot.cursorColumn - 1].text == text)
}

@Test func insertionAndDeletionRepairWideCellBoundaries() {
    var terminal = Terminal(size: .init(columns: 6, rows: 2))
    _ = terminal.write(("A界BCD" + csi + "1;3H" + csi + "0@").utf8)
    let row = terminal.snapshot().rows[0]
    // Insertion blanks both halves of the wide character it cuts.
    #expect((0..<6).map { row[$0].text } == ["A", "", "", "", "B", "C"])
    #expect((0..<6).allSatisfy { row[$0].width == 1 })

    for cursor in [2, 3] {
        var deletion = Terminal(size: .init(columns: 6, rows: 2))
        _ = deletion.write(("A界BCD" + csi + "1;\(cursor)H" + csi + "P").utf8)
        let row = deletion.snapshot().rows[0]
        #expect(row.text == "A BCD")
        #expect((0..<6).allSatisfy { row[$0].width == 1 })
    }
    _ = terminal.write(("\rABCD界" + csi + "1;2H" + csi + "@").utf8)
    #expect(terminal.text(inRow: 0) == "A BCD")
    #expect(terminal.snapshot().rows[0][5].width == 1)
}

@Test func tabsAndErasesRespectThePendingWrapColumn() {
    var terminal = Terminal(size: .init(columns: 19, rows: 2))
    _ = terminal.write("123456789ABCDEFGHIJ".utf8)
    let original = terminal.snapshot().rows[0]
    _ = terminal.write("\r".utf8)
    for column in [8, 16, 18, 18] {
        _ = terminal.write("\t".utf8)
        #expect(terminal.snapshot().cursorColumn == column)
        #expect(terminal.snapshot().rows[0].generation == original.generation)
    }
    _ = terminal.write("x\t".utf8)
    #expect(terminal.snapshot().cursorColumn == 19)
    _ = terminal.write((csi + "2K").utf8)
    #expect(terminal.snapshot().cursorColumn == 19)
    #expect(terminal.text(inRow: 0).isEmpty)
    _ = terminal.write("Z".utf8)
    #expect(terminal.snapshot().cursorRow == 1 && terminal.snapshot().rows[1].isWrapped)
    #expect(terminal.text(inRow: 1) == "Z")
    _ = terminal.write((csi + "2K").utf8)
    #expect(terminal.snapshot().rows[1].isWrapped && terminal.snapshot().cursorColumn == 1)

    for operation in ["@", "P"] {
        var pending = Terminal(size: .init(columns: 4, rows: 2))
        _ = pending.write(("ABCD" + csi + operation + "Z").utf8)
        #expect(pending.text(inRow: 0) == "ABCZ")
        #expect(pending.snapshot().cursorRow == 0)
    }
}

@Test func aLoneCombiningMarkAtThePendingWrapTakesACell() {
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    _ = terminal.write(("ABCD" + csi + "m\u{301}E").utf8)
    #expect(terminal.snapshot().rows[1].isWrapped)
    #expect(terminal.snapshot().rows[1][0].text == "\u{301}" && terminal.snapshot().rows[1][1].text == "E")
    #expect(terminal.snapshot().cursorColumn == 2)

    var unwrapped = Terminal(size: .init(columns: 4, rows: 2))
    _ = unwrapped.write(("\(csi)?7lABCD" + csi + "m\u{301}").utf8)
    #expect(unwrapped.snapshot().rows[0][3].text == "\u{301}" && unwrapped.snapshot().cursorColumn == 4)
}

@Test func narrowingTheAlternateScreenDropsTheColumnsItNoLongerShows() {
    for (operation, result) in [("@", "A BC"), ("P", "ACD"), ("2K", "")] {
        var terminal = Terminal(size: .init(columns: 8, rows: 2))
        _ = terminal.write((csi + "?1049hABCDEFGH").utf8)
        terminal.resize(to: .init(columns: 4, rows: 2))
        _ = terminal.write((csi + "1;2H" + csi + operation).utf8)
        terminal.resize(to: .init(columns: 8, rows: 2))
        #expect(terminal.text(inRow: 0) == result)
        #expect(terminal.snapshot().cursorColumn == 1)
    }
}

@Test func eraseLineThroughCursorPreservesSoftWrapAndRepairsWideCells() {
    var terminal = Terminal(size: .init(columns: 5, rows: 3))
    _ = terminal.write(("ABCDE界\u{301}Z" + csi + "2;1H" + csi + "1;33;42m").utf8)
    let before = terminal.snapshot()
    _ = terminal.write((csi + "1K").utf8)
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
    var terminal = Terminal(size: .init(columns: 5, rows: 3))
    _ = terminal.write(("HIST\r\nFIRST\r\nABCDE界\u{301}Z" + csi + "3;1H" + csi + "1;33;42m").utf8)
    let before = terminal.snapshot()
    _ = terminal.write((csi + "1J").utf8)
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

    var wrapped = Terminal(size: .init(columns: 3, rows: 3))
    _ = wrapped.write(("ABCDEFGHI" + csi + "2;3H" + csi + "1J").utf8)
    let top = wrapped.snapshot()
    #expect(top.rows.map(\.text) == ["", "", "GHI"])
    #expect(!top.rows[2].isWrapped)
}

@Test(arguments: [false, true])
func eraseAboveCompletesAtTheBottomWithoutHistory(pendingWrap: Bool) {
    var terminal = Terminal(size: .init(columns: 3, rows: 3))
    _ = terminal.write("ABCDEFGHI".utf8)
    if !pendingWrap { _ = terminal.write((csi + "3;3H").utf8) }
    _ = terminal.write((csi + "1J").utf8)
    let frame = terminal.snapshot()
    #expect(frame.rows.allSatisfy { $0.text.isEmpty && !$0.isWrapped })
    #expect(frame.cursorRow == 2 && frame.cursorColumn == (pendingWrap ? 3 : 2))
    #expect(frame.history.isEmpty)
    _ = terminal.write("Z".utf8)
    #expect(terminal.text(inRow: 2) == (pendingWrap ? "Z" : "  Z"))
}

// zsh crosses the right margin by printing a space past it, then returning to the new row's start and erasing it.
@Test(arguments: ["K", "J"])
func aCommandZshWrapsAtTheMarginReflowsAsOneLine(erase: String) {
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    _ = terminal.write(("% echo abcdefghijklm \r" + csi + erase + "nopqrstuvwxyz\r\n").utf8)
    #expect(terminal.snapshot().rows.map(\.isWrapped) == [false, true, false])
    terminal.resize(to: .init(columns: 40, rows: 3))
    #expect(terminal.snapshot().rows.map(\.text) == ["% echo abcdefghijklmnopqrstuvwxyz", "", ""])
}

// After output with no final newline, zsh's PROMPT_SP prints its `%` and pads past the margin, so the prompt that
// follows starts on a row that continues the output's. The prompt's mark ends that join.
@Test func aPromptAfterOutputWithNoFinalNewlineKeepsItsOwnLine() {
    var terminal = Terminal(size: .init(columns: 20, rows: 3))
    let promptSP = csi + "1m" + csi + "7m%" + csi + "27m" + csi + "0m" + String(repeating: " ", count: 19) + "\r \r"
    _ = terminal.write(("{\"ok\":true}" + promptSP + "\u{1b}]133;A\u{7}% ").utf8)
    #expect(terminal.snapshot().rows.map(\.isWrapped) == [false, false, false])
    terminal.resize(to: .init(columns: 40, rows: 3))
    let rows = terminal.snapshot().rows.map(\.text)
    #expect(rows == ["{\"ok\":true}%" + String(repeating: " ", count: 8), "%" + String(repeating: " ", count: 10), ""])
}

// On a resize zsh moves up by the rows its prompt took at the old width, then erases below and draws the prompt
// again, with a new line of its own after one that exactly fills a row. So the prompt's rows keep their count.
@Test func aResizeKeepsThePromptRowsAShellRedrawsSoItsRedrawLandsOnThem() {
    func zsh(_ terminal: inout Terminal, up rows: Int, _ prompt: String) {
        _ = terminal.write(("\r" + csi + "\(rows)A" + csi + "J" + prompt).utf8)
    }
    let mark = "\u{1b}]133;A;redraw=1\u{7}"

    var filled = Terminal(size: .init(columns: 10, rows: 5))
    _ = filled.write(("out\r\n" + mark + "0123456789\r\n" + csi + "K").utf8)
    filled.resize(to: .init(columns: 8, rows: 5))
    #expect(filled.snapshot().rows.map(\.text) == ["out", "01234567", "", "", ""])
    zsh(&filled, up: 1, "0123456789")
    #expect(filled.snapshot().rows.map(\.text) == ["out", "01234567", "89", "", ""])

    var twoLines = Terminal(size: .init(columns: 12, rows: 5))
    _ = twoLines.write(("out\r\n" + mark + "info-line\r\n% ").utf8)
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
@Test(arguments: ["\u{1b}]133;A\u{7}", "\u{1b}]133;A;redraw=1\u{7}\u{1b}]133;C\u{7}"])
func aResizeReflowsThePromptOfAShellThatDoesntRedrawIt(mark: String) {
    var terminal = Terminal(size: .init(columns: 12, rows: 5))
    _ = terminal.write(("out\r\n" + mark + "info-line\r\n% ").utf8)
    terminal.resize(to: .init(columns: 6, rows: 5))
    #expect(terminal.snapshot().rows.map(\.text) == ["out", "info-l", "ine", "% ", ""])
}

@Test(arguments: ["K", "2K"])
func erasingARowToItsEndEndsItsJoinWithTheRowBelow(erase: String) {
    var wrapped = Terminal(size: .init(columns: 5, rows: 3))
    _ = wrapped.write(("ABCDEFGHIJK" + csi + "2;1H" + csi + erase).utf8)
    #expect(wrapped.snapshot().rows.map(\.isWrapped) == [false, true, false])

    var progress = Terminal(size: .init(columns: 20, rows: 3))
    _ = progress.write(("$ build\r\n10%\r" + csi + erase + "50%\r" + csi + erase + "100%").utf8)
    progress.resize(to: .init(columns: 40, rows: 3))
    #expect(progress.snapshot().rows.map(\.text) == ["$ build", "100%", ""])
    #expect(progress.snapshot().rows.allSatisfy { !$0.isWrapped })
}

@Test func eraseAboveSeparatesTheNextVisibleRowWithoutChangingHistoryWraps() {
    var terminal = Terminal(size: .init(columns: 3, rows: 3))
    _ = terminal.write(("ABCDEFGHIJKLMNOPQRSTU" + csi + "1;3H").utf8)
    let before = terminal.snapshot()
    _ = terminal.write((csi + "1J").utf8)
    let frame = terminal.snapshot()
    #expect(frame.history.map(\.text) == ["ABC", "DEF", "GHI", "JKL"])
    #expect(frame.history.map(\.isWrapped) == [false, true, true, true])
    #expect(frame.history.map(\.generation) == before.history.map(\.generation))
    #expect(frame.rows.map(\.text) == ["", "PQR", "STU"])
    #expect(frame.rows.map(\.isWrapped) == [false, false, true])
    #expect(frame.rows[1].generation != before.rows[1].generation && before.rows[1].isWrapped)
    #expect(frame.cursorRow == 0 && frame.cursorColumn == 2)
}
