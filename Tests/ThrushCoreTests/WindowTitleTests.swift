import Testing
import ThrushCore
import ThrushFixtures

@Test func titleRunHonorsTheLimitAcrossChunks() {
    var pending = Terminal(columns: 16, rows: 4, "\(esc)]2;previous\u{07}\(esc)]2;")
    _ = pending.write([UInt8](repeating: 0x61, count: 9_999_995))
    let smile = Array("🙂".utf8)
    _ = pending.write(smile.prefix(2))
    _ = pending.write(smile.suffix(2))
    #expect(pending.title == "previous")

    var exact = pending
    exact.write("z\u{07}")
    #expect(exact.title.utf8.count == 10_000_000)
    #expect(exact.title.hasSuffix("a🙂z"))

    pending.write("zz\u{07}")
    #expect(pending.title == "previous")
    pending.write("\(esc)]0;\(esc)\\")
    #expect(pending.title.isEmpty)
}

@Test func printableBytesAfterIncompleteUTF8InATitleResumeAtTheSameByte() {
    var terminal = Terminal(columns: 16, rows: 4)
    _ = terminal.write(Array("\(esc)]2;one ".utf8) + [0xf0, 0x9f])
    terminal.write("two\u{07}screen")
    #expect(terminal.title == "one two")
    #expect(terminal.text(inRow: 0) == "screen")

    terminal.write("\(esc)]2;discard this payload\u{18}!")
    #expect(terminal.title == "one two")
    #expect(terminal.text(inRow: 0) == "screen!")
}
