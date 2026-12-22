import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func reflowCarriesEachCellsStyleIntoItsNewRow() {
    var terminal = Terminal(columns: 4, rows: 3)
    // The cursor moves below the line, so the line reflows rather than waiting for a repaint.
    terminal.write((1...5).map { "\(esc)[3\($0)m\(Character(Unicode.Scalar(64 + $0)!))" }.joined() + "\r\n")
    func colors() -> [[Terminal.Color]] {
        let snapshot = terminal.snapshot()
        return (snapshot.history + snapshot.rows).map { row in
            (0..<row.columns).compactMap { row[$0].text.isEmpty ? nil : row[$0].style.foreground }
        }.filter { !$0.isEmpty }
    }
    terminal.resize(to: .init(columns: 8, rows: 3))
    #expect(colors() == [(1...5).map { .indexed(UInt8($0)) }])
    terminal.resize(to: .init(columns: 2, rows: 3))
    #expect(colors() == [[.indexed(1), .indexed(2)], [.indexed(3), .indexed(4)], [.indexed(5)]])
}

@Test func narrowingAWrappedLineKeepsItsFillPastTheText() {
    var terminal = Terminal(columns: 8, rows: 3)
    // The line's second row is filled red to the edge, as a diff or a prompt fills a line.
    terminal.write("abcdefghi\(esc)[41m\(esc)[K\(esc)[m\r\n")
    terminal.resize(to: .init(columns: 6, rows: 3))
    var red = Terminal.Style()
    red.background = .indexed(1)
    let rows = terminal.snapshot().rows
    #expect(rows[0].text == "abcdef" && rows[1].text == "ghi")
    #expect((3..<6).map { rows[1][$0] } == Array(repeating: Terminal.Cell(text: "", width: 1, style: red), count: 3))
}

@Test func narrowingALongWrappedLineKeepsItsTailInHistory() {
    var terminal = Terminal(columns: 48, rows: 2)
    let glyphs = (0..<2048).map { String(Unicode.Scalar(0x4e00 + $0)!) }
    terminal.write(glyphs.joined() + "\r\n")
    terminal.resize(to: .init(columns: 2, rows: 2))

    // Each glyph fills one row. The last glyph and the following blank fill the viewport.
    let snapshot = terminal.snapshot()
    #expect(snapshot.rows.map(\.text) == [glyphs.last!, ""])
    #expect(snapshot.history.map(\.text) == Array(glyphs.dropLast().suffix(snapshot.history.limit)))
    #expect(snapshot.history.allSatisfy { $0.isWrapped && $0[0].width == 2 && $0[1].width == 0 })
}

/// Without history, narrowing keeps the end of the line that runs off the top, in the reference's rows.
@Test func narrowingWithoutHistoryKeepsTheEndOfTheTopLine() {
    var terminal = Terminal(columns: 10, rows: 6, historyLimit: 0, "abcdefghijklmnopqrst\r\nABCDEFGHIJKLMNOPQRST\r\nx")
    terminal.resize(to: .init(columns: 5, rows: 6))
    #expect(terminal.snapshot().rows.map(\.text) == ["pqrst", "ABCDE", "FGHIJ", "KLMNO", "PQRST", "x"])
}

@Test func aResizeKeepsTheCursorOnItsLineWhenALineBelowItRewraps() {
    // The line below takes the blank rows under it, and the cursor and the one it saved stay on x.
    var fresh = Terminal(columns: 10, rows: 5, "x\r\nabcdefghijklmnopqrst\(esc)[1;2H\(esc)7")
    fresh.resize(to: .init(columns: 5, rows: 5))
    fresh.write("Y")
    #expect(fresh.snapshot().rows.map(\.text) == ["xY", "abcde", "fghij", "klmno", "pqrst"])
    fresh.write("\(esc)[5;1H\(esc)8Z")
    #expect(fresh.snapshot().rows[0].text == "xZ")

    // With history, the line above grows into it and the line below pushes rows off the bottom, so the cursor
    // keeps its row. Widening pulls history back down for the line above, and leaves a blank row at the bottom
    // for the line below.
    var scrolled = Terminal(columns: 10, rows: 5,
                            "1\r\n2\r\nabcdefghijklmnopqrst\r\nx\r\nabcdefghijklmnopqrst\(esc)[3;2H")
    scrolled.resize(to: .init(columns: 5, rows: 5))
    scrolled.write("Y")
    var snapshot = scrolled.snapshot()
    #expect(snapshot.history.map(\.text) == ["1", "2", "abcde", "fghij"])
    #expect(snapshot.rows.map(\.text) == ["klmno", "pqrst", "xY", "abcde", "fghij"])
    scrolled.resize(to: .init(columns: 10, rows: 5))
    scrolled.write("Z")
    snapshot = scrolled.snapshot()
    #expect(snapshot.history.map(\.text) == ["1", "2"])
    #expect(snapshot.rows.map(\.text) == ["abcdefghij", "klmnopqrst", "xYZ", "abcdefghij", ""])
}

@Test func narrowingAtTheHistoryLimitKeepsTheSavedCursorOnItsLine() {
    // The wrapped line's new rows push as many off the top of a full history, so the saved line stays put.
    var terminal = Terminal(columns: 10, rows: 4, historyLimit: 2,
                            "1\r\n2\r\nabcdefghijklmnopqrst\r\nsaved\r\nlast\(esc)[3;1H\(esc)7\(esc)[4;5H")
    terminal.resize(to: .init(columns: 5, rows: 4))
    terminal.write("\(esc)8Z")
    let snapshot = terminal.snapshot()
    #expect(snapshot.history.map(\.text) == ["abcde", "fghij"])
    #expect(snapshot.rows.map(\.text) == ["klmno", "pqrst", "Zaved", "last"])
}

@Test(arguments: ["", "\(esc)[?1049h"])
func narrowingThroughAWideGlyphBlanksIt(screen: String) {
    var terminal = Terminal(columns: 4, rows: 2, screen + "ab\(esc)[41m界\(esc)[m")
    terminal.resize(to: .init(columns: 3, rows: 2))
    var red = Terminal.Style()
    red.background = .indexed(1)
    let row = terminal.snapshot().rows[0]
    #expect(row.text == "ab" && row[2] == Terminal.Cell(text: "", width: 1, style: red))
}

@Test func alternateScreenKeepsNoHistoryAfterTheNormalScreenShrinks() {
    var terminal = Terminal(columns: 8, rows: 6)
    terminal.resize(to: .init(columns: 8, rows: 3))
    terminal.write("\(esc)[?1049h")
    terminal.write((1...5).map { "alt \($0)" }.joined(separator: "\r\n"))
    let alternate = terminal.snapshot()
    #expect(alternate.history.isEmpty && alternate.rows.map(\.text) == ["alt 3", "alt 4", "alt 5"])

    // A taller grid adds blank rows below a cursor on the bottom row, with no history to pull back.
    terminal.resize(to: .init(columns: 8, rows: 5))
    #expect(terminal.snapshot().rows.map(\.text) == ["alt 3", "alt 4", "alt 5", "", ""])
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

@Test func previousShellWrapsReflowAtTheNextGridWidth() throws {
    var terminal = Terminal(columns: 4, rows: 4, "\(esc)[1mABCDEF\(esc)[0m\r\n-")
    let wide = Terminal.Size(columns: 6, rows: 3)
    terminal.startNewShell(at: wide)
    let first = terminal.snapshot()
    #expect(first.size == wide)
    try #require(first.history.map(\.text) == ["ABCDEF", "-"])
    #expect(first.history[0][5].style.bold)

    terminal.write("a\r\nb\r\nc")
    terminal.resize(to: .init(columns: 6, rows: 5))
    let taller = terminal.snapshot()
    #expect(taller.history.map(\.text) == ["ABCDEF", "-"])
    #expect(taller.rows.map(\.text) == ["a", "b", "c", "", ""])

    let narrow = Terminal.Size(columns: 3, rows: 3)
    terminal.prepareForReplay(at: narrow)
    let second = terminal.snapshot()
    #expect(second.size == narrow)
    try #require(second.history.map(\.text) == ["ABC", "DEF", "-"])
    #expect(second.history.map(\.isWrapped) == [false, true, false])
    #expect(second.history[1][2].style.bold)
    #expect(first.history[0].text == "ABCDEF")
}

/// A view puts the old grid where the resized screen will show its rows, by the rule the resize follows, so the
/// resized screen's top row is the old row that many rows below the old screen's top. A taller grid pulls back
/// only a cursor's own shell's history, and none on the alternate screen.
@Test func resizeMovesRowsByTheRuleAViewFollows() {
    let size = Terminal.Size(columns: 10, rows: 8)
    func shell(_ lines: Int, prefix: String = "L", then: String = "") -> Terminal {
        var terminal = Terminal(size: size)
        terminal.write((1...lines).map { "\(prefix)\($0)" }.joined(separator: "\r\n") + then)
        return terminal
    }
    var previousShell = shell(20)
    previousShell.startNewShell(at: size)
    previousShell.write((1...10).map { "M\($0)" }.joined(separator: "\r\n"))
    let rows = [2, 5, 10, 13]
    let cases: [(name: String, terminal: Terminal, moved: [Int])] = [
        ("no history", shell(8), [6, 3, 0, 0]),
        ("some history", shell(11), [6, 3, -2, -3]),
        ("full history", shell(1_010), [6, 3, -2, -5]),
        ("cursor higher up", shell(20, then: "\(esc)[4;1H"), [2, 0, 0, 0]),
        ("cursor on the top row", shell(20, then: "\(esc)[H"), [0, 0, 0, 0]),
        ("after a previous shell", previousShell, [6, 3, -2, -2]),
        ("alternate page", shell(20, then: "\(esc)[?1049h" + (1...8).map { "A\($0)" }.joined(separator: "\r\n")), [6, 3, 0, 0]),
    ]
    for item in cases {
        let before = item.terminal.snapshot()
        #expect(rows.map { before.rowsIntoHistory(resizingTo: $0) } == item.moved, "\(item.name)")
        for (target, moved) in zip(rows, item.moved) {
            var resized = item.terminal
            resized.resize(to: .init(columns: size.columns, rows: target))
            let top = before.row(atAbsoluteIndex: before.history.count + moved).text
            #expect(resized.snapshot().rows[0].text == top, "\(item.name) at \(target) rows")
        }
    }
}

/// A copy that draws only its screen leaves out the history a resize can't bring onto it, and still draws the screen
/// and cursor a full resize does, however its lines wrap, after a previous shell and on the alternate screen.
@Test func resizingOnlyTheScreenDrawsWhatAFullResizeDoes() {
    let size = Terminal.Size(columns: 20, rows: 8)
    // Lines from one character to four rows long, so widening joins them and narrowing splits them.
    func lines(_ length: (Int) -> Int) -> String {
        (0..<400).map { String(repeating: "\($0 % 10)", count: length($0)) }.joined(separator: "\r\n")
    }
    let mixed = lines { 1 + $0 * 37 % 80 }
    func shell(_ lines: String = mixed, then: String = "") -> Terminal {
        var terminal = Terminal(size: size)
        terminal.write(lines + then)
        return terminal
    }
    var previousShell = shell()
    previousShell.startNewShell(at: size)
    previousShell.write(String(mixed.suffix(300)))
    let cases: [(name: String, terminal: Terminal, history: Bool)] = [
        ("long history", shell(), true),
        ("four-row lines", shell(lines { 61 + $0 % 20 }), true),
        ("cursor higher up", shell(then: "\(esc)[3;5H"), true),
        ("after a previous shell", previousShell, true),
        ("alternate page", shell(then: "\(esc)[?1049hA\r\nB"), false),
    ]
    let sizes = [(19, 8), (7, 8), (21, 8), (39, 8), (200, 8), (20, 13), (20, 3), (41, 16), (200, 16), (9, 2)]
    for item in cases {
        for (columns, rows) in sizes {
            var full = item.terminal, screen = item.terminal
            full.resize(to: .init(columns: columns, rows: rows))
            screen.resizeScreen(to: .init(columns: columns, rows: rows))
            let (whole, drawn) = (full.snapshot(), screen.snapshot())
            let name = "\(item.name) at \(columns)×\(rows)"
            #expect(drawn.rows.map(\.text) == whole.rows.map(\.text), "\(name)")
            #expect(drawn.rows.map(\.isWrapped) == whole.rows.map(\.isWrapped), "\(name)")
            #expect(drawn.cursorRow == whole.cursorRow && drawn.cursorColumn == whole.cursorColumn, "\(name)")
            #expect(!item.history || drawn.history.count < whole.history.count / 2, "\(name)")
        }
    }
}
