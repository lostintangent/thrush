import Testing
@testable import ThrushCore
import ThrushFixtures

@Test(arguments: [false, true])
func newShellMovesTheNormalScreenIntoHistory(inAlternateScreen: Bool) throws {
    var terminal = Terminal(columns: 6, rows: 4, "one\r\ntwo\r\n\r\n\(esc)[1;31mred\(esc)[0m\r\n ")
    let normal = terminal.snapshot()
    #expect(normal.history.map(\.text) == ["one"])
    #expect(normal.rows.map(\.text) == ["two", "", "red", " "])
    if inAlternateScreen {
        terminal.write("\(esc)[?1049hVim")
    }

    terminal.startNewShell(at: terminal.size)
    let first = terminal.snapshot()
    try #require(first.history.map(\.text) == ["one", "two", "", "red", " "])
    #expect(first.history.currentShellCount == 0)
    #expect(first.history[3][0].style.bold && first.history[3][0].style.foreground == .indexed(1))
    #expect(first.rows.map(\.text) == ["", "", "", ""])
    #expect(!first.isAlternate && first.cursorRow == 0 && first.cursorColumn == 0)

    // A line erased to a color is visible content even though its text is empty.
    terminal.write("B\r\n\(esc)[44m\(esc)[2K\(esc)[0m")
    terminal.startNewShell(at: terminal.size)
    terminal.startNewShell(at: terminal.size)
    let second = terminal.snapshot()
    #expect(second.history.map(\.text) == ["one", "two", "", "red", " ", "B", ""])
    #expect(second.history.last?[5].style.background == .indexed(4))
    #expect(first.history.last?.text == " ")
    #expect(normal.rows[2][0] == first.history[3][0])

    // Erasing the only glyph with ECH leaves an empty continuation of the preceding row.
    terminal.write("123456Z\r\(esc)[X")
    terminal.startNewShell(at: terminal.size)
    let end = terminal.snapshot().history.suffix(2)
    #expect(end.map(\.text) == ["123456", ""])
    #expect(end.last?.isWrapped == true)
}

// Clearing a row keeps its old cells in storage, and a new shell's history leaves them out.
@Test func newShellKeepsNothingBelowTheLastLineAfterAClear() {
    var terminal = Terminal(columns: 6, rows: 4, "one\r\ntwo\r\nthree\r\nfour\(esc)[2J\(esc)[Hhi")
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
    terminal.write("\(esc)]2;editor\u{7}\(esc)]11;#abc\u{7}\(esc)[?25l\(esc)[?2004h\(esc)[4h\(esc)[31m\(esc)(0q")
    #expect(!terminal.programColors.isEmpty && terminal.title == "editor")
    // The title collector and UTF-8 decoder each need the other half of this chunk.
    _ = terminal.write(Array("\(esc)]2;unfinished".utf8) + [0xe7, 0x95])

    if replaying { terminal.prepareForReplay(at: size) } else { terminal.startNewShell(at: size) }
    let fresh = terminal.snapshot()
    #expect(fresh.palette == palette && terminal.cursorColor == cursor && terminal.isFocused)
    #expect(fresh.modes == Terminal(size: size).modes)
    #expect(fresh.modes.cursorVisible && fresh.cursorRow == 0 && fresh.cursorColumn == 0)
    #expect(terminal.programColors.isEmpty && terminal.title.isEmpty)
    _ = terminal.write([0x8c, 0x07, UInt8(ascii: "q")])
    #expect(terminal.title.isEmpty && terminal.text(inRow: 0) == "q")
    #expect(terminal.snapshot().rows[0][0].style == .init())
    #expect(terminal.write("\(esc)[?1004h") == "\(esc)[I")
}

@Test func repeatedReplayKeepsOnlyPreviousShellsAndHonorsErasedHistory() {
    let size = Terminal.Size(columns: 8, rows: 3)
    var local = Terminal(size: size)
    local.write("old")
    local.startNewShell(at: size)
    var server = Terminal(size: size)
    let output = "a\r\nb\r\nc\r\nd\r\ne"
    server.write(output)
    local.write(output)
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
    local.write("\(esc)[3J")
    server.write("\(esc)[3J")
    #expect(local.snapshot().history.isEmpty)
    local.prepareForReplay(at: size)
    _ = local.write(server.replay())
    #expect(local.snapshot().history.isEmpty)
    #expect(local.snapshot().rows.map(\.text) == ["c", "d", "e"])
}

@Test func replacementAndLiveOutputShareTheThousandRowLimit() {
    let size = Terminal.Size(columns: 8, rows: 2)
    var terminal = Terminal(size: size)
    terminal.write((0..<1006).map(String.init).joined(separator: "\r\n"))
    terminal.startNewShell(at: size)
    #expect(terminal.snapshot().history.map(\.text) == (6..<1006).map(String.init))
    // The saved cursor belongs to B. When A scrolls out, B becomes the top live row.
    let output = "A\r\nB\(esc)7\r\nC\(esc)8\(esc)[6n"
    var server = Terminal(size: size)
    let expected = "\(esc)[1;2R"
    #expect(server.write(output) == expected)
    #expect(terminal.write(output) == expected)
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
    terminal.write("1\r\n2\r\n3")
    terminal.startNewShell(at: size)
    #expect(terminal.write("a\r\nb\r\nc\(esc)7\r\nd\r\ne\(esc)[3J\(esc)8\(esc)[6n") == "\(esc)[2;2R")
    #expect(terminal.snapshot().history.isEmpty)
    #expect(terminal.snapshot().rows.map(\.text) == ["b", "c", "d", "e"])

    let output = "\(esc)[4;1H\nf\(esc)[1;2H\(esc)7\(esc)[4;1H\n\n\(esc)[3J\(esc)8\(esc)[6n"
    #expect(terminal.write(output) == "\(esc)[1;2R")
}

/// History keeps the limit its terminal was made with through resizes, RIS and a new shell. Every reader's copy keeps
/// the rows it had while the ring turns.
@Test(arguments: [0, 1, 512, 600])
func historyKeepsItsTerminalsLimit(limit: Int) {
    var terminal = Terminal(columns: 4, rows: 2, historyLimit: limit)
    var copies: [(terminal: Terminal, line: Int)] = []
    for line in 0..<2_000 {
        terminal.write("\(line)\r\n")
        if line % 97 == 0 { copies.append((terminal.snapshot(), line)) }
    }
    for (copy, line) in copies {
        #expect(copy.history.map(\.text) == (max(0, line - limit)..<line).map(String.init))
        #expect(copy.rows.map(\.text) == ["\(line)", ""])
    }

    for size in [Terminal.Size(columns: 4, rows: 5), .init(columns: 3, rows: 2), .init(columns: 4, rows: 2)] {
        terminal.resize(to: size)
        #expect(terminal.history.count <= limit)
    }
    terminal.write("\(esc)c")
    #expect(terminal.history.isEmpty)
    terminal.startNewShell(at: .init(columns: 4, rows: 2))
    for line in 0..<2_000 { terminal.write("\(line)\r\n") }
    #expect(terminal.history.map(\.text) == (max(0, 1_999 - limit)..<1_999).map(String.init))
}

/// A client takes the history limit of the server it attaches to, so its replay keeps every row the server's
/// terminal does. A new shell with a smaller limit evicts the oldest rows, and the count of evicted rows says so.
@Test func replayAndNewShellTakeANewHistoryLimit() {
    let size = Terminal.Size(columns: 4, rows: 2)
    var server = Terminal(size: size, historyLimit: 6)
    for line in 0..<8 { server.write("\(line)\r\n") }
    var client = Terminal(size: size, historyLimit: 2)
    client.prepareForReplay(at: size, historyLimit: 6)
    _ = client.write(server.replay())
    #expect(client.history.map(\.text) == (1...6).map(String.init))

    let evicted = client.history.evictedRows
    client.startNewShell(at: size, historyLimit: 3)
    #expect(client.history.map(\.text) == ["5", "6", "7"])
    #expect(client.history.evictedRows == evicted + 4 && client.history.currentShellCount == 0)
    for line in 0..<5 { client.write("\(line)\r\n") }
    #expect(client.history.map(\.text) == ["1", "2", "3"])
}
