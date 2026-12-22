import Testing
import ThrushCore
import ThrushFixtures

@Test(arguments: Recording.names)
func serializedCheckpointsRestoreTheRecordedScreen(_ name: String) throws {
    try checkSerialization(Recording.load(named: name))
}

@Test func serializedHandsetVimRestoresBothBuffers() throws {
    try checkSerialization(Recording.load(named: "vim-resume", subdirectory: "recordings/phone"))
}

private func checkSerialization(_ fixture: Recording) throws {
    var original = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
    var resumed = original
    for (index, event) in fixture.events.enumerated() {
        event.applyReady(to: &original)
        event.applyReady(to: &resumed)
        if let size = event.resize {
            original.resize(to: .init(columns: size.columns, rows: size.rows))
            resumed.resize(to: original.size)
        }
        if let palette = event.palette { original.palette = palette; resumed.palette = palette }
        _ = original.write(event.bytes)
        _ = resumed.write(event.bytes)
        guard let expected = event.checkpoint else { continue }
        // This checkpoint sees all subsequent output on the previous reconstruction.
        try check(resumed, against: expected, "\(fixture.name) #\(index) continued")
        resumed = Terminal(size: original.size, palette: original.palette)
        // A restored focus mode answers with the new host's focus, which starts out.
        let reply = resumed.write(original.replay())
        #expect(reply == (original.modes.sendFocus ? Array("\u{1b}[O".utf8) : []))
        try check(resumed, against: expected, "\(fixture.name) #\(index) fresh")
    }
}

private func check(_ terminal: Terminal, against expected: Checkpoint, _ context: String) throws {
    let differences = Checkpoint(terminal, name: expected.name, includesHistory: true).differences(from: expected)
    if let first = differences.first { throw ReplayFailure("\(context): \(first)") }
}

private struct ReplayFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@Test func continuedPrintingAfterReplay() {
    let e = "\u{1b}"
    let cases = [
        (6, "ABCD" + e + "[2G" + e + "[4hX", "Y"),
        (4, "ABCq" + e + "(0", "q"),
        (4, "ABCD" + e + "[0m", "\u{0301}"),
        (4, "ABCD", "\u{0301}E"),
        (4, "ab" + e + "[0m\u{0301}", "XY"),
        (6, e + "(0" + e + "7" + e + "(B" + e + "8", "\u{0f}q"),
        (6, e + "[?47h" + e + "[2;3H" + e + "7" + e + "[?47l", e + "[?47h" + e + "8Z"),
        (6, e + "[" + String(repeating: "0;", count: 32), "31mZ"),
        (6, e + "]2;title", " end\u{07}Z"),
        (6, e + "]52;c;aGVs", "bG8=\u{07}Z"),
        (6, e + "]7;file://mac/a%20", "b\u{07}Z"),
        (6, e + "]9;4;1;30\u{07}" + e + "]9;4;", "2\u{07}Z"),
        (6, e + "]7;file://mac/a\u{07}" + e + "]9;4;3\u{07}", "Z"),
        (6, e + "]22;ew-resize\u{07}", "Z"),
        (6, e + "]22;ew-res", "ize\u{07}Z"),
        (6, e + "[38:2::1:2", ":3mZ"),
        (6, e + "]4;16;?;2", ";?\u{07}Z"),
        (6, e + "]4;1;#12", "34\u{07}" + e + "]4;1;?\u{07}Z"),
        (6, e + "]10;#111;#2", "22;?\u{07}" + e + "]10;?\u{07}Z"),
        (6, e + "]4;1;#123\u{07}" + e + "]104;", "1\u{07}" + e + "]4;1;?\u{07}Z"),
        (6, e + "[2;3r" + e + "[?6h" + e + "[1;2HAB", e + "[6n" + e + "[2;1HZ" + e + "[3AY"),
        (4, e + "[2;3r" + e + "[?6h" + e + "[2;1HABCD", "EF" + e + "[6n"),
        (4, e + "[2;3r" + e + "[?6h" + e + "[2;1HABCD", "\u{0301}E" + e + "[6n"),
        (6, e + "[2;3r" + e + "[?6h" + e + "(0" + e + "7" + e + "(B" + e + "8", "q" + e + "[6n"),
        (6, e + "[2;3r" + e + "[?6h" + e + "[2;2HM" + e + "[?1049h" + e + "[2;2HA",
         e + "[6n" + e + "[?1049l" + e + "[6nZ"),
        (6, e + "[?1049h" + e + "[2;3r" + e + "[?6h" + e + "[1;3HQ",
         e + "[6n" + e + "[?1049l" + e + "[6n" + e + "[HZ"),
        (6, "ab", e + "[2bZ"),
        (6, "ab" + e + "[", "2bZ"),
        (6, "ab" + e, "[2bZ"),
        (6, "a\u{0301}", e + "[2bZ"),
        (6, "ab" + e + "[1m", "\u{0301}Z"),
        (6, "ab" + e + "[1m", e + "[2bZ"),
        (6, "ab" + e + "[1<2m", e + "[2bZ"),
        (6, "ab" + e + "[1<2m", "\u{0301}Z"),
        (6, "ab\u{9b}", "2bZ"),
        (4, "ABCD" + e + "[", "2b"),
        (4, e + "[?", "7lABCDEF"),
        (6, e + "[>1u" + e + "[>5u" + e + "[?1049h" + e + "[>4u" + e + "[?1049l",
         e + "[?u" + e + "[<u" + e + "[?u" + e + "[?1049h" + e + "[?u" + e + "[<u" + e + "[?uZ"),
        (6, e + "[>1u" + e + "[?1049h" + e + "[=5u", e + "[?u" + e + "[?1049l" + e + "[?u" + e + "[<u" + e + "[?uZ"),
        (5, e + "[1;5Ht" + e + "[m\u{0301}", "Z"),
        (6, e + "(0q", "\u{0301}" + e + "[2bZ"),
        (6, e + "[?7l" + e + "[1;5H界界", e + "[?7hZ"),
        (4, "a\r\n\n" + e + "[42m" + e + "[3;4H界" + e + "[m" + e + "[K", "Z"),
    ]
    for (cols, prefix, suffix) in cases {
        assertContinuation(.init(columns: cols, rows: 3), prefix: Array(prefix.utf8), suffix: Array(suffix.utf8))
    }
    for bytes in ["é", "\u{800}", "\u{d7ff}", "界", "🐥", "\u{10ffff}"].map({ Array($0.utf8) }) {
        for split in 1..<bytes.count {
            assertContinuation(.init(columns: 8, rows: 3), prefix: Array(bytes.prefix(split)),
                               suffix: Array(bytes.dropFirst(split)))
        }
    }
}

/// A resize keeps the run of text only where printing could have left it, so a mark and REP after
/// the resize continue the same way in the resumed terminal.
@Test func continuedPrintingAfterResize() {
    let e = "\u{1b}"
    let cases: [(columns: Int, prefix: String, resized: Terminal.Size)] = [
        (6, e + "[1;4H界", .init(columns: 5, rows: 3)),
        (10, e + "[44mabcdefgh" + e + "[mxy", .init(columns: 5, rows: 3)),
        (10, e + "[1;8H" + e + "[31mxy" + e + "[mz", .init(columns: 6, rows: 3)),
        (20, "abc" + e + "(0q", .init(columns: 4, rows: 3)),
        (20, e + "[2;1H" + e + "[41m" + String(repeating: "R", count: 19) + e + "[m" + e + "[3;1H"
            + String(repeating: "q", count: 90) + e + "[1;1Habc", .init(columns: 30, rows: 6)),
    ]
    for (columns, prefix, resized) in cases {
        assertContinuation(.init(columns: columns, rows: resized.rows), prefix: Array(prefix.utf8),
                           resizedTo: resized, suffix: Array(("\u{0301}" + e + "[2bZ").utf8))
    }
}

/// A resumed terminal keeps the rows of a prompt the shell redraws through a resize, as the live one does.
@Test func aPromptTheShellRedrawsResizesAlikeAfterReplay() {
    let prompt = "out\r\n\u{1b}]133;A;redraw=1\u{7}info-line\r\n% "
    assertContinuation(.init(columns: 12, rows: 5), prefix: Array(prompt.utf8),
                       thenResizedTo: .init(columns: 6, rows: 5), suffix: Array("x".utf8))
}

/// A terminal keeps only the tab stops on its screen, as a resumed one does, so the two continue the
/// default interval from the same stop when they widen.
@Test func tabStopsWidenAlikeAfterReplay() {
    let e = "\u{1b}"
    let stops = e + "[3g" + [11, 21, 31].map { e + "[\($0)G" + e + "H" }.joined()
    assertContinuation(.init(columns: 40, rows: 3), prefix: Array(stops.utf8), resizedTo: .init(columns: 20, rows: 3),
                       thenResizedTo: .init(columns: 40, rows: 3), suffix: Array("\r\t\t\tZ".utf8))
    assertContinuation(.init(columns: 20, rows: 3), prefix: Array((String(repeating: "x", count: 20) + e + "H").utf8),
                       thenResizedTo: .init(columns: 40, rows: 3), suffix: Array("\r\t\t\tZ".utf8))
}

/// A replay restores the cursor a program chose and nothing more, so until a program chooses a shape, a resumed
/// client draws its own view's, as the live one does.
@Test func aReplayRestoresOnlyTheCursorAProgramChose() {
    let cases: [(String, Terminal.CursorShape?, Bool?)] = [
        ("", nil, nil), ("6 q", .bar, false), ("3 q", .underline, true), ("2 q\u{1b}[0 q", nil, nil),
        ("8 q", nil, false), ("5 q\u{1b}[7 q", .bar, true),
    ]
    for (style, shape, blink) in cases {
        var original = Terminal(size: .init(columns: 8, rows: 2))
        if !style.isEmpty { _ = original.write(("\u{1b}[" + style).utf8) }
        #expect(original.modes.cursorShape == shape && original.modes.cursorBlinkOverride == blink, "\(style)")
        var resumed = Terminal(size: original.size)
        _ = resumed.write(original.replay())
        #expect(resumed.modes.cursorShape == shape && resumed.modes.cursorBlinkOverride == blink, "\(style)")
    }
}

/// A saved cursor on a row a shorter screen drops moves onto its last row, on either screen and whichever one
/// shows, as a resumed terminal's does. So the two restore it alike when they grow again.
@Test func savedCursorsStayOnAShorterScreen() {
    let e = "\u{1b}"
    let cases = [
        (e + "[?47h" + e + "[4;9H" + e + "7" + e + "[?47l", e + "[?47h" + e + "8Z"),
        (e + "[?47h" + e + "[5;9H" + e + "7" + e + "[H", e + "8Z"),
        (e + "[5;9H" + e + "7" + e + "[H", e + "8Z"),
    ]
    for (prefix, suffix) in cases {
        assertContinuation(.init(columns: 10, rows: 6), prefix: Array(prefix.utf8), resizedTo: .init(columns: 6, rows: 3),
                           thenResizedTo: .init(columns: 10, rows: 6), suffix: Array(suffix.utf8))
    }
}

/// An erase or scroll can leave the cursor at the pending wrap over a blank, and DECSC and HTS can act
/// there. A resumed terminal reaches the pending wrap without changing the row, so it continues alike.
@Test func pendingWrapOverBlankSurvivesReplay() {
    let e = "\u{1b}"
    let cases: [(prefix: String, widened: Bool, suffix: String)] = [
        ("abcdef" + e + "[41m" + e + "[2K" + e + "[m", false, "Z"),
        ("abc\r\nuvwxyz" + e + "[T", false, "Z"),
        (e + "[?1049habcdef" + e + "[41m" + e + "[2K" + e + "[m", false, "Z"),
        ("abcdef" + e + "[?47h", false, "Z"),
        ("abcdef" + e + "[44m" + e + "[2K" + e + "7" + e + "[m" + e + "[H", true, e + "8Z"),
        (e + "[?47h" + e + "[1;6Hx" + e + "7" + e + "[?47l", true, e + "[?47h" + e + "8Z"),
        (e + "[1;6Hx" + e + "H" + e + "[2K", true, "\r\tZ"),
    ]
    for (prefix, widened, suffix) in cases {
        assertContinuation(.init(columns: 6, rows: 3), prefix: Array(prefix.utf8),
                           thenResizedTo: widened ? .init(columns: 12, rows: 3) : nil, suffix: Array(suffix.utf8))
    }
}

/// Printing over half of a wide character, or inserting cells inside one, blanks both halves, and a wide
/// character that wraps blanks the last column it skips. A replay redraws an empty cell by erasing it, so the
/// blanks take only the pen's background, as erasing does, and a resumed terminal draws them the same way. A
/// narrower screen that cuts a wide character keeps its background.
@Test func leftoverHalvesSurviveReplay() {
    let e = "\u{1b}"
    let cases = [
        (6, e + "[4m界" + e + "[2Ga"),
        (6, e + "[4m界" + e + "[2Ga" + e + "[2G" + e + "[m" + e + "[X"),
        (6, e + "[1;5H" + e + "[4m界" + e + "[1;5H" + e + "[7mb"),
        (8, e + "[4m界" + e + "[2G" + e + "[31ma" + e + "[2G界" + e + "[3G" + e + "[7mb"),
        (6, e + "[4;41m界" + e + "[m" + e + "[2G" + e + "[@"),
        (6, e + "[4;41m界" + e + "[m" + e + "[2G" + e + "[@" + e + "[1Gz"),
        (6, e + "[1;6H" + e + "[4;41m界" + e + "[m" + e + "[M"),
    ]
    for (columns, prefix) in cases {
        assertContinuation(.init(columns: columns, rows: 3), prefix: Array(prefix.utf8), suffix: Array("Z".utf8))
    }
    assertContinuation(.init(columns: 6, rows: 3), prefix: Array((e + "[?1049h" + e + "[1;5H" + e + "[4;41m界" + e + "[m").utf8),
                       resizedTo: .init(columns: 5, rows: 3), suffix: Array("\r\nZ".utf8))
}

/// With autowrap off, a wide character that doesn't fit at the last column is dropped, and a combining mark
/// after it meets the cell before the cursor. Over a blank the mark is dropped too, so the blank stays as it
/// was wherever it moves, and a resumed terminal holds the same cells.
@Test func marksOverABlankAreDropped() {
    let e = "\u{1b}"
    let dropped = e + "[?7l" + e + "[1;6H✓界\u{0301}\u{200D}" + e + "[?7h"
    var terminal = Terminal(size: .init(columns: 6, rows: 3))
    _ = terminal.write(Array(dropped.utf8))
    let row = terminal.snapshot().rows[0]
    #expect(row[4] == row[0] && row[5].text == "✓")
    let cases: [(columns: Int, prefix: String, resized: Int?)] = [
        (6, dropped, nil),
        (6, dropped + e + "[H" + e + "[2P", nil),
        (6, dropped + e + "[H" + e + "[@", nil),
        (6, dropped + e + "[H" + e + "[2P" + dropped, nil),
        (6, dropped, 9),
        (5, e + "[?7l" + e + "[1;4H" + e + "[41m" + e + "[X" + e + "[m" + e + "[5G界\u{0301}", nil),
    ]
    for (columns, prefix, resized) in cases {
        assertContinuation(.init(columns: columns, rows: 3), prefix: Array(prefix.utf8),
                           resizedTo: resized.map { .init(columns: $0, rows: 3) }, suffix: Array("\u{0302}Z".utf8))
    }
}

/// Writes `prefix`, optionally resizes, resumes a second terminal from the replay and optionally resizes
/// both, then writes `suffix` to both and expects the same screen, cursor, modes and replies.
private func assertContinuation(_ size: Terminal.Size, prefix: [UInt8], resizedTo resized: Terminal.Size? = nil,
                                thenResizedTo later: Terminal.Size? = nil, suffix: [UInt8]) {
    var before = Terminal(size: size)
    _ = before.write(prefix)
    if let resized { before.resize(to: resized) }
    var resumed = Terminal(size: before.size)
    #expect(resumed.write(before.replay()).isEmpty)
    if let later { before.resize(to: later); resumed.resize(to: later) }
    #expect(before.write(suffix) == resumed.write(suffix))
    let a = before.snapshot(), b = resumed.snapshot()
    #expect(a.cursorColumn == b.cursorColumn && a.cursorRow == b.cursorRow)
    #expect(a.modes == b.modes && before.title == resumed.title && before.copiedText == resumed.copiedText)
    #expect(before.workingDirectory == resumed.workingDirectory && before.progress == resumed.progress)
    #expect(before.pointerShape == resumed.pointerShape)
    #expect(a.programColors == b.programColors)
    for row in 0..<a.size.rows {
        for col in 0..<a.size.columns { #expect(a.rows[row][col] == b.rows[row][col]) }
    }
}

@Test func aReplaySetsTheTitleWorkingDirectoryAndProgressEvenWithoutThem() {
    let e = "\u{1b}"
    var client = Terminal(size: .init(columns: 4, rows: 2))
    _ = client.write((e + "]2;old\u{07}" + e + "]7;file://mac/old\u{07}" + e + "]9;4;1;50\u{07}").utf8)
    #expect(client.write(Terminal(size: client.size).replay()).isEmpty)
    #expect(client.title.isEmpty && client.workingDirectory.isEmpty && client.progress == nil)
}

@Test func programColorsOutliveThemeChangesAndResumes() {
    let e = "\u{1b}"
    let sets = Array((e + "]4;1;#102030\u{07}" + e + "]11;rgb:40/50/60\u{07}").utf8)
    let query = Array((e + "]4;1;?;2;?\u{07}" + e + "]10;?;?;?\u{07}").utf8)
    var ansi = Terminal.Palette.default.ansi
    ansi[1] = .init(red: 0xaa, green: 0, blue: 0)
    ansi[2] = .init(red: 0, green: 0xaa, blue: 0)
    let theme = Terminal.Palette(foreground: .init(red: 0x11, green: 0x11, blue: 0x11),
                                 background: .init(red: 0xee, green: 0xee, blue: 0xee), ansi: ansi)
    let cursor = Terminal.RGB(red: 0x12, green: 0x34, blue: 0x56)
    var server = Terminal(size: .init(columns: 4, rows: 2))
    var client = Terminal(size: server.size)
    _ = server.write(sets)
    _ = client.write(sets)
    let before = client.snapshot()
    #expect(client.write(query).count > 0)
    #expect(client.snapshot().generation == before.generation)
    // A query answers with the theme in place when it ends.
    #expect(client.write(Array((e + "]10;?").utf8)).isEmpty)
    client.palette = theme
    client.cursorColor = cursor
    #expect(String(decoding: client.write([0x07]), as: UTF8.self) == e + "]10;rgb:1111/1111/1111" + e + "\\")
    #expect(client.snapshot().generation != before.generation)
    #expect(client.snapshot().programColors == before.programColors)
    let reply = client.write(query)
    #expect(String(decoding: reply, as: UTF8.self) == [
        "]4;1;rgb:1010/2020/3030", "]4;2;rgb:0000/aaaa/0000",
        "]10;rgb:1111/1111/1111", "]11;rgb:4040/5050/6060", "]12;rgb:1212/3434/5656",
    ].map { e + $0 + e + "\\" }.joined())
    var resumed = Terminal(size: server.size, palette: theme, cursorColor: cursor)
    #expect(resumed.write(server.replay()).isEmpty)
    #expect(resumed.programColors == client.programColors)
    #expect(resumed.write(query) == reply)
}

@Test func appearanceReportsFollowMode2031ThroughResetsAndResumes() {
    let e = "\u{1b}"
    let dark = e + "[?997;1n", light = e + "[?997;2n"
    func reply(_ terminal: inout Terminal, _ text: String) -> String {
        String(decoding: terminal.write(Array(text.utf8)), as: UTF8.self)
    }
    // A terminal whose app hasn't chosen a theme leaves the question unanswered.
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    #expect(reply(&terminal, e + "[?996n" + e + "[?2031$p") == e + "[?2031;2$y")
    terminal.appearance = .dark
    #expect(reply(&terminal, e + "[?996n") == dark)
    #expect(terminal.encode(.appearance(.light)).isEmpty)

    // Setting the mode reports nothing. The program asks, then hears each change.
    #expect(reply(&terminal, e + "[?2031h").isEmpty)
    #expect(reply(&terminal, e + "[?2031$p" + e + "[?996n") == e + "[?2031;1$y" + dark)
    #expect(String(decoding: terminal.encode(.appearance(.light)), as: UTF8.self) == light)

    // A resumed shell keeps asking, and a new shell starts with the app's appearance.
    var resumed = Terminal(size: terminal.size)
    resumed.appearance = .light
    #expect(resumed.write(terminal.replay()).isEmpty)
    #expect(resumed.modes.reportAppearance)
    terminal.startNewShell(at: terminal.size)
    #expect(!terminal.modes.reportAppearance && terminal.appearance == .dark)

    // DECSTR keeps the reports, as Ghostty does, and RIS ends them but still knows the theme.
    _ = terminal.write(Array((e + "[?2031h" + e + "[!p").utf8))
    #expect(terminal.modes.reportAppearance)
    #expect(reply(&terminal, e + "c" + e + "[?2031$p" + e + "[?996n") == e + "[?2031;2$y" + dark)
    #expect(terminal.encode(.appearance(.light)).isEmpty)
}

/// Each host records focus and the theme the same way, and sends a report only when one changes.
@Test func focusAndThemeReportOnlyChanges() {
    let e = "\u{1b}"
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    // The app's theme decides the appearance, whatever background the program set.
    _ = terminal.write(Array((e + "[?1004h" + e + "[?2031h" + e + "]11;#ffffff\u{7}").utf8))
    func sent(_ report: Terminal.Input?) -> String {
        report.map { String(decoding: terminal.encode($0), as: UTF8.self) } ?? "nothing"
    }
    #expect(sent(terminal.setFocused(false)) == "nothing")
    #expect(sent(terminal.setFocused(true)) == e + "[I" && terminal.isFocused)
    #expect(sent(terminal.setFocused(true)) == "nothing")

    let black = Terminal.RGB(red: 0, green: 0, blue: 0), white = Terminal.RGB(red: 255, green: 255, blue: 255)
    let ansi = Array(repeating: black, count: 16)
    let dark = Terminal.Palette(foreground: white, background: .init(red: 30, green: 30, blue: 30), ansi: ansi)
    #expect(sent(terminal.setPalette(dark, cursor: white)) == e + "[?997;1n")
    // A new cursor or another dark background changes the colors and reports nothing.
    #expect(sent(terminal.setPalette(.init(foreground: white, background: black, ansi: ansi), cursor: black)) == "nothing")
    #expect(terminal.palette.background == black && terminal.cursorColor == black)
    #expect(sent(terminal.setPalette(.init(foreground: black, background: white, ansi: ansi), cursor: black)) == e + "[?997;2n")
    #expect(terminal.appearance == .light)
}

/// A resumed client can apply kitty flags ThrushCore doesn't, keep a program's colors through a reset,
/// or have fewer rows. The replay hands on every flag the program pushed, restores the theme's colors
/// before setting the program's, and leaves out the blank rows a shorter client would scroll by.
@Test func replaySuitsAClientThatDiffers() {
    let e = "\u{1b}"
    var terminal = Terminal(size: .init(columns: 8, rows: 6))
    let reply = terminal.write(Array((e + "[>3u" + e + "]11;#000000\u{07}hi" + e + "[?u").utf8))
    #expect(reply == Array((e + "[?1u").utf8))
    let replay = String(decoding: terminal.replay(), as: UTF8.self)
    #expect(replay.contains(e + "[>3u"))
    #expect(replay.contains(["]104", "]110", "]111", "]112", "]11;rgb:00/00/00"].map { e + $0 + "\u{7}" }.joined()))
    var shorter = Terminal(size: .init(columns: 8, rows: 3))
    _ = shorter.write(terminal.replay())
    #expect(shorter.snapshot().rows[0].text == "hi")
}

/// A replay writes each style as what it adds, with the 16 colors in their short forms. A style that
/// turns anything off starts over from 0, since 22 turns off bold and dim together.
@Test func replayWritesEachStyleAsWhatItAdds() {
    let changes = [
        ("1", "1"), ("2", "2"), ("22;2", "0;2"), ("1", "1"), ("22;1", "0;1"), ("0;31", "0;31"), ("32", "32"),
        ("39", "0"), ("4:3", "4:3"), ("4", "4"), ("24", "0"), ("91;44", "91;44"),
        ("38;5;16;58;5;3", "38;5;16;58;5;3"), ("7", "7"), ("27", "0;38;5;16;44;58;5;3"),
    ]
    let text = changes.enumerated().map { "\u{1b}[\($1.0)m" + String(UnicodeScalar(UInt8(97 + $0))) }.joined()
    let replay = checkReplay(of: text, columns: 20)
    // The row also holds the saved cursor, whose default style is stored before the pen returns.
    let saved = ["0", "38;5;16;44;58;5;3"]
    #expect(replay.matches(of: /\x1B\[([0-9;:]*)m/).map { String($0.1) } == changes.map(\.1) + saved)

    // Turning off any one rendition keeps the others.
    for off in ["22", "23", "24", "25", "27", "28", "29", "55", "39", "49", "59"] {
        checkReplay(of: "\u{1b}[1;2;3;4;5;7;8;9;53;31;42;58;5;3mA\u{1b}[\(off)mB", columns: 4)
    }
}

@discardableResult
private func checkReplay(of text: String, columns: Int) -> String {
    var original = Terminal(size: .init(columns: columns, rows: 2))
    _ = original.write(Array(text.utf8))
    let replay = original.replay()
    var resumed = Terminal(size: original.size)
    _ = resumed.write(replay)
    // One more character shows the pen each continues with.
    let styles = { (terminal: inout Terminal) in
        _ = terminal.write(Array("Z".utf8))
        let row = terminal.snapshot().rows[0]
        return (0..<columns).map { row[$0].style }
    }
    #expect(styles(&resumed) == styles(&original), "\(text.debugDescription)")
    return String(decoding: replay, as: UTF8.self)
}

@Test func partialRequestsGetTheSameAnswerAfterReplay() {
    let e = "\u{1b}"
    let cases = [
        (e + "[1m" + e + "P$", "qm" + e + "\\", e + "P1$r0;1m" + e + "\\"),
        (e + "P1;2$qm", e + "\\", e + "P1$r0m" + e + "\\"),
        (e + "P$qm\u{07}", e + "\\", e + "P0$r" + e + "\\"),
        (e + "P+q544e", e + "\\", ""),
        (e + "P+q4d", "73" + e + "\\", e + "P1+r4d73=1B5D35323B25703125733B257032257307" + e + "\\"),
    ]
    for (prefix, suffix, reply) in cases {
        var original = Terminal(size: .init(columns: 6, rows: 3))
        _ = original.write(Array(prefix.utf8))
        var resumed = Terminal(size: original.size)
        #expect(resumed.write(original.replay()).isEmpty)
        #expect(String(decoding: original.write(Array(suffix.utf8)), as: UTF8.self) == reply)
        #expect(String(decoding: resumed.write(Array(suffix.utf8)), as: UTF8.self) == reply)
    }
}

@Test(arguments: [("\u{1b}]10;?;?;", 4, "!\u{07}"), ("\u{1b}P$q", 0, "!\u{1b}\\")])
func partialControlStringsKeepTheirLengthLimit(start: String, length: Int, end: String) {
    // The start is filled to exactly the limit, so one more character makes it overlong.
    var original = Terminal(size: .init(columns: 4, rows: 2))
    _ = original.write(start.utf8)
    _ = original.write(Array(repeating: UInt8(ascii: "x"), count: 10_000_000 - length))
    var resumed = Terminal(size: original.size)
    #expect(resumed.write(original.replay()).isEmpty)
    #expect(original.write(Array(end.utf8)).isEmpty)
    #expect(resumed.write(Array(end.utf8)).isEmpty)
}

/// A header longer than the limit is ignored and one as long is read, whether a replay comes partway or not.
@Test(arguments: [(300, false), (254, true)])
func partialHeadersKeepTheirLengthLimit(fields: Int, isRead: Bool) {
    // `ESC [`, 254 fields, `7` and `m` make a header of 512 bytes, the limit.
    var original = Terminal(size: .init(columns: 4, rows: 2))
    _ = original.write(Array(("\u{1b}[" + String(repeating: "1;", count: fields)).utf8))
    var resumed = Terminal(size: original.size)
    _ = resumed.write(original.replay())
    for var terminal in [original, resumed] {
        _ = terminal.write("7mX".utf8)
        #expect((terminal.snapshot().rows[0][0].style != Terminal.Style()) == isRead)
    }
}
