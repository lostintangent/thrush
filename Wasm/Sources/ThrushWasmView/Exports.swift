import ThrushCore

// The JavaScript classes reach each terminal by its handle and pass bytes through linear memory. A call copies
// a chunk, a key, text or a theme into the input buffer, and reads a reply, input for the program, a replay, a
// layout or a frame from the output buffer. Each buffer stays put until the next call that names it, which may
// move it to grow.
//
// Two modules compile this file. ThrushWasmView sets VIEW for the exports a browser's views call, and
// ThrushWasmCore sets CORE for replay, which only a server's terminals call. NativeReplay sets both, so the
// identity check runs these same calls natively.

nonisolated(unsafe) private var terminals: [Terminal?] = []
#if VIEW
/// What a browser's view keeps beside each terminal it shows.
nonisolated(unsafe) private var views: [View?] = []
#endif
nonisolated(unsafe) private var input = Bytes()
nonisolated(unsafe) private var output = Bytes()

/// Makes a blank terminal that keeps up to `historyLimit` rows of history and returns its handle, reusing a
/// disposed terminal's.
@_expose(wasm, "thrush_new")
func newTerminal(columns: Int, rows: Int, historyLimit: Int) -> Int {
    let terminal = Terminal(size: .init(columns: columns, rows: rows), historyLimit: historyLimit)
    if let free = terminals.firstIndex(where: { $0 == nil }) {
        terminals[free] = terminal
        return free
    }
    terminals.append(terminal)
    #if VIEW
    views.append(nil)
    #endif
    return terminals.count - 1
}

@_expose(wasm, "thrush_dispose")
func dispose(handle: Int) {
    terminals[handle] = nil
    #if VIEW
    views[handle] = nil
    #endif
}

/// The input buffer, with room for at least `count` bytes.
@_expose(wasm, "thrush_input")
func inputBuffer(count: Int) -> UnsafeMutablePointer<UInt8> {
    input.reserve(count)
}

/// Writes the first `count` bytes of the input buffer to a terminal, and returns the length of
/// the reply it leaves in the output buffer.
@_expose(wasm, "thrush_write")
func write(handle: Int, count: Int) -> Int {
    let bytes = UnsafeBufferPointer(start: input.base, count: count)
    return output.store(terminals[handle]!.write(bytes))
}

@_expose(wasm, "thrush_resize")
func resize(handle: Int, columns: Int, rows: Int) {
    terminals[handle]!.resize(to: .init(columns: columns, rows: rows))
}

/// Returns whether the shell waits at a prompt it draws again whole, so it's sure to draw for a new grid, which a client
/// or server that paces its PTY's grids waits for. A disposed terminal's handle, -1, has none.
func keepsPromptRows(handle: Int) -> Bool {
    handle >= 0 && terminals[handle]!.keepsPromptRows
}

@_expose(wasm, "thrush_output")
func outputBuffer() -> UnsafeMutablePointer<UInt8> {
    output.base
}

#if CORE
/// Leaves the bytes that redraw this terminal on a blank one in the output buffer, and returns
/// their length.
@_expose(wasm, "thrush_replay")
func replay(handle: Int) -> Int {
    output.store(terminals[handle]!.replay())
}

/// Exposes `keepsPromptRows(handle:)` to a server's TerminalServer, which paces its shells' grids. A view's client
/// reads it inside its own module.
@_expose(wasm, "thrush_keeps_prompt_rows")
func exposedKeepsPromptRows(handle: Int) -> Bool { keepsPromptRows(handle: handle) }
#endif

#if VIEW
// MARK: Input

// Each encodes what a person does under the modes the program set, leaves the bytes for the program in the output
// buffer and returns their length. What a person types goes to the program from the latest and lets go of the
// selection, except Shift-Page Up and Shift-Page Down, which page through history and return -1.

/// Encodes a key that types no character, with `modifiers` adding Shift 1, Alt 2 and Control 4. `key` counts Up,
/// Down, Right, Left, Home, End, Page Up, Page Down, Delete, Enter, Escape, Backspace, Tab and Insert from 0, then
/// F1 to F12.
@_expose(wasm, "thrush_key")
func key(handle: Int, key: Int, modifiers: Int) -> Int {
    let keys: [Terminal.Input.Key] = [.up, .down, .right, .left, .home, .end, .pageUp, .pageDown, .delete, .enter,
                                      .escape, .backspace, .tab, .insert]
    return type(handle, .key(key < keys.count ? keys[key] : .function(key - keys.count + 1),
                             modifiers: .init(rawValue: UInt8(truncatingIfNeeded: modifiers))))
}

/// Encodes a chord, such as Control-C, on the key that types `scalar` alone and `shifted` with Shift, or 0 where
/// that isn't known, with `modifiers` as `thrush_key` takes them.
@_expose(wasm, "thrush_character_key")
func characterKey(handle: Int, scalar: Int, shifted: Int, modifiers: Int) -> Int {
    guard let scalar = Unicode.Scalar(scalar) else { return 0 }
    return type(handle, .key(.character(scalar, shifted: shifted > 0 ? Unicode.Scalar(shifted) : nil),
                             modifiers: .init(rawValue: UInt8(truncatingIfNeeded: modifiers))))
}

/// Encodes ⌘←, or ⌘→ with `end`, as `Viewport.lineKey` finds it.
@_expose(wasm, "thrush_line_key")
func lineKey(handle: Int, end: Bool) -> Int {
    guard let view = views[handle] else { return 0 }
    return type(handle, view.viewport.lineKey(end: end))
}

/// Encodes the first `count` bytes of the input buffer as typed text, or as a paste.
@_expose(wasm, "thrush_text")
func text(handle: Int, count: Int, paste: Bool) -> Int {
    let text = String(decoding: UnsafeBufferPointer(start: input.base, count: count), as: UTF8.self)
    return type(handle, paste ? .paste(text) : .text(text))
}

/// Records whether the view has keyboard focus, and encodes the report a program asked for with mode 1004.
@_expose(wasm, "thrush_focus")
func focus(handle: Int, focused: Bool) -> Int {
    terminals[handle]!.setFocused(focused).map { encode(handle, $0) } ?? 0
}

/// Records whether the program hears input. While it doesn't, as while a client waits for its shell, the pointer
/// and every scroll are the reader's.
@_expose(wasm, "thrush_program_listens")
func programListens(handle: Int, listens: Bool) {
    views[handle]?.viewport.programListens = listens
}

// Out of line, so the exports that send input share one copy.
@inline(never)
private func encode(_ handle: Int, _ action: Terminal.Input, times: Int = 1) -> Int {
    output.store(withTerminal(handle) { $0.encode(action) }, times: times)
}

private func type(_ handle: Int, _ action: Terminal.Input) -> Int {
    let view = views[handle]
    if let pages = Viewport.pages(for: action) {
        view?.viewport.scrollPage(by: pages)
        return -1
    }
    let count = encode(handle, action)
    if count > 0, let view { view.redraws = view.viewport.prepareForInput(action) || view.redraws }
    return count
}

// MARK: Pointer

// A person's mouse at a point on the canvas, in device pixels from its top-left corner. The viewport decides
// whether the program hears it or the reader selects, as docs/design/README.md describes. Modifiers are those
// `thrush_key` takes, with 8 for the link modifier, ⌘ on Apple's platforms and Control elsewhere, and 16 where no
// pointer rests on the canvas, as for a finger or a mouse that left it. No command's bar shows there, so a finger's tap
// on one only focuses.

/// Hands the viewport what the mouse does: 0 presses `button` the `clicks` time in quick succession, 1 drags it and 2
/// releases it, where 0 is the left button, 1 the middle and 2 the right. 3 moves the pointer with no button down, and
/// 4 rests it where the link modifier changed or the pointer left. 5 is a finger's tap, which presses the link under it
/// unless the program tracks taps, and otherwise presses as 0 does. Leaves a report for the program in the output
/// buffer, and returns its length shifted left 6, then 32 beside a finished command, where the pointer is the arrow, 16
/// while a link is engaged, 8 when the selection, the engaged link or the command bar under the pointer changed or a
/// drag past the rows' top or bottom scrolls history, and what follows: 1 a report, 2 a selection, 3 the menu, 4
/// opening a link and 5 a plain click that did none of those. A click on the shell's command line is a plain click that
/// leaves the arrows that walk the shell's cursor there in the output buffer.
@_expose(wasm, "thrush_pointer")
func pointer(handle: Int, event: Int, button: Int, clicks: Int, modifiers: Int, x: Double,
             y: Double) -> Int {
    let flags = UInt8(truncatingIfNeeded: modifiers)
    let (modifiers, linkModifier) = (Terminal.Input.Modifiers(rawValue: flags & 7), flags & 8 != 0)
    let button: Terminal.Input.Pointer.Button = button == 0 ? .left : button == 1 ? .middle : .right
    return withViewport(handle) { viewport in
        func hovered() -> (ClosedRange<Int>?, Bool?) {
            (viewport.hoveredCommand?.rows, viewport.hoveredCommand?.left)
        }
        let before = (viewport.selection, viewport.engagedLink, hovered())
        var outcome = Viewport.PointerOutcome.none
        switch event {
        case 0, 5:
            if event == 5, viewport.pressLink(at: (x, y)) { break }
            outcome = viewport.press(button, clicks: clicks, modifiers: modifiers, linkModifier: linkModifier,
                                     at: (x, y))
        case 1: outcome = viewport.drag(button, modifiers: modifiers, at: (x, y))
        case 2:
            outcome = viewport.release(button, modifiers: modifiers, linkModifier: linkModifier, at: (x, y),
                                       finger: flags & 16 != 0)
        default:
            viewport.engageLink(at: (x, y), linkModifier: linkModifier)
            if event == 3 { outcome = viewport.hover(modifiers: modifiers, at: (x, y)) }
        }
        // A press keeps the bar it's on, so a click on it selects that command's output.
        if event != 0, event != 5 { viewport.hoverCommand(at: flags & 16 != 0 ? nil : (x, y)) }
        let after = hovered()
        var result: Int = (after.1 == false ? 32 : 0) | (viewport.engagedLink == nil ? 0 : 16)
            | (before.0 == viewport.selection && before.1 == viewport.engagedLink && before.2 == after
                && !viewport.scrollsSelection ? 0 : 8)
        switch outcome {
        case .report(let pointer): result |= encode(handle, .pointer(pointer)) << 6 | 1
        case .select: result |= 2
        case .menu: result |= 3
        case .open: result |= 4
        case .click: result |= 5
        case .arrows(let key, let count):
            // They're input, which takes the view to the latest as typing does.
            if viewport.prepareForInput() { result |= 8 }
            result |= encode(handle, .key(key), times: count) << 6 | 5
        case .none: break
        }
        return result
    } ?? 0
}

/// Leaves the shape the program gave the pointer with OSC 22 in the output buffer, as a CSS cursor name, and returns its
/// length, which is 0 while the view's own shows.
@_expose(wasm, "thrush_pointer_shape")
func pointerShape(handle: Int) -> Int {
    withViewport(handle) { output.store($0.source?.pointerShape ?? "") } ?? 0
}

/// A wheel turns `distance` device pixels toward newer lines at a point, with `modifiers` as `thrush_key` takes
/// them. A turn that begins on the screen while the program takes scrolling goes to the program until the scroll
/// ends, and leaves its steps for the program in the output buffer and returns their length. Otherwise it returns -1,
/// and the page's scroller takes the scroll.
@_expose(wasm, "thrush_wheel")
func wheel(handle: Int, distance: Int, modifiers: Int, x: Double, y: Double) -> Int {
    let modifiers = Terminal.Input.Modifiers(rawValue: UInt8(truncatingIfNeeded: modifiers))
    return withViewport(handle) { viewport in
        let joins = viewport.isScrolling
        viewport.beginScroll(offering: modifiers.contains(.shift) ? nil : distance)
        guard viewport.passes else {
            if !joins { viewport.endScroll() }
            return -1
        }
        let rows = viewport.pass(distance)
        var bytes: [UInt8] = []
        for step in viewport.wheel(rows, modifiers: modifiers, at: (x, y)) {
            bytes += withTerminal(handle) { $0.encode(.pointer(step)) }
        }
        return output.store(bytes)
    } ?? -1
}

/// The web or app link under a point, which the view covers with a link of the page's own. Leaves the left, top, width
/// and height of the link's run there in the output buffer, as floats in device pixels from the canvas's top-left
/// corner, then its URI as UTF-8, and returns the URI's length. Returns 0 off such a link.
@_expose(wasm, "thrush_link")
func link(handle: Int, x: Double, y: Double) -> Int {
    withViewport(handle) { viewport in
        guard let metrics = viewport.metrics, let cell = viewport.cell(at: (x, y)),
              let hit = viewport.link(at: (x, y)) else { return 0 }
        switch hit.link.destination {
        case .web, .app: break
        case .file, .inert: return 0
        }
        // The run is the stretch of the row around the cell that holds the same link.
        var lower = cell.column, upper = cell.column + 1
        while lower > 0, viewport.link(in: .init(row: cell.row, column: lower - 1))?.number == hit.number { lower -= 1 }
        while viewport.link(in: .init(row: cell.row, column: upper))?.number == hit.number { upper += 1 }
        let left = metrics.x(lower), top = metrics.y(cell.row - viewport.top) - Float(viewport.part)
        let uri = Array(hit.link.uri.utf8)
        var words = [left.bitPattern, top.bitPattern, (metrics.x(upper) - left).bitPattern,
                     Float(viewport.rowHeight).bitPattern]
        appendBytes(uri, to: &words)
        _ = output.store(words: words)
        return uri.count
    } ?? 0
}

/// Leaves the selected text in the output buffer as UTF-8, and returns its length, which is 0 with no selection.
@_expose(wasm, "thrush_selected_text")
func selectedText(handle: Int) -> Int {
    withViewport(handle) { viewport in
        guard let selection = viewport.selection, let source = viewport.source else { return 0 }
        return output.store(source.text(in: selection))
    } ?? 0
}

/// Glows the selection from the next frame, as a copy does.
@_expose(wasm, "thrush_glow_copy")
func glowCopy(handle: Int) {
    views[handle]?.viewport.rows.copyGlow.start()
}

/// Leaves the terminal's last `lines` lines in the output buffer as UTF-8, as a copy of them reads, and returns
/// their length. It reads the terminal, so it doesn't wait for the view to draw.
@_expose(wasm, "thrush_last_lines")
func lastLines(handle: Int, lines: Int) -> Int {
    output.store(withTerminal(handle) { $0.text(lastLines: lines) })
}

/// Works on a terminal in place. Reading a member that doesn't change it straight from the array copies the whole
/// terminal first.
private func withTerminal<Result>(_ handle: Int, _ body: (inout Terminal) -> Result) -> Result {
    body(&terminals[handle]!)
}

/// Works on a view's viewport in place. Reading a member that doesn't change it straight from the view copies the
/// whole viewport first.
private func withViewport(_ handle: Int, _ body: (inout Viewport) -> Int) -> Int? {
    guard let view = views[handle] else { return nil }
    return body(&view.viewport)
}

// MARK: Finding

// A find before the view's first frame keeps its query, and that frame makes a match current. Each frame
// reports the matches, and docs/design/find.md describes the rest.

/// Finds the first `count` bytes of the input buffer as UTF-8 and makes the next match current, or with `flags` 2
/// the previous one, matching case with `flags` 1. The view shows it at the next frame.
@_expose(wasm, "thrush_find")
func find(handle: Int, count: Int, flags: Int) {
    let query = String(decoding: UnsafeBufferPointer(start: input.base, count: count), as: UTF8.self)
    if flags & 2 == 0 {
        views[handle]?.viewport.findNext(query, matchCase: flags & 1 != 0)
    } else {
        views[handle]?.viewport.findPrevious(query, matchCase: flags & 1 != 0)
    }
}

/// Clears the query and selects the current match.
@_expose(wasm, "thrush_end_find")
func endFind(handle: Int) {
    views[handle]?.viewport.endFind()
}

// MARK: Drawing

// `thrush_layout` gives a terminal its view, and until then the calls below do nothing.

/// Lays out a view of the terminal on a canvas `width` × `height` device pixels, whose bottom `inset` pixels
/// something covers, with the padding and font numbers `GridMetrics` takes, and tells the terminal a cell's size in
/// pixels for a program that asks. A number the browser can't measure is NaN.
/// Leaves the layout in the output buffer as words, and returns their count:
/// - 0, 1: the columns and rows of the grid that fits
/// - 2, 3: the canvas width and height the terminal's grid takes
/// - 4, 5, 6: the row height, the baseline and a light box-drawing line's width, in pixels
/// - 7, 8, 9: the advance, a line's thickness and how far a curly underline swings, as floats
/// - 10: the grid's left edge, where curly and dotted underlines start their pattern, as a float
@_expose(wasm, "thrush_layout")
func layout(handle: Int, width: Int, height: Int, inset: Int, scale: Double, paddingTop: Double,
            paddingRight: Double, paddingBottom: Double, paddingLeft: Double, pointSize: Double, lineHeight: Double,
            advance: Double, ascent: Double, xHeight: Double, ascender: Double, underlinePosition: Double,
            underlineThickness: Double, boxStroke: Double) -> Int {
    let metrics = GridMetrics(scale: scale, pointSize: pointSize, lineHeight: lineHeight,
                              padding: (paddingTop, paddingRight, paddingBottom, paddingLeft), advance: advance,
                              ascent: ascent, xHeight: xHeight, ascender: ascender,
                              underline: underlinePosition.isNaN || underlineThickness.isNaN
                                  ? nil : (underlinePosition, underlineThickness),
                              boxStroke: boxStroke.isNaN ? nil : boxStroke)
    let view = views[handle] ?? View()
    view.width = width
    view.viewport.layout(height: height, metrics: metrics, inset: inset)
    views[handle] = view
    terminals[handle]!.cellPixels = metrics.cellPixels
    let fits = metrics.size(width: width, height: height, inset: inset)
    let canvas = metrics.canvas(for: terminals[handle]!.size)
    let decorations = metrics.decorations
    return output.store(words: [
        UInt32(fits.columns), UInt32(fits.rows), UInt32(canvas.width), UInt32(canvas.height),
        UInt32(metrics.rowHeightPixels), UInt32(metrics.baselinePixels), UInt32(metrics.boxStrokePixels),
        Float(metrics.advancePixels).bitPattern, decorations.thickness.bitPattern, decorations.curl.bitPattern,
        metrics.x(0).bitPattern,
    ])
}

/// Sets the app's theme from the first 25 words of the input buffer. The first 24 are each `0xrrggbb`: the foreground,
/// the background, the 16 ANSI colors, the cursor, the cursor foreground, the selection, the selection foreground, the
/// match and the current match. A foreground or match color past `0xffffff` is left for the core to derive. The last is
/// the background's opacity as a float. The background decides whether the theme is dark or light. Leaves the report a
/// program asked for with mode 2031 in the output buffer when that changes, and returns its length shifted left 1, plus
/// 1 when the theme is dark.
@_expose(wasm, "thrush_theme")
func theme(handle: Int) -> Int {
    func color(_ index: Int) -> Terminal.RGB {
        let word = UnsafeRawPointer(input.base).loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
        return Terminal.RGB(red: UInt8(truncatingIfNeeded: word >> 16), green: UInt8(truncatingIfNeeded: word >> 8),
                            blue: UInt8(truncatingIfNeeded: word))
    }
    func derived(_ index: Int) -> Terminal.RGB? {
        let word = UnsafeRawPointer(input.base).loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
        return word > 0xffffff ? nil : color(index)
    }
    let theme = TerminalTheme(
        palette: .init(foreground: color(0), background: color(1), ansi: (2..<18).map(color)),
        cursor: color(18), cursorForeground: derived(19), selection: color(20), selectionForeground: derived(21),
        match: derived(22), currentMatch: derived(23),
        backgroundOpacity: Double(UnsafeRawPointer(input.base).loadUnaligned(fromByteOffset: 24 * 4, as: Float.self))
    )
    if views[handle] == nil { views[handle] = View() }
    views[handle]!.theme = theme
    let report = terminals[handle]!.setPalette(theme.palette, cursor: theme.cursor).map { encode(handle, $0) } ?? 0
    return report << 1 | (terminals[handle]!.appearance == .dark ? 1 : 0)
}

/// Leaves the built-in dark or light theme in the output buffer as the 25 words `thrush_theme` takes, and
/// returns their count.
@_expose(wasm, "thrush_default_theme")
func defaultTheme(dark: Bool) -> Int {
    let theme = dark ? TerminalTheme.dark : TerminalTheme.light
    let palette = ([theme.palette.foreground, theme.palette.background] + theme.palette.ansi).map(word)
    return output.store(words: palette + [word(theme.cursor), theme.cursorForeground.map(word) ?? .max,
                                          word(theme.selection), theme.selectionForeground.map(word) ?? .max,
                                          theme.match.map(word) ?? .max, theme.currentMatch.map(word) ?? .max,
                                          Float(theme.backgroundOpacity).bitPattern])
}

/// Returns the color of the view's selected text, `0xrrggbb`, which the key row's chosen modifier takes too.
@_expose(wasm, "thrush_selection_foreground")
func selectionForeground(handle: Int) -> UInt32 {
    word(views[handle]!.theme.resolvedSelectionForeground)
}

private func word(_ color: Terminal.RGB) -> UInt32 {
    UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
}

/// Appends `bytes` to `words`, four to a word with the first in its lowest byte, padded with zeros.
@inline(never) // Out of line, so the link and the frame share one copy and the module stays smaller.
private func appendBytes(_ bytes: [UInt8], to words: inout [UInt32]) {
    let start = words.count
    words += repeatElement(0, count: (bytes.count + 3) / 4)
    // WebAssembly is little-endian, so each word's first byte is its lowest.
    words.withUnsafeMutableBytes { UnsafeMutableRawBufferPointer(rebasing: $0[(start * 4)...]).copyBytes(from: bytes) }
}

/// Takes the terminal's latest output into the view, scrolls history under a selection dragged past the rows' top or
/// bottom, and makes its frame at `time`, in seconds on the clock the browser draws by. Leaves the frame in the output
/// buffer as words, as `View.frame` lays them out, and returns their count, which is 0 until the view has something to
/// show. Unless `marksLinks`, as where a pointer finds them, a link shows nothing until it's engaged. Unless
/// `showsCursor`, as while a spinner covers it, the cursor doesn't draw. Unless `focused`, a block cursor outlines its
/// cell. With `cursorBlinks`, a focused cursor blinks unless the program chose a steady one, and unless the view
/// `reducesMotion`, blinking text fades. The cursor is a block, an underline or a bar for `cursorShape` 0, 1 or 2
/// until the program chooses its own. The bar of the command a jump lands on shows in `accent`, `0xrrggbb`, or in the
/// theme's blue while it's negative.
@_expose(wasm, "thrush_frame")
func frame(handle: Int, marksLinks: Bool, showsCursor: Bool, focused: Bool, time: Double, cursorBlinks: Bool,
           cursorShape: Int, reducesMotion: Bool, accent: Int) -> Int {
    guard let view = views[handle], let metrics = view.viewport.metrics else { return 0 }
    view.display(terminals[handle]!.snapshot(), at: time)
    _ = view.viewport.scrollSelection(at: time)
    let accent = accent < 0 ? nil : Terminal.RGB(red: UInt8(truncatingIfNeeded: accent >> 16),
                                                 green: UInt8(truncatingIfNeeded: accent >> 8),
                                                 blue: UInt8(truncatingIfNeeded: accent))
    let shape: Terminal.CursorShape = switch cursorShape {
    case 1: .underline
    case 2: .bar
    default: .block
    }
    return output.store(words: view.frame(metrics: metrics, marksLinks: marksLinks, showsCursor: showsCursor,
                                          focused: focused, at: time, cursorBlinks: cursorBlinks, cursorShape: shape,
                                          reducesMotion: reducesMotion, accent: accent))
}

/// How many seconds after `time` the view next changes on its own, as an animation, blinking, held synchronized
/// output or a selection dragged past the rows' top or bottom makes it, or NaN when nothing waits.
@_expose(wasm, "thrush_next_frame")
func nextFrame(handle: Int, time: Double) -> Double {
    guard let view = views[handle] else { return .nan }
    if view.viewport.scrollsSelection { return 0 }
    let next = min(view.viewport.rows.nextFrame(after: time) ?? .infinity, view.gate.deadline ?? .infinity)
    return next.isFinite ? max(0, next - time) : .nan
}

/// Shows a blinking cursor and starts its cycle again at `time`, as a keystroke does. Returns 1 when the cursor was
/// hidden, or input since the last restart took the view to the latest or let go of the selection, so the view
/// draws again at once. Otherwise the picture is the one already drawn.
@_expose(wasm, "thrush_restart_cursor_blink")
func restartCursorBlink(handle: Int, time: Double) -> Int {
    guard let view = views[handle] else { return 0 }
    defer { view.redraws = false }
    return view.viewport.rows.restartCursorBlink(at: time) || view.redraws ? 1 : 0
}

/// Starts over with a blank terminal for a replay or a new shell, which keeps the app's theme, its focus and the
/// view's layout. Zero columns keep the terminal's own grid, as a manual reset does, and a negative `historyLimit`
/// keeps its own limit. A new shell's screen starts below the previous shell's in history, where the reader's place
/// stays. Otherwise the view shows the last screen until it next draws, and then finds the reader's place in the
/// replay written before it.
@_expose(wasm, "thrush_reset")
func reset(handle: Int, columns: Int, rows: Int, newShell: Bool, historyLimit: Int) {
    let size = columns == 0 ? terminals[handle]!.size : .init(columns: columns, rows: rows)
    let limit = historyLimit < 0 ? nil : historyLimit
    if newShell {
        terminals[handle]!.startNewShell(at: size, historyLimit: limit)
    } else {
        terminals[handle]!.prepareForReplay(at: size, historyLimit: limit)
    }
    views[handle]?.replaces = newShell ? .newShell : .replay
}

/// Leaves the terminal's progress, title and working directory in the output buffer when any of them changed since
/// the last call, and returns their length, or 0 when none did. The progress is its OSC 9;4 state, 0 without one,
/// and its percent, then the title and the working directory follow as UTF-8 with a NUL between, which neither holds.
@_expose(wasm, "thrush_changes")
func changes(handle: Int) -> Int {
    let progress = terminals[handle]!.progress
    var report = [UInt8(progress?.state.number ?? 0), UInt8(progress?.percent ?? 0)]
    report += terminals[handle]!.title.utf8
    report.append(0)
    report += terminals[handle]!.workingDirectory.utf8
    guard let view = views[handle], report != view.report else { return 0 }
    view.report = report
    return output.store(report)
}

/// Returns whether the shell's line editor reads its line, so a client can type its command: it turned on bracketed
/// paste, or drew its prompt past the start of its line after marking it with OSC 133 A.
@_expose(wasm, "thrush_prompted")
func prompted(handle: Int) -> Bool {
    withTerminal(handle) { $0.modes.bracketedPaste || $0.promptMarked && $0.cursorColumn > 0 }
}

/// Returns how many times the terminal's last write rang the bell.
@_expose(wasm, "thrush_bells")
func bells(handle: Int) -> Int { terminals[handle]!.bells }

/// Leaves the notifications the terminal's last write posted in the output buffer, each as its title and body in
/// UTF-8, each ended by a NUL, which neither holds, and returns their length.
@_expose(wasm, "thrush_notifications")
func notifications(handle: Int) -> Int { output.store(terminals[handle]!.notificationText) }

/// Leaves the commands the terminal's last write started and ended in the output buffer, in order, one word each,
/// and returns the count. A start is 0, an end with no status is 1, and an end with a status is the status plus 2.
@_expose(wasm, "thrush_commands")
func commands(handle: Int) -> Int {
    var words: [UInt32] = []
    for event in terminals[handle]!.commandEvents {
        let word: UInt32 = switch event {
        case .start: 0
        case .end(let status): status.map { UInt32(bitPattern: $0) &+ 2 } ?? 1
        }
        words.append(word)
    }
    return output.store(words: words)
}

/// Takes the text the program last copied with OSC 52, leaves it in the output buffer as UTF-8 and returns its length,
/// or 0 when it copied nothing since the last call. Taking it keeps the terminal from holding megabytes after a copy.
@_expose(wasm, "thrush_copied")
func copied(handle: Int) -> Int {
    guard let text = terminals[handle]!.copiedText.take() else { return 0 }
    return output.store(text)
}

/// Leaves the theme's appearance in the output buffer for a program that asked to hear it with mode 2031, which a
/// shell a client comes back to hears again, and returns its length.
@_expose(wasm, "thrush_report")
func report(handle: Int) -> Int {
    terminals[handle]!.appearance.map { encode(handle, .appearance($0)) } ?? 0
}

/// Builds every row again in the next frame and numbers its glyphs from 0, for a renderer whose atlas
/// starts over.
@_expose(wasm, "thrush_reset_rows")
func resetRows(handle: Int) {
    views[handle]?.viewport.rows.reset()
}

/// Starts the terminal's view state over as its view goes, so a view that shows it next starts at the latest with
/// nothing selected or found, as a new view does. A client's terminal reads on without a view.
@_expose(wasm, "thrush_forget_view")
func forgetView(handle: Int) {
    views[handle] = View()
}

/// Stops both blinks and the animations as the view hides, so it shows again with its cursor shown and nothing left
/// to play.
@_expose(wasm, "thrush_stop_blinking")
func stopBlinking(handle: Int) {
    views[handle]?.viewport.rows.stopBlinking()
}

// MARK: Scrolling

// A person scrolls the view through the terminal's lines on the page's own scroller, which only moves the view, as
// docs/design/scrolling.md describes. Positions are in device pixels, and each frame reports the position and
// the latest beside its rows.

/// Moves the view to `position`, beginning a scroll or joining the one in progress.
@_expose(wasm, "thrush_scroll_to")
func scroll(handle: Int, to position: Int) {
    views[handle]?.viewport.beginScroll()
    views[handle]?.viewport.scroll(to: position)
}

/// How far the scroll in progress carries on when it stops where it is, which is to the latest within half a row
/// of it.
@_expose(wasm, "thrush_resting")
func resting(handle: Int) -> Int {
    guard let viewport = views[handle]?.viewport else { return 0 }
    return viewport.resting(at: viewport.position) - viewport.position
}

@_expose(wasm, "thrush_end_scroll")
func endScroll(handle: Int) {
    views[handle]?.viewport.endScroll()
}

@_expose(wasm, "thrush_scroll_to_latest")
func scrollToLatest(handle: Int) {
    views[handle]?.viewport.scrollToLatest()
}

/// Where ⌘↑ goes, or ⌘↓ unless `older`, from where a scroll in progress is headed, `from`, or from the position while
/// it's negative, as `Viewport.landOnCommand` finds it. The command it lands on shows its bar from the next frame.
/// Returns the position to scroll to, or -1 when there's nowhere to go.
@_expose(wasm, "thrush_land_on_command")
func landOnCommand(handle: Int, older: Bool, from: Int) -> Int {
    withViewport(handle) { $0.landOnCommand(older: older, from: from < 0 ? nil : from) ?? -1 } ?? -1
}

/// The viewport onto a terminal's lines, which draws them with the metrics and theme a browser gives.
private final class View {
    var viewport = Viewport()
    /// Starts active, since the browser asks for a frame only while the page shows.
    var gate = SynchronizedOutputGate()
    var theme = TerminalTheme.dark
    var width = 0
    /// What the terminal's next copy replaces the content the view shows with, if anything.
    var replaces: Replacement?
    /// The progress, title and working directory `thrush_changes` last reported.
    var report: [UInt8] = []
    /// Whether input since the cursor's blink last restarted took the view to the latest or let go of the selection,
    /// so the view draws again.
    var redraws = false
    private var generation: UInt64?

    enum Replacement {
        /// A replay, where the view finds the reader's place.
        case replay
        /// A new shell's screen below the previous shell's, which keeps its rows where they were.
        case newShell
    }

    /// Takes the terminal's latest copy at `time`, unless synchronized output holds it.
    func display(_ terminal: Terminal, at time: Double) {
        if let replacement = replaces {
            replaces = nil
            generation = terminal.generation
            gate.reset()
            viewport.replace(terminal, keepingPreviousShell: replacement == .newShell)
            return
        }
        let shown = terminal.generation != generation ? gate.submit(terminal, at: time) : gate.release(at: time)
        generation = terminal.generation
        if let shown { viewport.display(shown) }
    }

    /// The frame at the viewport's position, packed into words for JavaScript. Floats are their bit patterns,
    /// and text is UTF-8, padded with zeros to a whole word.
    ///
    /// It starts with 18 words: 1 when the color table follows or else 0, then the clip's top and bottom, the
    /// first new glyph number and how many there are, how many rows follow, the cursor's top as a float and its
    /// quad count, the position, the latest, the opacity blinking text draws at, and the left and top of the
    /// cursor's cell, all three as floats. The cell's are NaN while its row isn't shown, and it's there whether or
    /// not the cursor draws. Then come the left and top of the cell the spinner covers while the client waits, as
    /// floats, and its ink as `0xrrggbb`, as `Viewport.spinner` gives them, and last how many matches find has and
    /// the current match's number, counting from the newest at 1, or 0 when none is current.
    /// Then come the color table's 267 `0xrrggbb` words and the opacity the background draws at as a float, each row's
    /// id, top as a float, quad count and quads, the cursor's quads, the overlays' count and each overlay's top as a
    /// float, quad count, scale, center's x and y and opacity as floats, its clip's top and bottom, and quads, then the
    /// images' count and each image's id, version as its low word and its high word, rectangle in its box as x, y,
    /// width and height, texture's width and height, 1 when it's the alternate buffer's or else 0, its PNG's byte
    /// count, which is 0 when the frame doesn't carry it, and its bytes, and last each new glyph's key. A quad is
    /// `Quad`'s 8 fields in order. A kept row's quad count is `0xffffffff`, and it draws the quads it last had. A key
    /// starts with its kind, 0 for text and 1 for a box-drawing character, with 256 for bold and 512 for italic, then
    /// its tile's width. Text follows with the width its columns take, which its tile's width passes when it may draw
    /// across the next cell, then its byte count and its bytes. A box-drawing character follows with its steps' word
    /// count, then each step as 0 to fill at an alpha, x, y, width and height, 1 to move or 2 to draw a line to x and
    /// y, 3 for an arc's x1, y1, x2, y2 and radius, 5 for a curve's x1, y1, x2, y2, x and y, all floats, 4 to stroke or
    /// 6 to fill the path.
    func frame(metrics: GridMetrics, marksLinks: Bool, showsCursor: Bool, focused: Bool, at time: Double,
               cursorBlinks: Bool, cursorShape: Terminal.CursorShape, reducesMotion: Bool,
               accent: Terminal.RGB?) -> [UInt32] {
        guard let frame = viewport.frame(width: width, height: viewport.height, theme: theme, accent: accent,
                                          marksLinks: marksLinks, showsCursor: showsCursor, focused: focused, at: time,
                                          cursorBlinks: cursorBlinks, cursorShape: cursorShape,
                                          reducesMotion: reducesMotion)
        else { return [] }
        var words: [UInt32] = []
        words.reserveCapacity(21 + frame.rows.count * 3)
        var cell = (x: Float.nan, y: Float.nan)
        if let cursor = viewport.cursor {
            cell = (metrics.x(cursor.column), metrics.y(cursor.row) - Float(viewport.part))
        }
        words += [frame.colors == nil ? 0 : 1, UInt32(frame.clip.lowerBound), UInt32(frame.clip.upperBound),
                  frame.glyphs.lowerBound, UInt32(frame.glyphs.count), UInt32(frame.rows.count),
                  (frame.cursor?.top ?? 0).bitPattern, UInt32(frame.cursor?.quads.count ?? 0),
                  UInt32(viewport.position), UInt32(viewport.latest), frame.blinkOpacity.bitPattern,
                  cell.x.bitPattern, cell.y.bitPattern]
        let spinner = viewport.spinner(theme: theme)
        words += [metrics.x(spinner.column).bitPattern, (metrics.y(spinner.row) - Float(viewport.part)).bitPattern,
                  UInt32(spinner.ink.red) << 16 | UInt32(spinner.ink.green) << 8 | UInt32(spinner.ink.blue)]
        words += [UInt32(viewport.matches.count), UInt32(viewport.currentMatchNumber)]
        if let colors = frame.colors {
            for color in colors {
                words.append(UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue))
            }
            words.append(theme.backgroundOpacity(under: viewport.source?.programColors ?? .init()).bitPattern)
        }
        func append(_ quads: [Quad]) {
            for quad in quads {
                words += [quad.x.bitPattern, quad.y.bitPattern, quad.width.bitPattern, quad.height.bitPattern,
                          quad.paint, quad.material, quad.effects, quad.glyph]
            }
        }
        for row in frame.rows {
            words += [row.id, row.top.bitPattern, row.quads.map { UInt32($0.count) } ?? .max]
            append(row.quads ?? [])
        }
        append(frame.cursor?.quads ?? [])
        words.append(UInt32(frame.overlays.count))
        for overlay in frame.overlays {
            words += [overlay.top.bitPattern, UInt32(overlay.quads.count), overlay.scale.bitPattern,
                      overlay.center.x.bitPattern, overlay.center.y.bitPattern, overlay.opacity.bitPattern,
                      UInt32(overlay.clip.lowerBound), UInt32(overlay.clip.upperBound)]
            append(overlay.quads)
        }
        words.append(UInt32(frame.images.count))
        for image in frame.images {
            let png = image.png ?? []
            words += [image.id, UInt32(truncatingIfNeeded: image.version), UInt32(image.version >> 32),
                      UInt32(image.x), UInt32(image.y), UInt32(image.width), UInt32(image.height),
                      UInt32(image.textureWidth), UInt32(image.textureHeight), image.alternate ? 1 : 0,
                      UInt32(png.count)]
            appendBytes(png, to: &words)
        }
        let box = BoxDrawing(light: metrics.boxStrokePixels)
        for number in frame.glyphs {
            let key = viewport.rows.key(number)
            switch key {
            case .text(let text, let columns, _, let bold, let italic):
                let bytes = Array(text.utf8)
                words += [(bold ? 256 : 0) | (italic ? 512 : 0), UInt32(key.width(in: metrics)),
                          UInt32(GlyphKey.width(of: columns, in: metrics)), UInt32(bytes.count)]
                appendBytes(bytes, to: &words)
            case .box(let character, let width):
                words += [1, UInt32(width), 0]
                let count = words.count - 1
                for step in box.steps(character, width: width, height: metrics.rowHeightPixels) {
                    switch step {
                    case .fill(let x, let y, let alpha):
                        words += [0, Float(alpha).bitPattern, Float(x.lowerBound).bitPattern, Float(y.lowerBound).bitPattern,
                                  Float(x.count).bitPattern, Float(y.count).bitPattern]
                    case .move(let x, let y): words += [1, Float(x).bitPattern, Float(y).bitPattern]
                    case .line(let x, let y): words += [2, Float(x).bitPattern, Float(y).bitPattern]
                    case .arc(let x1, let y1, let x2, let y2, let radius):
                        words += [3] + [x1, y1, x2, y2, radius].map { Float($0).bitPattern }
                    case .curve(let x1, let y1, let x2, let y2, let x, let y):
                        words += [5] + [x1, y1, x2, y2, x, y].map { Float($0).bitPattern }
                    case .stroke: words.append(4)
                    case .fillPath: words.append(6)
                    }
                }
                words[count] = UInt32(words.count - count - 1)
            }
        }
        return words
    }
}
#endif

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

    /// Stores `bytes` `times` times over, and returns their length.
    mutating func store(_ bytes: [UInt8], times: Int = 1) -> Int {
        let base = UnsafeMutableRawPointer(reserve(bytes.count * times))
        bytes.withUnsafeBytes {
            guard let start = $0.baseAddress else { return }
            for time in 0..<times { (base + time * $0.count).copyMemory(from: start, byteCount: $0.count) }
        }
        return bytes.count * times
    }

    /// Stores `text` as UTF-8, and returns its length.
    mutating func store(_ text: String) -> Int { store(Array(text.utf8)) }

    /// Stores `words` in the machine's byte order, which is little-endian in WebAssembly, and returns the count.
    mutating func store(words: [UInt32]) -> Int {
        let base = UnsafeMutableRawPointer(reserve(words.count * 4))
        words.withUnsafeBytes { if let start = $0.baseAddress { base.copyMemory(from: start, byteCount: $0.count) } }
        return words.count
    }
}
