import ThrushCore

// The JavaScript class reaches each terminal by its handle and passes bytes through linear memory.
// It copies a chunk into the input buffer, and reads its reply or a replay from the output buffer.
// Each buffer stays put until the next call that names it, which may move it to grow.

nonisolated(unsafe) private var terminals: [Terminal?] = []
nonisolated(unsafe) private var input = Bytes()
nonisolated(unsafe) private var output = Bytes()
nonisolated(unsafe) private var frame: [UInt32] = []

/// Makes a blank terminal and returns its handle, reusing a disposed terminal's.
@_expose(wasm, "thrush_new")
func newTerminal(columns: Int32, rows: Int32) -> Int32 {
    let terminal = Terminal(size: .init(columns: Int(columns), rows: Int(rows)))
    if let free = terminals.firstIndex(where: { $0 == nil }) {
        terminals[free] = terminal
        return Int32(free)
    }
    terminals.append(terminal)
    return Int32(terminals.count - 1)
}

@_expose(wasm, "thrush_dispose")
func dispose(handle: Int32) {
    terminals[Int(handle)] = nil
}

/// The input buffer, with room for at least `count` bytes.
@_expose(wasm, "thrush_input")
func inputBuffer(count: Int32) -> UnsafeMutablePointer<UInt8> {
    input.reserve(Int(count))
}

/// Writes the first `count` bytes of the input buffer to a terminal, and returns the length of
/// the reply it leaves in the output buffer.
@_expose(wasm, "thrush_write")
func write(handle: Int32, count: Int32) -> Int32 {
    let bytes = UnsafeBufferPointer(start: input.base, count: Int(count))
    return output.store(terminals[Int(handle)]!.write(bytes))
}

@_expose(wasm, "thrush_resize")
func resize(handle: Int32, columns: Int32, rows: Int32) {
    terminals[Int(handle)]!.resize(to: .init(columns: Int(columns), rows: Int(rows)))
}

/// Leaves the bytes that redraw this terminal on a blank one in the output buffer, and returns
/// their length.
@_expose(wasm, "thrush_replay")
func replay(handle: Int32) -> Int32 {
    output.store(terminals[Int(handle)]!.replay())
}

@_expose(wasm, "thrush_output")
func outputBuffer() -> UnsafeMutablePointer<UInt8> {
    output.base
}

/// Writes the frame of a terminal's rows `rowsFromBottom` rows up from the bottom, and returns where
/// its words start. They stay put until the next frame of any terminal, which reuses them.
@_expose(wasm, "thrush_frame")
func frame(handle: Int32, rowsFromBottom: Int32) -> UnsafePointer<UInt32> {
    terminals[Int(handle)]!.frame(rowsFromBottom: Int(rowsFromBottom), into: &frame)
    // The array is global and nothing else touches it before the next frame, so its storage stays put.
    return frame.withUnsafeBufferPointer { $0.baseAddress! }
}

/// Leaves the bytes for the first `count` bytes of the input buffer, typed or pasted as UTF-8, in
/// the output buffer, and returns their length.
@_expose(wasm, "thrush_encode_text")
func encodeText(handle: Int32, count: Int32, paste: Int32) -> Int32 {
    let text = inputText(count)
    return output.store(terminals[Int(handle)]!.encode(paste != 0 ? .paste(text) : .text(text)))
}

/// Leaves the bytes for a key in the output buffer, and returns their length. Keys 0 through 13 are
/// named in the order `keys` lists them. Key 14 is the function key `number`, and key 15 the
/// character that the first `number` bytes of the input buffer hold.
@_expose(wasm, "thrush_encode_key")
func encodeKey(handle: Int32, key: Int32, number: Int32, modifiers: Int32) -> Int32 {
    let keys: [Terminal.Input.Key] = [.up, .down, .right, .left, .home, .end, .pageUp, .pageDown, .delete, .enter,
                                      .escape, .backspace, .tab, .insert]
    let named: Terminal.Input.Key? = switch Int(key) {
    case keys.indices: keys[Int(key)]
    case keys.count: .function(Int(number))
    default: inputText(number).first.map { .character($0) }
    }
    guard let named else { return 0 }
    let modifiers = Terminal.Input.Modifiers(rawValue: UInt8(truncatingIfNeeded: modifiers))
    return output.store(terminals[Int(handle)]!.encode(.key(named, modifiers: modifiers)))
}

/// Leaves the bytes for a pointer event in the output buffer, and returns their length. The action
/// and button are numbered in the order `Pointer.Action` and `Pointer.Button` list them.
@_expose(wasm, "thrush_encode_pointer")
func encodePointer(handle: Int32, action: Int32, button: Int32, row: Int32, column: Int32, modifiers: Int32) -> Int32 {
    let actions: [Terminal.Input.Pointer.Action] = [.press, .release, .move]
    let buttons: [Terminal.Input.Pointer.Button] = [.left, .middle, .right, .none, .wheelUp, .wheelDown]
    let pointer = Terminal.Input.Pointer(actions[Int(action)], button: buttons[Int(button)], row: Int(row),
                                         column: Int(column),
                                         modifiers: .init(rawValue: UInt8(truncatingIfNeeded: modifiers)))
    return output.store(terminals[Int(handle)]!.encode(.pointer(pointer)))
}

/// Records whether the app shows a terminal with keyboard focus, and leaves the report a program
/// asked for in the output buffer, returning its length.
@_expose(wasm, "thrush_set_focused")
func setFocused(handle: Int32, focused: Int32) -> Int32 {
    terminals[Int(handle)]!.isFocused = focused != 0
    return output.store(terminals[Int(handle)]!.encode(.focus(focused != 0)))
}

/// Takes a theme from the input buffer as 19 colors of 0x00rrggbb: the foreground, the background,
/// the 16 ANSI colors and the cursor. When the theme turns dark or light, leaves the report a program
/// asked for in the output buffer, and returns its length.
@_expose(wasm, "thrush_set_theme")
func setTheme(handle: Int32, dark: Int32) -> Int32 {
    let colors = (0..<19).map { index in
        let packed = UnsafeRawPointer(input.base).loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
        return Terminal.RGB(red: UInt8(truncatingIfNeeded: packed >> 16), green: UInt8(truncatingIfNeeded: packed >> 8),
                            blue: UInt8(truncatingIfNeeded: packed))
    }
    var terminal = terminals[Int(handle)]!
    terminal.palette = .init(foreground: colors[0], background: colors[1], ansi: Array(colors[2..<18]))
    terminal.cursorColor = colors[18]
    let appearance: Terminal.Appearance = dark != 0 ? .dark : .light
    var report: [UInt8] = []
    if appearance != terminal.appearance {
        terminal.appearance = appearance
        report = terminal.encode(.appearance(appearance))
    }
    terminals[Int(handle)] = terminal
    return output.store(report)
}

/// Leaves the URI of the link a frame's cell names by `number` in the output buffer, and returns its
/// length, or -1 when no row holds that number.
@_expose(wasm, "thrush_link")
func link(handle: Int32, number: Int32) -> Int32 {
    guard let link = terminals[Int(handle)]!.link(number: UInt32(bitPattern: number)) else { return -1 }
    return output.store(Array(link.uri.utf8))
}

/// Leaves the text a program copied since the last call in the output buffer, and returns its length,
/// or -1 when it copied nothing.
@_expose(wasm, "thrush_take_copied")
func takeCopied(handle: Int32) -> Int32 {
    guard let text = terminals[Int(handle)]!.copiedText else { return -1 }
    terminals[Int(handle)]!.copiedText = nil
    return output.store(Array(text.utf8))
}

private func inputText(_ count: Int32) -> String {
    String(decoding: UnsafeBufferPointer(start: input.base, count: Int(count)), as: UTF8.self)
}

private struct Bytes {
    private(set) var base = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 16)
    private var capacity = 1 << 16

    mutating func reserve(_ count: Int) -> UnsafeMutablePointer<UInt8> {
        if count > capacity {
            base.deallocate()
            capacity = max(count, capacity * 2)
            base = .allocate(capacity: capacity)
        }
        return base
    }

    mutating func store(_ bytes: [UInt8]) -> Int32 {
        let base = reserve(bytes.count)
        bytes.withUnsafeBufferPointer { if let start = $0.baseAddress { base.update(from: start, count: $0.count) } }
        return Int32(bytes.count)
    }
}
