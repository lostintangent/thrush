import Foundation

// The native side of test/identity.mjs. It links the modules' Exports.swift, reads the calls the check made on one of
// the WebAssembly modules from its input, makes them natively, and fails, naming the first 20 places, where one
// returns something else or leaves something else in the output buffer.

struct Call: Decodable {
    /// Where in the check it was made.
    let at: String
    /// The export's name after `thrush_`, and its arguments, where JSON has null for a NaN.
    let name: String
    let values: [Double?]
    /// What it found in the input buffer.
    let input: Data?
    /// What it returned, if anything, and the bytes it left in the output buffer that the check read.
    let result: Int?
    let output: Data?

    func integer(_ index: Int) -> Int { Int(values[index]!) }
    func flag(_ index: Int) -> Bool { values[index] != 0 }
    func number(_ index: Int) -> Double { values[index] ?? .nan }
}

/// Makes a call, and returns what it returns.
func make(_ call: Call) -> Int? {
    let handle = call.integer(0)
    switch call.name {
    case "new": return newTerminal(columns: handle, rows: call.integer(1), historyLimit: call.integer(2))
    case "dispose": dispose(handle: handle)
    case "write": return write(handle: handle, count: call.integer(1))
    case "resize": resize(handle: handle, columns: call.integer(1), rows: call.integer(2))
    case "replay": return replay(handle: handle)
    case "key": return key(handle: handle, key: call.integer(1), modifiers: call.integer(2))
    case "character_key":
        return characterKey(handle: handle, scalar: call.integer(1), shifted: call.integer(2),
                            modifiers: call.integer(3))
    case "text": return text(handle: handle, count: call.integer(1), paste: call.flag(2))
    case "focus": return focus(handle: handle, focused: call.flag(1))
    case "pointer":
        return pointer(handle: handle, event: call.integer(1), button: call.integer(2), clicks: call.integer(3),
                       modifiers: call.integer(4), x: call.number(5), y: call.number(6))
    case "wheel":
        return wheel(handle: handle, distance: call.integer(1), modifiers: call.integer(2), x: call.number(3),
                     y: call.number(4))
    case "selected_text": return selectedText(handle: handle)
    case "layout":
        return layout(handle: handle, width: call.integer(1), height: call.integer(2), inset: call.integer(3),
                      scale: call.number(4), paddingTop: call.number(5), paddingRight: call.number(6),
                      paddingBottom: call.number(7), paddingLeft: call.number(8), pointSize: call.number(9),
                      lineHeight: call.number(10), advance: call.number(11), ascent: call.number(12),
                      xHeight: call.number(13), ascender: call.number(14), underlinePosition: call.number(15),
                      underlineThickness: call.number(16), boxStroke: call.number(17))
    case "default_theme": return defaultTheme(dark: call.flag(0))
    case "theme": return theme(handle: handle)
    case "frame":
        return frame(handle: handle, marksLinks: call.flag(1), showsCursor: call.flag(2), focused: call.flag(3),
                     time: call.number(4), cursorBlinks: call.flag(5), cursorShape: call.integer(6),
                     reducesMotion: call.flag(7), accent: call.integer(8))
    case "scroll_to": scroll(handle: handle, to: call.integer(1))
    case "end_scroll": endScroll(handle: handle)
    case "scroll_to_latest": scrollToLatest(handle: handle)
    case "reset":
        reset(handle: handle, columns: call.integer(1), rows: call.integer(2), newShell: call.flag(3),
              historyLimit: call.integer(4))
    default: fatalError("NativeReplay can't call thrush_\(call.name).")
    }
    return nil
}

var differing: [String] = []
for call in try JSONDecoder().decode([Call].self, from: FileHandle.standardInput.readDataToEndOfFile()) {
    if let input = call.input { input.copyBytes(to: inputBuffer(count: input.count), count: input.count) }
    let same = make(call) == call.result
        && call.output.map { $0.elementsEqual(UnsafeBufferPointer(start: outputBuffer(), count: $0.count)) } ?? true
    if !same, differing.last != call.at { differing.append(call.at) }
}
for place in differing.prefix(20) { print("differs from native: \(place)") }
exit(differing.isEmpty ? 0 : 1)
