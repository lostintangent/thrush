import Foundation
import ThrushCore

// The native side of test/identity.mjs. It writes and resizes a terminal through each capture named
// on the command line, and after every step prints the step's reply and then the terminal's
// replay, each after its length as a little-endian UInt32. After each capture it prints the frame at
// the bottom and at the top of history, then the bytes for each of `inputs`, the same way.

struct Capture: Decodable {
    struct Event: Decodable {
        let bytes: Data?
        let resize: Size?
    }

    struct Size: Decodable {
        let columns, rows: Int
    }

    let columns, rows: Int
    let events: [Event]
}

var output: [UInt8] = []
@MainActor func record(_ bytes: [UInt8]) {
    output += withUnsafeBytes(of: UInt32(bytes.count).littleEndian, Array.init)
    output += bytes
}
let inputs: [Terminal.Input] = [
    .text("é界"), .paste("a\nb\r\nc"), .key(.up), .key(.up, modifiers: .shift), .key(.function(5), modifiers: .control),
    .key(.character("c"), modifiers: .control), .key(.character("x"), modifiers: .alt), .key(.enter),
    .key(.backspace, modifiers: .alt), .key(.tab, modifiers: .shift),
    .pointer(.init(.press, button: .left, row: 1, column: 2)), .pointer(.init(.release, button: .left, row: 1, column: 2)),
    .pointer(.init(.move, button: .none, row: 0, column: 0)),
    .pointer(.init(.press, button: .wheelUp, row: 0, column: 3, modifiers: .shift)),
]
@MainActor func recordFrame(of terminal: Terminal, rowsFromBottom: Int) -> [UInt32] {
    var words: [UInt32] = []
    terminal.frame(rowsFromBottom: rowsFromBottom, into: &words)
    record(words.flatMap { withUnsafeBytes(of: $0.littleEndian, Array.init) })
    return words
}
for path in CommandLine.arguments.dropFirst() {
    let capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    var terminal = Terminal(size: .init(columns: capture.columns, rows: capture.rows))
    for event in capture.events {
        if let size = event.resize {
            terminal.resize(to: .init(columns: size.columns, rows: size.rows))
            record([])
            record(terminal.replay())
        }
        if let bytes = event.bytes {
            record(terminal.write(bytes))
            record(terminal.replay())
        }
    }
    let bottom = recordFrame(of: terminal, rowsFromBottom: 0)
    _ = recordFrame(of: terminal, rowsFromBottom: Int(bottom[Terminal.Frame.Field.history.rawValue]))
    for input in inputs { record(terminal.encode(input)) }
    terminal.isFocused = true
    record(terminal.encode(.focus(true)))
}
FileHandle.standardOutput.write(Data(output))
