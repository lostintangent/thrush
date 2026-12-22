import Testing
@testable import ThrushCore

/// What the parser reads, with the parameters or payload a function reads.
private enum Read: Equatable {
    case text(String)
    case function(ControlFunction)
    case csi(ControlFunction.CSI, String)
    case osc(ControlFunction.OSC, String)
    case dcs(ControlFunction.DCS, String)
}

/// Reads each chunk as one read, so sequences split where the chunks do.
private func reads(_ chunks: String...) -> [Read] { reads(bytes: chunks.map { Array($0.utf8) }) }

private func reads(bytes chunks: [[UInt8]]) -> [Read] {
    var parser = Parser()
    var result: [Read] = []
    for bytes in chunks {
        let span = bytes.span
        var index = 0
        while let token = parser.next(in: span, from: &index) {
            switch token {
            case .text(.ascii(let run)):
                result.append(.text(String(decoding: bytes[run], as: UTF8.self)))
            case .text(.glyphs(let count)):
                let scalars = (0..<count).map { Unicode.Scalar(Terminal.StoredCell(glyph: parser.glyphs[$0]).scalar)! }
                result.append(.text(String(String.UnicodeScalarView(scalars))))
            case .function(.csi(let function)):
                let parameters = parser.parameters.withBytes(in: span) { header in
                    String(decoding: header.indices.map { header[$0] }, as: UTF8.self)
                }
                result.append(.csi(function, parameters))
            case .function(.osc(let function)): result.append(.osc(function, parser.payload.text))
            case .function(.dcs(let function)): result.append(.dcs(function, parser.payload.text))
            case .function(let function): result.append(.function(function))
            }
        }
    }
    return result
}

@Test func functionsAndParametersSurviveSplitHeaders() {
    #expect(reads("\u{1B}", "[?1:0:", ":3;2", "$", "p", "\u{1B}", "(", "B") == [
        .csi(.requestPrivateMode, "1:0::3;2"),
        .function(.designate(.ascii, slot: 0)),
    ])
    // A whole header is read from the chunk it arrived in.
    #expect(reads("A\u{1B}[1;31mB\u{1B}[m") == [
        .text("A"), .csi(.graphicRendition, "1;31"), .text("B"), .csi(.graphicRendition, ""),
    ])
}

@Test func parameterLimitsLeaveTheFollowingSequenceAlone() {
    let fields = (1...35).map(String.init).joined(separator: ";")
    #expect(reads("\u{9B}" + fields + "m", "\u{9B}7;2m") == [
        .csi(.graphicRendition, fields),
        .csi(.graphicRendition, "7;2"),
    ])
}

@Test func aHeaderLongerThanTheLimitIsIgnoredToItsEnd() {
    // `ESC [`, these parameters and `m` make a header of 512 bytes, the longest that's read.
    let parameters = String(repeating: "1;", count: 254) + "1"
    let osc = "\u{1B}]" + String(repeating: "0", count: 600) + "2;x\u{07}"
    let bytes = Array("\u{1B}[\(parameters)m\u{1B}[\(parameters)1mA\(osc)B".utf8)
    for split in [0, 1, 511, 512, 513, 1024, 1025, 1100, 1629, bytes.count] {
        #expect(reads(bytes: [Array(bytes[..<split]), Array(bytes[split...])]) == [
            .csi(.graphicRendition, parameters), .text("A"), .text("B"),
        ])
    }
}

@Test func textEndsAtEachControl() {
    // A character split across reads, a C1 control, DEL and a byte order mark.
    #expect(reads(bytes: [Array("é\u{85}é\u{7F}e\u{FEFF}é".utf8), [0xC3], [0xA9, 0x0D]]) == [
        .text("é"), .function(.escape(.nextLine)), .text("é"), .text("e"), .text("é"), .text("é"),
        .function(.c0(.carriageReturn)),
    ])
}

@Test func oscStreamsAndEndsOnEscapeBeforeTheSecondSTByte() {
    #expect(reads("\u{1B}]10", ";", "?", "\u{1B}", "\\", "\u{9D}11\u{07}", "\u{9D}4;1;?", "\u{18}", "Z") == [
        .osc(.foregroundColor, "?"), .function(.unsupported),
        .osc(.backgroundColor, ""),
        .function(.unsupported), .text("Z"),
    ])
    #expect(reads("\u{9D}invalid;?\u{07}X", "\u{9D}10;?\u{85}Y") == [
        .text("X"), .function(.escape(.nextLine)), .text("Y"),
    ])
}

@Test func dcsPayloadStreamsC0AndUnicodeUntilTerminatedOrCancelled() {
    #expect(reads("\u{1B}P2:", ":0;4+", "q", "A", "\u{07}", "界", "\u{7F}", "\u{9C}", "Z") == [
        .dcs(.requestCapabilities, "A\u{07}界"), .text("Z"),
    ])
    #expect(reads("\u{1B}[1?2aQ", "\u{1B}[1\u{08}2D", "\u{90}\u{08}4!qX\u{1A}") == [
        .text("Q"), .function(.c0(.backspace)), .csi(.cursorBackward, "12"),
        .function(.unsupported),
    ])
}

@Test func unsupportedStringsDiscardTextAndEndAtTheirTerminators() {
    #expect(reads("\u{9D}666;ignored界", "\u{07}A", "\u{1B}Pzpayload\u{07}", "\u{1B}", "\\B",
                  "\u{9D}999;partial\u{9B}2m", "\u{9D}666;x\u{18}C", "\u{90}qz\u{1A}D",
                  "\u{9D}666;x\u{85}E", "\u{9D}666;x\u{9C}F", "\u{9D}666\u{07}G") == [
        .function(.unsupported), .text("A"),
        .function(.unsupported), .function(.unsupported), .text("B"),
        .function(.unsupported), .csi(.graphicRendition, "2"),
        .function(.unsupported), .text("C"), .function(.unsupported), .text("D"),
        .function(.escape(.nextLine)), .text("E"), .function(.unsupported), .text("F"),
        .function(.unsupported), .text("G"),
    ])
}

@Test func cursorAndTitleControlsCanCrossContiguousAndSinglePassInput() {
    func singlePass(_ bytes: [UInt8]) -> some Sequence<UInt8> {
        sequence(state: bytes.makeIterator()) { $0.next() }
    }
    var terminal = Terminal(size: .init(columns: 12, rows: 3))

    // The next ASCII digit ends an invalid UTF-8 prefix and still belongs to this CSI.
    _ = terminal.write("\u{1B}[2;".utf8)
    _ = terminal.write(singlePass([0xe2, 0x82]))
    _ = terminal.write("4HX".utf8)
    _ = terminal.write(singlePass([0x9b])) // Raw C1 is an invalid standalone UTF-8 byte.
    _ = terminal.write("ab".utf8)
    _ = terminal.write(singlePass([0xc2]))
    let cursorQueryTail: [UInt8] = [0x9b, 0x36, 0x6e]
    #expect(terminal.write(cursorQueryTail) == Array("\u{1B}[2;7R".utf8))
    #expect(terminal.text(inRow: 1) == "   Xab")

    _ = terminal.write("\u{1B}]2;old\u{07}\u{1B}]2;new".utf8)
    _ = terminal.write(singlePass([0xc2]))
    #expect(terminal.title == "old")
    let encodedSTSuffix: [UInt8] = [0x9c]
    _ = terminal.write(encodedSTSuffix)
    #expect(terminal.title == "new")
}

@Test func carriageReturnInterruptsUTF8AndIsIgnoredInsideATitle() {
    // The interrupted bytes would spell 界 if CR left the UTF-8 decoder pending.
    let interrupted: [UInt8] = [0xe7, 0x0d, 0x95, 0x8c]
    let bytes = Array("AB".utf8) + interrupted + Array("X\u{1b}]2;left\r\nright\u{7}Y\u{1b}[6n".utf8)

    for split in 0...bytes.count {
        var terminal = Terminal(size: .init(columns: 9, rows: 3))
        let prefix = sequence(state: bytes[..<split].makeIterator()) { $0.next() }
        var reply = terminal.write(prefix)
        reply += terminal.write(bytes[split...])

        #expect(terminal.title == "leftright")
        #expect(terminal.snapshot().rows.map(\.text) == ["XY", "", ""])
        #expect(reply == Array("\u{1b}[1;3R".utf8))
    }
}
