import Testing
@testable import ThrushCore

@Test(arguments: [false, true])
func newShellMovesTheNormalScreenIntoHistory(inAlternateScreen: Bool) throws {
    var terminal = Terminal(size: .init(columns: 6, rows: 4))
    _ = terminal.write("one\r\ntwo\r\n\r\n\u{1b}[1;31mred\u{1b}[0m\r\n ".utf8)
    let normal = terminal.snapshot()
    #expect(normal.history.map(\.text) == ["one"])
    #expect(normal.rows.map(\.text) == ["two", "", "red", " "])
    if inAlternateScreen {
        _ = terminal.write("\u{1b}[?1049hVim".utf8)
    }

    terminal.startNewShell(at: terminal.size)
    let first = terminal.snapshot()
    try #require(first.history.map(\.text) == ["one", "two", "", "red", " "])
    #expect(first.history.currentShellCount == 0)
    #expect(first.history[3][0].style.bold && first.history[3][0].style.foreground == .indexed(1))
    #expect(first.rows.map(\.text) == ["", "", "", ""])
    #expect(!first.isAlternate && first.cursorRow == 0 && first.cursorColumn == 0)

    // A line erased to a color is visible content even though its text is empty.
    _ = terminal.write("B\r\n\u{1b}[44m\u{1b}[2K\u{1b}[0m".utf8)
    terminal.startNewShell(at: terminal.size)
    terminal.startNewShell(at: terminal.size)
    let second = terminal.snapshot()
    #expect(second.history.map(\.text) == ["one", "two", "", "red", " ", "B", ""])
    #expect(second.history.last?[5].style.background == .indexed(4))
    #expect(first.history.last?.text == " ")
    #expect(normal.rows[2][0] == first.history[3][0])

    // Erasing the only glyph with ECH leaves an empty continuation of the preceding row.
    _ = terminal.write("123456Z\r\u{1b}[X".utf8)
    terminal.startNewShell(at: terminal.size)
    let end = terminal.snapshot().history.suffix(2)
    #expect(end.map(\.text) == ["123456", ""])
    #expect(end.last?.isWrapped == true)
}

// Clearing a row keeps its old cells in storage, and a new shell's history leaves them out.
@Test func newShellKeepsNothingBelowTheLastLineAfterAClear() {
    var terminal = Terminal(size: .init(columns: 6, rows: 4))
    _ = terminal.write("one\r\ntwo\r\nthree\r\nfour\u{1b}[2J\u{1b}[Hhi".utf8)
    terminal.startNewShell(at: terminal.size)
    #expect(terminal.snapshot().history.map(\.text) == ["hi"])
}

@Test(arguments: [false, true])
func shellBoundaryPreservesHostSettingsAndResetsProgramState(replaying: Bool) {
    let palette = Terminal.Palette(foreground: .init(red: 10, green: 20, blue: 30),
                                   background: .init(red: 40, green: 50, blue: 60), ansi: Terminal.Palette.default.ansi)
    let cursor = Terminal.RGB(red: 70, green: 80, blue: 90)
    let size = Terminal.Size(columns: 8, rows: 3)
    var terminal = Terminal(size: size, palette: palette, cursorColor: cursor)
    terminal.isFocused = true
    _ = terminal.write("\u{1b}]2;editor\u{7}\u{1b}]11;#abc\u{7}\u{1b}[?25l\u{1b}[?2004h\u{1b}[4h\u{1b}[31m\u{1b}(0q".utf8)
    #expect(!terminal.programColors.isEmpty && terminal.title == "editor")
    // The title collector and UTF-8 decoder each need the other half of this chunk.
    _ = terminal.write(Array("\u{1b}]2;unfinished".utf8) + [0xe7, 0x95])

    if replaying { terminal.prepareForReplay(at: size) } else { terminal.startNewShell(at: size) }
    let fresh = terminal.snapshot()
    #expect(fresh.palette == palette && terminal.cursorColor == cursor && terminal.isFocused)
    #expect(fresh.modes == Terminal(size: size).modes)
    #expect(fresh.modes.cursorVisible && fresh.cursorRow == 0 && fresh.cursorColumn == 0)
    #expect(terminal.programColors.isEmpty && terminal.title.isEmpty)
    _ = terminal.write([0x8c, 0x07, UInt8(ascii: "q")])
    #expect(terminal.title.isEmpty && terminal.text(inRow: 0) == "q")
    #expect(terminal.snapshot().rows[0][0].style == .init())
    #expect(terminal.write("\u{1b}[?1004h".utf8) == Array("\u{1b}[I".utf8))
}

@Test func repeatedReplayKeepsOnlyPreviousShellsAndHonorsErasedHistory() {
    let size = Terminal.Size(columns: 8, rows: 3)
    var local = Terminal(size: size)
    _ = local.write("old".utf8)
    local.startNewShell(at: size)
    var server = Terminal(size: size)
    let output = "a\r\nb\r\nc\r\nd\r\ne"
    _ = server.write(output.utf8)
    _ = local.write(output.utf8)
    let replay = server.replay()
    #expect(local.replay() == replay)
    for _ in 0..<2 {
        #expect(local.snapshot().history.map(\.text) == ["old", "a", "b"])
        #expect(local.snapshot().history.currentShellCount == 2)
        local.prepareForReplay(at: size)
        #expect(local.snapshot().history.map(\.text) == ["old"])
        #expect(local.snapshot().rows.allSatisfy { $0.text.isEmpty })
        _ = local.write(replay)
        #expect(local.snapshot().rows.map(\.text) == ["c", "d", "e"])
    }
    _ = local.write("\u{1b}[3J".utf8)
    _ = server.write("\u{1b}[3J".utf8)
    #expect(local.snapshot().history.isEmpty)
    local.prepareForReplay(at: size)
    _ = local.write(server.replay())
    #expect(local.snapshot().history.isEmpty)
    #expect(local.snapshot().rows.map(\.text) == ["c", "d", "e"])
}

@Test func previousShellWrapsReflowAtTheNextGridWidth() throws {
    var terminal = Terminal(size: .init(columns: 4, rows: 4))
    _ = terminal.write("\u{1b}[1mABCDEF\u{1b}[0m\r\n-".utf8)
    let wide = Terminal.Size(columns: 6, rows: 3)
    terminal.startNewShell(at: wide)
    let first = terminal.snapshot()
    #expect(first.size == wide)
    try #require(first.history.map(\.text) == ["ABCDEF", "-"])
    #expect(first.history[0][5].style.bold)

    _ = terminal.write("a\r\nb\r\nc".utf8)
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

@Test func replacementAndLiveOutputShareTheThousandRowLimit() {
    let size = Terminal.Size(columns: 8, rows: 2)
    var terminal = Terminal(size: size)
    _ = terminal.write((0..<1006).map(String.init).joined(separator: "\r\n").utf8)
    terminal.startNewShell(at: size)
    #expect(terminal.snapshot().history.map(\.text) == (6..<1006).map(String.init))
    // The saved cursor belongs to B. When A scrolls out, B becomes the top live row.
    let output = "A\r\nB\u{1b}7\r\nC\u{1b}8\u{1b}[6n"
    var server = Terminal(size: size)
    let expected = Array("\u{1b}[1;2R".utf8)
    #expect(server.write(output.utf8) == expected)
    #expect(terminal.write(output.utf8) == expected)
    #expect(terminal.snapshot().history.map(\.text) == (7..<1006).map(String.init) + ["A"])
    #expect(terminal.snapshot().rows.map(\.text) == ["B", "C"])
}

/// The count of evicted rows wraps past the largest `Int`, as it can after 2^31 rows in WebAssembly, and the
/// previous shell's rows still leave history first.
@Test func historyKeepsCountingPastTheLargestInt() {
    let blank = Terminal.Row(columns: 4, generation: 0)
    let limit = 1_000
    var history = Terminal.History(Array(repeating: blank, count: limit - 2), limit: limit, evictedRows: .max - 1,
                                   previousShellCount: limit - 2)
    for _ in 0..<5 {
        var row = blank
        history.append(&row)
    }
    #expect(history.evictedRows == .min + 1)
    #expect(history.previousShellCount == limit - 5 && history.currentShellCount == 5)
    history.removeAll()
    #expect(history.evictedRows == .min + 1 + limit && history.previousShellCount == 0)
}

/// ED 3 removes every shell's history, and a cursor DECSC saved stays on its row. One saved on a row that ED 3
/// removes goes to the top.
@Test func erasingHistoryKeepsTheSavedCursorOnItsRow() {
    let size = Terminal.Size(columns: 8, rows: 4)
    var terminal = Terminal(size: size)
    _ = terminal.write("1\r\n2\r\n3".utf8)
    terminal.startNewShell(at: size)
    #expect(terminal.write("a\r\nb\r\nc\u{1b}7\r\nd\r\ne\u{1b}[3J\u{1b}8\u{1b}[6n".utf8) == Array("\u{1b}[2;2R".utf8))
    #expect(terminal.snapshot().history.isEmpty)
    #expect(terminal.snapshot().rows.map(\.text) == ["b", "c", "d", "e"])

    let output = "\u{1b}[4;1H\nf\u{1b}[1;2H\u{1b}7\u{1b}[4;1H\n\n\u{1b}[3J\u{1b}8\u{1b}[6n"
    #expect(terminal.write(output.utf8) == Array("\u{1b}[1;2R".utf8))
}

/// A view puts the old grid where the resized screen will show its rows, by the rule the resize follows, so the
/// resized screen's top row is the old row that many rows below the old screen's top. A taller grid pulls back
/// only a cursor's own shell's history, and none on the alternate screen.
@Test func resizeMovesRowsByTheRuleAViewFollows() {
    let size = Terminal.Size(columns: 10, rows: 8)
    func shell(_ lines: Int, prefix: String = "L", then: String = "") -> Terminal {
        var terminal = Terminal(size: size)
        _ = terminal.write(((1...lines).map { "\(prefix)\($0)" }.joined(separator: "\r\n") + then).utf8)
        return terminal
    }
    var previousShell = shell(20)
    previousShell.startNewShell(at: size)
    _ = previousShell.write((1...10).map { "M\($0)" }.joined(separator: "\r\n").utf8)
    let rows = [2, 5, 10, 13]
    let cases: [(name: String, terminal: Terminal, moved: [Int])] = [
        ("no history", shell(8), [6, 3, 0, 0]),
        ("some history", shell(11), [6, 3, -2, -3]),
        ("full history", shell(1_010), [6, 3, -2, -5]),
        ("cursor higher up", shell(20, then: "\u{1b}[4;1H"), [2, 0, 0, 0]),
        ("cursor on the top row", shell(20, then: "\u{1b}[H"), [0, 0, 0, 0]),
        ("after a previous shell", previousShell, [6, 3, -2, -2]),
        ("alternate page", shell(20, then: "\u{1b}[?1049h" + (1...8).map { "A\($0)" }.joined(separator: "\r\n")), [6, 3, 0, 0]),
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
        _ = terminal.write((lines + then).utf8)
        return terminal
    }
    var previousShell = shell()
    previousShell.startNewShell(at: size)
    _ = previousShell.write(String(mixed.suffix(300)).utf8)
    let cases: [(name: String, terminal: Terminal, history: Bool)] = [
        ("long history", shell(), true),
        ("four-row lines", shell(lines { 61 + $0 % 20 }), true),
        ("cursor higher up", shell(then: "\u{1b}[3;5H"), true),
        ("after a previous shell", previousShell, true),
        ("alternate page", shell(then: "\u{1b}[?1049hA\r\nB"), false),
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
