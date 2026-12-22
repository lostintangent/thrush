import Testing
@testable import ThrushCore
import ThrushFixtures

/// What the parser reads, with the parameters or payload a function reads.
private enum Read: Equatable {
    case text(String)
    case function(ControlFunction)
    case csi(ControlFunction.CSI, String)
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
                let parameters = parser.parameters.withBytes(in: span) { bytes in
                    String(decoding: bytes.indices.map { bytes[$0] }, as: UTF8.self)
                }
                result.append(.csi(function, parameters))
            case .function(.dcs(let function)): result.append(.dcs(function, parser.payload.text))
            case .function(let function): result.append(.function(function))
            }
        }
    }
    return result
}

@Test func aHeaderLongerThanTheLimitIsIgnoredToItsEnd() {
    // `ESC [`, these parameters and `m` make a header of 512 bytes, the longest that's read.
    let parameters = String(repeating: "1;", count: 254) + "1"
    let osc = "\(esc)]" + String(repeating: "0", count: 600) + "2"
    let bytes = Array("\(esc)[\(parameters)m\(esc)[\(parameters)1mA\(osc);x\u{07}\(osc)\u{07}B".utf8)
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

@Test func dcsPayloadStreamsC0AndUnicodeUntilTerminatedOrCancelled() {
    #expect(reads("\(esc)P2:", ":0;4+", "q", "A", "\u{07}", "界", "\u{7F}", "\u{9C}", "Z") == [
        .dcs(.requestCapabilities, "A\u{07}界"), .text("Z"),
    ])
    #expect(reads("\(esc)[1?2aQ", "\(esc)[1\u{08}2D", "\u{90}\u{08}4!qX\u{1A}") == [
        .text("Q"), .function(.c0(.backspace)), .csi(.cursorBackward, "12"),
        .function(.unsupported),
    ])
}
