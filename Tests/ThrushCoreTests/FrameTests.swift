import Testing
import ThrushCore
import ThrushFixtures

@Test func frameHoldsEachCellsGlyphColorsAndAttributes() throws {
    var terminal = Terminal(size: .init(columns: 6, rows: 2))
    _ = terminal.write("\u{1b}]2;Tïtle\u{7}\u{1b}[1;4:3;31;48;2;1;2;3mA\u{1b}[0m界e\u{301}\r\n".utf8)
    _ = terminal.write("\u{1b}]8;;https://example.com\u{1b}\\L\u{1b}]8;;\u{1b}\\\u{1b}[?1049h\u{1b}[?1002h\u{1b}[5 q".utf8)
    _ = terminal.write("\u{1b}[?1049l".utf8)
    let frame = FrameWords(terminal, rowsFromBottom: 0)

    #expect(frame[.version] == 1 && frame[.columns] == 6 && frame[.rows] == 2)
    #expect(frame[.cursorRow] == 1 && frame[.cursorColumn] == 1)
    // Visible, and the blinking bar DECSCUSR 5 chose.
    #expect(frame[.cursor] == 0b1101)
    #expect(frame[.modes] == 0b100)
    #expect(frame.title == "Tïtle")
    #expect(frame.color(1) == 0xcc0000 && frame.color(196) == 0xff0000)
    #expect(frame.color(256) == 0xffffff && frame.color(257) == 0x000000 && frame.color(258) == 0xffffff)

    let styled: [UInt32] = [0x41, 0x0100_0001, 0x0201_0203, 0, 0x301, 0]
    #expect(frame.cell(0, 0) == styled)
    #expect(frame.cell(0, 1) == [0x0020_754c, 0, 0, 0, 0, 0])
    #expect(frame.cell(0, 2) == [0x0040_0000, 0, 0, 0, 0, 0])
    #expect(frame.cell(0, 3)[0] == 0x0100_0065)
    #expect(frame.clusters == [3: "e\u{301}"])
    let link = frame.cell(1, 0)[5]
    #expect(link != 0 && terminal.link(number: link)?.uri == "https://example.com")
    #expect(frame.cell(1, 1) == [0, 0, 0, 0, 0, 0])
}

@Test(arguments: Recording.names)
func frameShowsWhatTheSnapshotShows(_ name: String) throws {
    let fixture = try Recording.load(named: name)
    var terminal = Terminal(size: .init(columns: fixture.columns, rows: fixture.rows))
    for event in fixture.events {
        event.applyReady(to: &terminal)
        if let size = event.resize { terminal.resize(to: .init(columns: size.columns, rows: size.rows)) }
        if let palette = event.palette { terminal.palette = palette }
        _ = terminal.write(event.bytes)
    }
    let history = terminal.snapshot().history.count
    for rowsFromBottom in Set([0, history / 2, history]) {
        let snapshot = terminal.snapshot().viewport(rowsFromBottom: rowsFromBottom)
        let frame = FrameWords(terminal, rowsFromBottom: rowsFromBottom)
        #expect(frame[.history] == UInt32(history) && frame[.rowsFromBottom] == UInt32(rowsFromBottom))
        #expect(frame[.cursorRow] == UInt32(snapshot.cursorRow) && frame[.cursorColumn] == UInt32(snapshot.cursorColumn))
        for (index, row) in snapshot.rows.enumerated() {
            #expect(frame.row(index) == [UInt32(truncatingIfNeeded: row.generation), row.isWrapped ? 1 : 0])
            for column in 0..<snapshot.size.columns {
                let cell = row[column]
                let decoded = frame.decode(index, column)
                #expect(decoded.text == cell.text && decoded.width == cell.width && decoded.style == cell.style,
                        "\(name) \(rowsFromBottom) rows up, row \(index) column \(column)")
            }
        }
    }
}

/// Reads a frame's words as the layout in Frame.swift describes them, independently of how they're written.
private struct FrameWords {
    let words: [UInt32]
    let bytes: [UInt8]

    init(_ terminal: Terminal, rowsFromBottom: Int) {
        var words: [UInt32] = [7, 7, 7]
        terminal.frame(rowsFromBottom: rowsFromBottom, into: &words)
        self.words = words
        let start = Int(words[Terminal.Frame.Field.textStart.rawValue])
        let count = Int(words[Terminal.Frame.Field.textLength.rawValue])
        bytes = (0..<count).map { UInt8(truncatingIfNeeded: words[start + $0 / 4] >> (8 * ($0 % 4))) }
        #expect(words.count == Int(words[Terminal.Frame.Field.length.rawValue]))
    }

    subscript(field: Terminal.Frame.Field) -> UInt32 { words[field.rawValue] }

    var title: String {
        let start = Int(self[.titleStart])
        return String(decoding: bytes[start..<(start + Int(self[.titleLength]))], as: UTF8.self)
    }

    func color(_ index: Int) -> UInt32 { words[Int(self[.colorsStart]) + index] }

    func row(_ row: Int) -> [UInt32] {
        let start = Int(self[.rowsStart]) + row * 2
        return Array(words[start..<(start + 2)])
    }

    func cell(_ row: Int, _ column: Int) -> [UInt32] {
        let start = Int(self[.cellsStart]) + (row * Int(self[.columns]) + column) * 6
        return Array(words[start..<(start + 6)])
    }

    var clusters: [Int: String] {
        var result: [Int: String] = [:]
        for entry in 0..<Int(self[.clusterCount]) {
            let start = Int(self[.clustersStart]) + entry * 3
            let offset = Int(words[start + 1])
            result[Int(words[start])] = String(decoding: bytes[offset..<(offset + Int(words[start + 2]))], as: UTF8.self)
        }
        return result
    }

    func decode(_ row: Int, _ column: Int) -> (text: String, width: Int, style: Terminal.Style) {
        let words = cell(row, column)
        let glyph = words[0]
        let scalar = glyph & 0x1f_ffff
        let text = glyph & 1 << 24 != 0 ? clusters[row * Int(self[.columns]) + column] ?? "?"
            : scalar == 0 ? "" : String(Unicode.Scalar(scalar)!)
        let width = glyph & 1 << 21 != 0 ? 2 : glyph & (1 << 22 | 1 << 23) != 0 ? 0 : 1
        func color(_ word: UInt32) -> Terminal.Color {
            switch word >> 24 {
            case 1: .indexed(UInt8(word & 0xff))
            case 2: .rgb(UInt8(word >> 16 & 0xff), UInt8(word >> 8 & 0xff), UInt8(word & 0xff))
            default: .default
            }
        }
        var style = Terminal.Style()
        style.foreground = color(words[1])
        style.background = color(words[2])
        style.underlineColor = color(words[3])
        let attributes = words[4]
        style.bold = attributes & 1 != 0
        style.dim = attributes & 2 != 0
        style.italic = attributes & 4 != 0
        style.blink = attributes & 8 != 0
        style.inverse = attributes & 16 != 0
        style.invisible = attributes & 32 != 0
        style.strikethrough = attributes & 64 != 0
        style.overline = attributes & 128 != 0
        style.underline = Terminal.Underline(rawValue: UInt8(attributes >> 8 & 7))!
        style.link = words[5]
        return (text, width, style)
    }
}
