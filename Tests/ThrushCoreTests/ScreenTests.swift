import Testing
@testable import ThrushCore
import ThrushFixtures

@Test func aReadersCopySharesUnchangedRowsAndKeepsItsCursor() throws {
    let fixture = try Recording.load(named: "first-bytes")
    let prompt = try #require(fixture.events.first)
    var terminal = Terminal(columns: fixture.columns, rows: fixture.rows)
    #expect(terminal.write(prompt.bytes) == prompt.reply)
    let previous = terminal.snapshot()

    for event in fixture.events.dropFirst() {
        // This single-pass sequence also exercises the carrier without contiguous storage.
        let bytes = sequence(state: event.bytes.makeIterator()) { $0.next() }
        #expect(terminal.write(bytes) == event.reply)
    }
    let latest = terminal.snapshot()
    #expect(latest.generation != previous.generation)
    try prompt.verify(previous)
    try #require(fixture.events.last).verify(latest)
    #expect(latest.rows[0].generation == previous.rows[0].generation)
    #expect(latest.rows[1].generation != previous.rows[1].generation)
    let shared = previous.rows[0].cells.withUnsafeBufferPointer { old in
        latest.rows[0].cells.withUnsafeBufferPointer { new in old.baseAddress == new.baseAddress }
    }
    #expect(shared)
}

@Test func aReadersCopyLeavesOutWhatOnlyWritingNeeds() {
    var terminal = Terminal(columns: 8, rows: 2)
    // A linked word, then the first half of "hello" on its way to the clipboard.
    terminal.write("\(esc)]8;id=a;https://a.io\u{7}word\(esc)]8;;\u{7}\(esc)]52;c;aGVs")
    let copy = terminal.snapshot()
    // The next write would copy a sequence the copy shared, so the copy forgets it.
    #expect(copy.parser.state == .ground && copy.parser.payload.bytes.isEmpty)
    #expect(!terminal.parser.payload.bytes.isEmpty)
    #expect(copy.link(for: copy.rows[0][0].style) == Terminal.Link(id: "a", uri: "https://a.io"))
    terminal.write("bG8=\u{7}")
    #expect(terminal.events.copiedText == "hello")
    // The terminal still knows the link by its id, so the word it links again keeps its number.
    terminal.write("\(esc)]8;id=a;https://a.io\u{7}more\(esc)]8;;\u{7}")
    #expect(terminal.rows[0][4].style.link == copy.rows[0][0].style.link)
}

@Test func fullResetRedrawsEveryRowOnAFreshNormalScreen() {
    var terminal = Terminal(columns: 4, rows: 2, "A\r\nB\r\nC\(esc)[?1049h\(esc)[?1000hALT")
    let before = terminal.snapshot()
    terminal.write("\(esc)c")
    let reset = terminal.snapshot()
    #expect(!reset.isAlternate)
    #expect(reset.history.isEmpty)
    #expect(reset.rows.map(\.text) == ["", ""])
    #expect(reset.modes.mouseTracking == .off)
    // A renderer that caches rows by generation must not reuse anything drawn before the reset.
    let drawn = before.rows.map(\.generation).max() ?? 0
    #expect(reset.rows.allSatisfy { $0.generation > drawn })
}

@Test func switchingPaletteReusesStyledCellsAndPreservesPreviousFrame() {
    var terminal = Terminal(columns: 4, rows: 2, "A\(esc)[31mB\(esc)[38;2;12;34;56mC")
    let previous = terminal.snapshot()
    let original = previous.palette
    var ansi = original.ansi
    ansi.swapAt(0, 1)
    let custom = Terminal.Palette(foreground: original.background, background: original.foreground, ansi: ansi)
    terminal.palette = custom
    let changed = terminal.snapshot()
    #expect(changed.palette == custom)
    #expect(previous.palette == .default)
    #expect(previous.generation != changed.generation)
    #expect(previous.rows.map(\.generation) == changed.rows.map(\.generation))
    #expect(changed.rows[0][0].style.foreground == .default)
    #expect(changed.rows[0][1].style.foreground == .indexed(1))
    #expect(changed.rows[0][2].style.foreground == .rgb(12, 34, 56))
    let sharedCells = previous.rows[0].cells.withUnsafeBufferPointer { old in
        changed.rows[0].cells.withUnsafeBufferPointer { new in old.baseAddress == new.baseAddress }
    }
    #expect(sharedCells)
    terminal.palette = custom
    #expect(terminal.snapshot().generation == changed.generation)
}

@Test func recycledAndErasedRowsLeaveEarlierCopiesIntact() {
    var terminal = Terminal(columns: 4, rows: 2)
    let limit = terminal.history.limit
    // The oldest line ends in a combining mark, so its row carries a cluster in its second column.
    let lines = ["ae\u{301}"] + (1...(limit + 1)).map(String.init)
    terminal.write(lines.joined(separator: "\r\n"))
    let full = terminal.snapshot()

    // A line feed evicts the oldest history row and reuses it as the new bottom row.
    terminal.write("\r\nX")
    let recycled = terminal.snapshot()
    #expect(recycled.history.first?.text == "1")
    #expect(recycled.rows.map(\.text) == ["\(limit + 1)", "X"])
    #expect(recycled.rows[1][1] == Terminal.Cell(text: "", width: 1, style: .init()))
    #expect(recycled.rows[1].generation != full.rows[1].generation)

    terminal.write("\(esc)[41m\(esc)[2J")
    let erased = terminal.snapshot()
    #expect(erased.rows.map(\.text) == ["", ""])
    #expect(erased.rows.allSatisfy { row in (0..<4).allSatisfy { row[$0].style.background == .indexed(1) } })

    #expect(full.history.map(\.text) == Array(lines.prefix(limit)))
    #expect(full.rows.map(\.text) == ["\(limit)", "\(limit + 1)"])
    #expect(recycled.rows[1].text == "X")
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

@Test func scrollRegionsReuseRowsAndLeaveEarlierCopiesIntact() {
    var terminal = Terminal(columns: 3, rows: 4)
    // Rows two through four scroll. The second row's combined glyph is a cluster that must not outlive its line.
    terminal.write("top\r\ne\u{301}\r\nb\r\nc\(esc)[2;4r")
    let full = terminal.snapshot()

    // A line feed at the bottom margin rotates the second row down to the bottom, cleared.
    terminal.write("\(esc)[4;1H\(esc)[41m\n")
    let scrolled = terminal.snapshot()
    #expect(scrolled.rows.map(\.text) == ["top", "b", "c", ""])
    var red = Terminal.Style()
    red.background = .indexed(1)
    #expect((0..<3).allSatisfy { scrolled.rows[3][$0] == Terminal.Cell(text: "", width: 1, style: red) })
    #expect(scrolled.rows[1].generation == full.rows[2].generation)
    #expect(scrolled.rows[3].generation != full.rows[1].generation)

    // A reverse index at the top margin rotates the red bottom row up, cleared in the default style.
    terminal.write("\(esc)[2;1HM\(esc)[2;1H\(esc)[0m\(esc)M")
    let reversed = terminal.snapshot()
    #expect(reversed.rows.map(\.text) == ["top", "", "M", "c"])
    #expect((0..<3).allSatisfy { reversed.rows[1][$0] == Terminal.Cell(text: "", width: 1, style: .init()) })

    #expect(full.rows.map(\.text) == ["top", "e\u{301}", "b", "c"])
    #expect(scrolled.rows.map(\.text) == ["top", "b", "c", ""])
}

@Test func scrollRegionsThatCrossTheEndOfTheRowRingKeepScreenOrder() {
    var terminal = Terminal(columns: 3, rows: 5)
    // Three full-screen scrolls leave the second through fifth rows spanning the end of the row ring.
    terminal.write("a\r\nb\r\nc\r\nd\r\ne\r\nf\r\ng\r\nh\(esc)[2;5r")
    let full = terminal.snapshot()

    terminal.write("\(esc)[3T")
    #expect(terminal.snapshot().rows.map(\.text) == ["d", "", "", "", "e"])
    terminal.write("\(esc)[5;1H\ni")
    #expect(terminal.snapshot().rows.map(\.text) == ["d", "", "", "e", "i"])
    terminal.write("\(esc)[2;1H\(esc)[3M")
    #expect(terminal.snapshot().rows.map(\.text) == ["d", "i", "", "", ""])
    #expect(full.rows.map(\.text) == ["d", "e", "f", "g", "h"])
}

@Test func synchronizedOutputKeepsParsingAndAnswersQueriesBeforeRelease() throws {
    var terminal = Terminal(columns: 8, rows: 2)
    let start = "\(esc)[?2026h", end = "\(esc)[?2026l"
    let visible = terminal.snapshot()
    #expect(visible.modes.synchronizedOutputID == nil)

    // The terminal advances the grid and returns CPR while synchronized output is active.
    #expect(terminal.write(start + "A\(esc)[6n") == "\(esc)[1;2R")
    let first = terminal.snapshot()
    let batch = try #require(first.modes.synchronizedOutputID)
    terminal.write("B")
    #expect(terminal.snapshot().modes.synchronizedOutputID == batch)
    #expect(terminal.text(inRow: 0) == "AB")
    #expect(visible.rows[0].text.isEmpty)
    #expect(first.rows[0].text == "A")

    // A repeat begin is a new token for a presenter whose previous hold may already have timed out.
    terminal.write(start + "C")
    let repeated = try #require(terminal.snapshot().modes.synchronizedOutputID)
    #expect(repeated != batch)
    terminal.write(end)
    let released = terminal.snapshot()
    #expect(released.modes.synchronizedOutputID == nil)
    #expect(released.rows[0].text == "ABC")
}

@Test func rowsKeepEveryStyleWhileTheirStyleListsAreCompacted() {
    var terminal = Terminal(columns: 4, rows: 2)
    func style(_ index: Int) -> Terminal.Style {
        var style = Terminal.Style()
        style.foreground = .rgb(UInt8(index), 255, 0)
        style.background = .indexed(UInt8(255 - index))
        style.bold = true
        style.strikethrough = index.isMultiple(of: 2)
        return style
    }
    func write(_ index: Int, at column: Int) {
        let strike = index.isMultiple(of: 2) ? 9 : 29
        terminal.write("\(esc)[1;\(column)H\(esc)[1;\(strike);38;2;\(index);255;0;48;5;\(255 - index)mX")
    }
    // The last three columns take a new style on every write, so the row's list fills and is
    // compacted several times while the first column keeps one style from the middle of the list.
    for index in 0..<12 { write(index, at: index % 3 + 2) }
    write(99, at: 1)
    let earlier = terminal.snapshot()
    for index in 12..<40 { write(index, at: index % 3 + 2) }
    let row = terminal.snapshot().rows[0]
    #expect((0..<4).map { row[$0].style } == [99, 39, 37, 38].map(style))
    #expect((0..<4).map { earlier.rows[0][$0].style } == [99, 9, 10, 11].map(style))
}

@Test func aRowWithMoreStylesThanItsCellsNameKeepsEveryStyleThroughResizeAndReplay() {
    // A cell names one of 510 styles in its row, so a row of 600 colors keeps the last ones in its overflow. Half
    // blocks between the letters print the way an image does.
    var terminal = Terminal(columns: 600, rows: 3)
    let colors = (0..<600).map { Terminal.Color.rgb(UInt8($0 % 256), UInt8($0 / 256), 7) }
    let cells = (0..<600).map { "\(esc)[38;2;\($0 % 256);\($0 / 256);7m\($0 % 2 == 0 ? "x" : "▀")" }
    terminal.write(cells.joined() + "\(esc)[m\r\n")
    func written(_ terminal: Terminal) -> [Terminal.Color] {
        let snapshot = terminal.snapshot()
        return (snapshot.history + snapshot.rows).flatMap { row in
            (0..<row.columns).compactMap { row[$0].text.isEmpty ? nil : row[$0].style.foreground }
        }
    }
    #expect(written(terminal) == colors)
    // Narrowing wraps the line into two rows, and widening joins them again.
    terminal.resize(to: .init(columns: 300, rows: 3))
    #expect(written(terminal) == colors)
    terminal.resize(to: .init(columns: 600, rows: 3))
    #expect(written(terminal) == colors)
    var replayed = Terminal(resuming: terminal)
    #expect(written(replayed) == colors)
    // An inserted blank moves every cell, and the overflowed styles move with theirs.
    replayed.write("\(esc)[1;1H\(esc)[@")
    #expect(written(replayed) == Array(colors.dropLast()))
}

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

@Test func cursorBlinkHoldsOnlyTheStyleTheProgramChose() {
    var terminal = Terminal(columns: 4, rows: 1)
    func blink(after bytes: String) -> Bool? {
        terminal.write(bytes)
        return terminal.snapshot().modes.cursorBlinkOverride
    }
    #expect(blink(after: "") == nil)
    // DECSET 12 sets only the blink beneath a style, so a shell's cnorm can't make a cursor steady.
    #expect(blink(after: "\(esc)[?12l") == nil)
    #expect(blink(after: "\(esc)[2 q\(esc)[?12h") == false)
    #expect(blink(after: "\(esc)[5 q\(esc)[?12l") == true)
    #expect(blink(after: "\(esc)[0 q") == nil)
    #expect(blink(after: "\(esc)[6 q\(esc)c") == nil)
}

@Test func aRowStaysAtSixtyFourBytes() {
    // Row's padding keeps it at 64 bytes, so a field that grows it fails here rather than slowing every scroll.
    #expect(MemoryLayout<Terminal.Row>.stride == 64)
}

@Test func aQuadKeepsTheLayoutWebGLUploads() {
    // The browser's view copies a frame's quads to WebGL as they lie in memory, so a reordered or padded field
    // fails here rather than in the browser.
    let fields: [PartialKeyPath<Quad>] = [\.x, \.y, \.width, \.height, \.paint, \.material, \.effects, \.glyph]
    #expect(fields.map { MemoryLayout<Quad>.offset(of: $0) } == [0, 4, 8, 12, 16, 20, 24, 28])
    #expect(MemoryLayout<Quad>.stride == 32)
}
