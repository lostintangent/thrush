import Foundation
import ThrushCore

extension StreamTiming {
    /// A program copies 10 MB to the clipboard with OSC 52, the most a copy can hold, and the client takes a reader's
    /// copy of the terminal after every chunk, as it does for each read it hands a view, and holds it until the next
    /// replaces it. The text must reach the app whole.
    static func largeCopy() throws -> StreamTiming {
        // Base64 of 7,499,997 bytes is 9,999,996 characters, and with the selection the payload stays within the
        // 10,000,000 a copy can hold.
        let line = Array(String(repeating: "copied text ", count: 7).utf8.prefix(79)) + [10]
        let text = Array(repeating: line, count: 7_499_997 / line.count + 1).flatMap { $0 }.prefix(7_499_997)
        let expected = String(decoding: text, as: UTF8.self)
        return try StreamTiming("OSC 52 copy, read", output: Array("\u{1b}]52;c;\(Data(text).base64EncodedString())\u{7}".utf8),
                                reads: Terminal?.none) { $1 = $0.snapshot() } check: { terminal, copy in
            guard terminal.events.copiedText == expected, copy?.generation == terminal.generation else {
                throw BenchmarkError("The 10 MB OSC 52 copy must reach the app whole.")
            }
        }
    }
}
