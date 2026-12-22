import Testing
import ThrushCore
import ThrushFixtures

// Printed text runs up to the cursor until a control function is performed. REP repeats the last
// character only inside that run, so it shows exactly which bytes end it. Each case runs whole,
// split at every byte and one byte at a time, since a sequence takes a different path in each.

/// Prints A, then `between`, then REP 2, and returns the first row.
private func rowAfterRepeating(_ between: [UInt8]) -> [String] {
    let bytes = Array("A".utf8) + between + Array("\(esc)[2b".utf8)
    var rows: [String] = []
    for split in 0...bytes.count {
        var terminal = Terminal(columns: 10, rows: 2)
        _ = terminal.write(bytes[..<split])
        _ = terminal.write(bytes[split...])
        rows.append(terminal.text(inRow: 0))
    }
    var terminal = Terminal(columns: 10, rows: 2)
    for byte in bytes { _ = terminal.write(CollectionOfOne(byte)) }
    rows.append(terminal.text(inRow: 0))
    return rows
}

@Test(arguments: [
    "\u{01}", "\u{07}", "\u{18}", "\u{0e}\u{0f}",
    // Every final byte, whether Thrush performs it or not.
    "\(esc)[m", "\(esc)[1;31m", "\(esc)[>4;1m", "\(esc)[1 m", "\(esc)[5y", "\(esc)7", "\(esc)Z", "\(esc)(B",
    // A C1 control Thrush doesn't perform still ends the run.
    "\u{80}",
    // Strings with a number, performed or not, empty, finished or cancelled.
    "\(esc)]0;title\u{07}", "\(esc)]0\u{07}", "\(esc)]9999;x\u{07}", "\(esc)]\u{07}", "\(esc)]0;title\u{18}",
    "\(esc)P$qm\(esc)\\", "\(esc)Pzz\(esc)\\", "\(esc)P+q\u{9c}",
    // A C1 CSI interrupting a string ends the run even when the sequence it starts is ignored.
    "\(esc)]0;t\u{9b}1?m", "\(esc)]9999;t\u{9b}1?m", "\(esc)P$q\u{9b}1?m", "\(esc)Pzz\u{9b}1?m",
    // Strings without a function end the run only through ESC \.
    "\(esc)_apc\(esc)\\", "\(esc)]x\(esc)\\",
])
func functionsEndTheTextRun(_ between: String) {
    #expect(rowAfterRepeating(Array(between.utf8)).allSatisfy { $0 == "A" })
}

@Test(arguments: [
    "", "\u{7f}", "\u{feff}", "\u{9c}",
    // A CSI that turns invalid is ignored.
    "\(esc)[1?m", "\(esc)[1;?2m",
    // OSC without a number, and SOS, PM and APC, ended by ST or swallowing BEL.
    "\(esc)]x\u{07}", "\(esc)]x\u{9c}", "\(esc)_apc\u{9c}", "\(esc)^pm\u{9c}", "\(esc)Xsos\u{9c}",
    "\u{98}sos\u{9c}", "\(esc)_apc\u{07}",
    // Text past ASCII stays inside an ignored string, and inside a DCS that turns invalid.
    "\(esc)_aé bcdef\u{9c}", "\(esc)P1?é bcdef\u{9c}",
])
func ignoredBytesKeepTheTextRun(_ between: String) {
    #expect(rowAfterRepeating(Array(between.utf8)).allSatisfy { $0 == "AAA" })
}

@Test func brokenCharactersKeepTheTextRun() {
    #expect(rowAfterRepeating([0xc3]).allSatisfy { $0 == "AAA" })
    #expect(rowAfterRepeating([0x80]).allSatisfy { $0 == "AAA" })
}

@Test func repeatEndsTheTextRunItRepeats() {
    #expect(rowAfterRepeating(Array("\(esc)[b".utf8)).allSatisfy { $0 == "AA" })
}

@Test func onlyPlainSGRChangesTheStyle() {
    for sequence in ["\(esc)[>1m", "\(esc)[1 m", "\(esc)[1?m", "\u{9b}>1m"] {
        let terminal = Terminal(columns: 4, rows: 1, sequence + "A\(esc)[1mB")
        let row = terminal.snapshot().rows[0]
        #expect(!row[0].style.bold && row[1].style.bold, "\(sequence.debugDescription)")
    }
}

@Test func wideTextWrapsAndResumesAcrossAnEncodedControl() {
    var terminal = Terminal(columns: 4, rows: 3)
    let wide = "界\u{301}"
    let csi = "\u{9b}"

    terminal.write("abc")
    terminal.write(wide)
    let retained = terminal.snapshot()
    #expect(retained.rows.map(\.text) == ["abc", wide, ""])
    #expect(retained.rows.map(\.isWrapped) == [false, true, false])
    #expect(retained.cursorRow == 1 && retained.cursorColumn == 2)
    #expect(retained.rows[1][0].width == 2 && retained.rows[1][1].width == 0)

    // The encoded CSI interrupts printable UTF-8 in the middle of this buffer.
    let switchBuffer = Array(("é" + csi + "?1049h" + wide).utf8)
    _ = terminal.write(switchBuffer.span)
    let alternate = terminal.snapshot()
    #expect(alternate.isAlternate)
    #expect(alternate.rows.map(\.text) == ["", "", wide])
    #expect(alternate.rows.map(\.isWrapped) == [false, false, true])
    #expect(alternate.cursorRow == 2 && alternate.cursorColumn == 2)

    let reply = terminal.write(csi + "?1049l" + csi + "6n")
    #expect(reply == "\(esc)[2;4R")
    let restored = terminal.snapshot()
    #expect(!restored.isAlternate)
    #expect(restored.rows[1].text == wide + "é")
    #expect(restored.rows[1][2].text == "é")
    #expect(retained.rows[1][2].text.isEmpty && retained.rows[1].text == wide)
}

@Test func asciiContinuesAnAppendingRunAndEndsAnOverwritingOne() {
    var terminal = Terminal(columns: 6, rows: 3)
    let accented = Array("界ae\u{301}é".utf8)

    // The chunk ends inside é, after ASCII the run carried.
    _ = terminal.write(Array(accented.dropLast()))
    _ = terminal.write([accented.last!] + Array("界x".utf8))
    var screen = terminal.snapshot()
    #expect(screen.rows.map(\.text) == ["界ae\u{301}é", "界x", ""])
    #expect(screen.rows[0][3].text == "e\u{301}")
    #expect(screen.rows.map(\.isWrapped) == [false, true, false])
    #expect(screen.cursorRow == 1 && screen.cursorColumn == 3)

    terminal.write("\(esc)[Hé1界2")
    screen = terminal.snapshot()
    #expect(screen.rows[0].text == "é1界2")
    #expect(screen.rows[0][2].width == 2 && screen.rows[0][3].width == 0)
    #expect(screen.cursorRow == 0 && screen.cursorColumn == 5)
}

// A flag, a skin tone or a ZWJ sequence joins the character before it in the run, however the writes split
// it, and the text after it prints as before.
@Test(arguments: [
    ("🇯🇵🇺🇸🇯x", [2, 2, 1, 1]),
    ("a✌🏽👍🏽x", [1, 2, 2, 1]),
    ("👨‍👩‍👧x", [2, 1]),
    ("❤️1️⃣x", [2, 2, 1]),
])
func emojiSequencesPrintAsOneCharacterHoweverTheWritesSplit(_ text: String, _ widths: [Int]) {
    let bytes = Array(text.utf8)
    let expected = zip(text.map(String.init), widths).map { "\($0) \($1)" }
    let splits = (0...bytes.count).map { [Array(bytes[..<$0]), Array(bytes[$0...])] } + [bytes.map { [$0] }]
    for writes in splits {
        var terminal = Terminal(columns: 10, rows: 2)
        for write in writes { _ = terminal.write(write) }
        let screen = terminal.snapshot()
        let characters = (0..<10).map { screen.rows[0][$0] }.filter { $0.width > 0 && !$0.text.isEmpty }
        #expect(characters.map { "\($0.text) \($0.width)" } == expected, "\(writes)")
        #expect(screen.cursorColumn == widths.reduce(0, +))
    }
}
