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
