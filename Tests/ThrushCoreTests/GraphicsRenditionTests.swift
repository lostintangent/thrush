import Testing
import ThrushCore
import ThrushFixtures

@Test func sgrColorComponentsSaturateAtEverySplit() {
    // The decimal reader stops at 65,535, whose low byte is 255. Twenty digits would
    // overflow an Int without the clamp at every digit, and 2^32 would wrap to zero.
    let bytes = Array("\(esc)[38;5;99999999999999999999;48:2::1:4294967296:2147483647mA".utf8)
    var expected = Terminal.Style()
    expected.foreground = .indexed(255)
    expected.background = .rgb(1, 255, 255)

    for split in 0...bytes.count {
        var terminal = Terminal(columns: 8, rows: 2)
        _ = terminal.write(bytes[..<split])
        let remaining = sequence(state: bytes[split...].makeIterator()) { $0.next() }
        _ = terminal.write(remaining)
        #expect(terminal.snapshot().rows[0][0].style == expected, "SGR split at byte \(split)")
    }
}
