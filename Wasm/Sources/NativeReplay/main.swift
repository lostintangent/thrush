import Foundation

// The native side of test/identity.mjs. It links the module's Exports.swift and makes the same calls the
// check makes on the WebAssembly module, through each capture named on the command line. After each call
// that leaves something in the output buffer, it prints those bytes after their length as a little-endian
// UInt32.

struct Capture: Decodable {
    struct Event: Decodable {
        let bytes: Data?
        let resize: Size?
    }

    struct Size: Decodable {
        let columns, rows: Int32
    }

    let columns, rows: Int32
    let events: [Event]
}

nonisolated(unsafe) var printed: [UInt8] = []
/// Prints the first `count` bytes of the output buffer, or `count` words, and returns those words.
@discardableResult
func record(_ count: Int32, words: Bool = false) -> [UInt32] {
    let length = Int(count) * (words ? 4 : 1)
    printed += withUnsafeBytes(of: UInt32(length).littleEndian, Array.init)
    printed += UnsafeBufferPointer(start: outputBuffer(), count: length)
    return Array(UnsafeRawBufferPointer(start: outputBuffer(), count: length / 4 * 4).bindMemory(to: UInt32.self))
}

// The font numbers of a browser's 13-point monospaced font at 2×, which can't measure the underline.
func layout(_ terminal: Int32, _ width: UInt32, _ height: UInt32) -> [UInt32] {
    record(layout(handle: terminal, width: Int32(width), height: Int32(height), inset: 0, scale: 2, pointSize: 13,
                  lineHeight: 18.0 / 14, paddingX: 12, paddingY: 10, advance: 7.8271484375, ascent: 12.3720703125,
                  xHeight: 6.8310546875, ascender: 9.4248046875, underlinePosition: .nan, underlineThickness: .nan,
                  boxStroke: 1.0947265625), words: true)
}

func setTheme(_ terminal: Int32, dark: Bool) {
    let count = defaultTheme(dark: dark)
    inputBuffer(count: count * 4).update(from: outputBuffer(), count: Int(count) * 4)
    theme(handle: terminal)
}

for path in CommandLine.arguments.dropFirst() {
    let capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let terminal = newTerminal(columns: capture.columns, rows: capture.rows)
    // A terminal has no view to draw until its first layout.
    record(draw(handle: terminal, focused: true), words: true)
    // The canvas fits the terminal's grid, as the browser's view fits the grid to its canvas.
    var canvas = layout(terminal, 0, 0)
    canvas = layout(terminal, canvas[2], canvas[3])
    setTheme(terminal, dark: true)
    var drawing = record(draw(handle: terminal, focused: true), words: true)
    for event in capture.events {
        if let size = event.resize {
            // The first layout finds the new grid's canvas, and the second lays the view out on it.
            resize(handle: terminal, columns: size.columns, rows: size.rows)
            canvas = layout(terminal, canvas[2], canvas[3])
            canvas = layout(terminal, canvas[2], canvas[3])
        }
        if let bytes = event.bytes {
            let chunk = [UInt8](bytes)
            inputBuffer(count: Int32(chunk.count)).update(from: chunk, count: chunk.count)
            record(write(handle: terminal, count: Int32(chunk.count)))
        }
        record(replay(handle: terminal))
        drawing = record(draw(handle: terminal, focused: true), words: true)
    }
    // Scrolls up through history to its top in steps that land between rows, then goes back to the latest.
    let latest = Int32(drawing[9])
    let step = latest / 8 + 3
    _ = beginScroll(handle: terminal, distance: -1)
    var target = latest
    while target > 0 {
        target = max(0, target - step)
        scroll(handle: terminal, to: target)
        record(draw(handle: terminal, focused: true), words: true)
    }
    endScroll(handle: terminal)
    record(draw(handle: terminal, focused: true), words: true)
    scrollToLatest(handle: terminal)
    setTheme(terminal, dark: false)
    record(draw(handle: terminal, focused: false), words: true)
    dispose(handle: terminal)
}
FileHandle.standardOutput.write(Data(printed))
