import Foundation

// The native side of test/identity.mjs. It links the modules' Exports.swift and makes the same calls the
// check makes on the WebAssembly modules, through each capture named on the command line. After each call
// that leaves something in the output buffer, it prints those bytes after their length as a little-endian
// UInt32.

struct Capture: Decodable {
    struct Event: Decodable {
        let bytes: Data?
        let resize: Size?
    }

    struct Size: Decodable {
        let columns, rows: Int
    }

    let columns, rows: Int
    /// The rows of history the capture's terminals keep, 1,000 unless it says.
    let history: Int?
    let events: [Event]
}

nonisolated(unsafe) var printed: [UInt8] = []
/// Prints the first `count` bytes of the output buffer, or `count` words, and returns those words.
@discardableResult
func record(_ count: Int, words: Bool = false) -> [UInt32] {
    let length = count * (words ? 4 : 1)
    printed += withUnsafeBytes(of: UInt32(length).littleEndian, Array.init)
    printed += UnsafeBufferPointer(start: outputBuffer(), count: length)
    return Array(UnsafeRawBufferPointer(start: outputBuffer(), count: length / 4 * 4).bindMemory(to: UInt32.self))
}

// The view's layout at 2× with the Mac's padding and a browser's 13-point monospaced font, which can't measure the
// underline.
func layout(_ terminal: Int, _ width: UInt32, _ height: UInt32) -> [UInt32] {
    record(layout(handle: terminal, width: Int(width), height: Int(height), inset: 0, scale: 2, paddingTop: 10,
                  paddingRight: 12, paddingBottom: 10, paddingLeft: 12, pointSize: 13, lineHeight: 18.0 / 14,
                  advance: 7.8271484375, ascent: 12.3720703125, xHeight: 6.8310546875, ascender: 9.4248046875,
                  underlinePosition: .nan, underlineThickness: .nan, boxStroke: 1.0947265625), words: true)
}

func setTheme(_ terminal: Int, dark: Bool) {
    let count = defaultTheme(dark: dark)
    inputBuffer(count: count * 4).update(from: outputBuffer(), count: count * 4)
    record(theme(handle: terminal) >> 1)
}

func store(_ text: String) -> Int {
    let bytes = Array(text.utf8)
    inputBuffer(count: bytes.count).update(from: bytes, count: bytes.count)
    return bytes.count
}

// The clock the view draws by advances a tenth of a second with each frame, so blinks and held synchronized
// output change between them.
nonisolated(unsafe) var clock = 0.0
@discardableResult
func draw(_ terminal: Int, focused: Bool = true) -> [UInt32] {
    clock += 0.1
    return record(frame(handle: terminal, marksLinks: true, showsCursor: true, focused: focused, time: clock,
                       cursorBlinks: true, cursorShape: 0, reducesMotion: false, accent: -1), words: true)
}

/// Keys that type no character, as `thrush_key` counts them, and the keys of chords by what they type alone and with
/// Shift, each with its modifiers, then text typed and pasted, under the modes each capture leaves.
let keys: [(Int, Int)] = [(0, 0), (3, 1), (9, 0), (10, 0), (11, 4), (12, 1), (18, 0), (25, 6), (4, 2), (7, 0)]
let characterKeys: [(Int, Int, Int)] = [(0x63, 0x43, 4), (0x63, 0x43, 5), (0x32, 0x40, 5), (0x78, 0x58, 2),
                                        (0xe9, 0xc9, 2), (0x1f426, 0, 4), (0x61, 0x41, 0)]
let texts: [(String, Bool)] = [("hello", false), ("é🐦", false), ("one\ntwo\r\n", true)]

for path in CommandLine.arguments.dropFirst() {
    let capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let terminal = newTerminal(columns: capture.columns, rows: capture.rows, historyLimit: capture.history ?? 1_000)
    // The core's module keeps its own terminal, with no view or theme, as a server does.
    let server = newTerminal(columns: capture.columns, rows: capture.rows, historyLimit: capture.history ?? 1_000)
    // A terminal has no view to draw until its first layout.
    draw(terminal)
    // The canvas fits the terminal's grid, as the browser's view fits the grid to its canvas.
    var canvas = layout(terminal, 0, 0)
    canvas = layout(terminal, canvas[2], canvas[3])
    setTheme(terminal, dark: true)
    var frame = draw(terminal)
    for event in capture.events {
        if let size = event.resize {
            // The first layout finds the new grid's canvas, and the second lays the view out on it.
            resize(handle: terminal, columns: size.columns, rows: size.rows)
            resize(handle: server, columns: size.columns, rows: size.rows)
            canvas = layout(terminal, canvas[2], canvas[3])
            canvas = layout(terminal, canvas[2], canvas[3])
        }
        if let bytes = event.bytes {
            let chunk = [UInt8](bytes)
            for handle in [terminal, server] {
                inputBuffer(count: chunk.count).update(from: chunk, count: chunk.count)
                record(write(handle: handle, count: chunk.count))
            }
        }
        record(replay(handle: server))
        frame = draw(terminal)
    }
    // Scrolls up through history to its top in steps that land between rows, then goes back to the latest.
    let latest = Int(frame[9])
    let step = latest / 8 + 3
    var target = latest
    while target > 0 {
        target = max(0, target - step)
        scroll(handle: terminal, to: target)
        draw(terminal)
    }
    endScroll(handle: terminal)
    draw(terminal)
    scrollToLatest(handle: terminal)
    // A double click and a drag select by word, or reach a program that tracks the pointer, then a wheel turns.
    for (event, x, y) in [(0, 100.0, 100.0), (1, 400, 300), (2, 400, 300)] as [(Int, Double, Double)] {
        record(pointer(handle: terminal, event: event, button: 0, clicks: 2, modifiers: 0, x: x, y: y) >> 6)
    }
    record(selectedText(handle: terminal))
    draw(terminal)
    record(max(0, wheel(handle: terminal, distance: -200, modifiers: 0, x: 100, y: 100)))
    endScroll(handle: terminal)
    for (number, modifiers) in keys { record(key(handle: terminal, key: number, modifiers: modifiers)) }
    for (scalar, shifted, modifiers) in characterKeys {
        record(characterKey(handle: terminal, scalar: scalar, shifted: shifted, modifiers: modifiers))
    }
    for (string, paste) in texts { record(text(handle: terminal, count: store(string), paste: paste)) }
    record(focus(handle: terminal, focused: false))
    setTheme(terminal, dark: false)
    draw(terminal, focused: false)
    record(focus(handle: terminal, focused: true))
    reset(handle: terminal, columns: 0, rows: 0, newShell: false, historyLimit: -1)
    draw(terminal)
    dispose(handle: terminal)
    dispose(handle: server)
}
FileHandle.standardOutput.write(Data(printed))
