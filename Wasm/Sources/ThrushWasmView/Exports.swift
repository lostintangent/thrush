import ThrushCore

// The JavaScript classes reach each terminal by its handle and pass bytes through linear memory. A call copies
// a chunk, a key, text or a theme into the input buffer, and reads a reply, input for the program, a replay, a
// layout or a drawing from the output buffer. Each buffer stays put until the next call that names it, which may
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

/// Makes a blank terminal and returns its handle, reusing a disposed terminal's.
@_expose(wasm, "thrush_new")
func newTerminal(columns: Int32, rows: Int32) -> Int32 {
    let terminal = Terminal(size: .init(columns: Int(columns), rows: Int(rows)))
    if let free = terminals.firstIndex(where: { $0 == nil }) {
        terminals[free] = terminal
        return Int32(free)
    }
    terminals.append(terminal)
    #if VIEW
    views.append(nil)
    #endif
    return Int32(terminals.count - 1)
}

@_expose(wasm, "thrush_dispose")
func dispose(handle: Int32) {
    terminals[Int(handle)] = nil
    #if VIEW
    views[Int(handle)] = nil
    #endif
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

@_expose(wasm, "thrush_output")
func outputBuffer() -> UnsafeMutablePointer<UInt8> {
    output.base
}

#if CORE
/// Leaves the bytes that redraw this terminal on a blank one in the output buffer, and returns
/// their length.
@_expose(wasm, "thrush_replay")
func replay(handle: Int32) -> Int32 {
    output.store(terminals[Int(handle)]!.replay())
}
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
func key(handle: Int32, key: Int32, modifiers: Int32) -> Int32 {
    let keys: [Terminal.Input.Key] = [.up, .down, .right, .left, .home, .end, .pageUp, .pageDown, .delete, .enter,
                                      .escape, .backspace, .tab, .insert]
    let index = Int(key)
    return type(handle, .key(index < keys.count ? keys[index] : .function(index - keys.count + 1),
                             modifiers: .init(rawValue: UInt8(truncatingIfNeeded: modifiers))))
}

/// Encodes a chord on the key that types `scalar`, such as Control-C, with `modifiers` as `thrush_key` takes them.
@_expose(wasm, "thrush_character_key")
func characterKey(handle: Int32, scalar: Int32, modifiers: Int32) -> Int32 {
    guard let scalar = Unicode.Scalar(UInt32(bitPattern: scalar)) else { return 0 }
    return type(handle, .key(.character(Character(scalar)),
                             modifiers: .init(rawValue: UInt8(truncatingIfNeeded: modifiers))))
}

/// Encodes the first `count` bytes of the input buffer as typed text, or as a paste.
@_expose(wasm, "thrush_text")
func text(handle: Int32, count: Int32, paste: Bool) -> Int32 {
    let text = String(decoding: UnsafeBufferPointer(start: input.base, count: Int(count)), as: UTF8.self)
    return type(handle, paste ? .paste(text) : .text(text))
}

/// Records whether the view has keyboard focus, and encodes the report a program asked for with mode 1004.
@_expose(wasm, "thrush_focus")
func focus(handle: Int32, focused: Bool) -> Int32 {
    terminals[Int(handle)]!.setFocused(focused).map { encode(handle, $0) } ?? 0
}

/// Records whether the program hears input. While it doesn't, as while a session waits for its shell, the pointer
/// and every scroll are the reader's.
@_expose(wasm, "thrush_program_listens")
func programListens(handle: Int32, listens: Bool) {
    views[Int(handle)]?.viewport.programListens = listens
}

// Out of line, so the exports that send input share one copy.
@inline(never)
private func encode(_ handle: Int32, _ action: Terminal.Input) -> Int32 {
    output.store(terminals[Int(handle)]!.encode(action))
}

private func type(_ handle: Int32, _ action: Terminal.Input) -> Int32 {
    let view = views[Int(handle)]
    if let pages = Viewport.pages(for: action) {
        view?.viewport.scrollPage(by: pages)
        return -1
    }
    let count = encode(handle, action)
    if count > 0, let view { view.redraws = view.viewport.prepareForInput() || view.redraws }
    return count
}

// MARK: Pointer

// A person's mouse at a point on the canvas, in device pixels from its top-left corner. The viewport decides
// whether the program hears it or the reader selects, as docs/design/README.md describes. Modifiers are those
// `thrush_key` takes, with 8 for the link modifier, ⌘ on Apple's platforms and Control elsewhere.

/// Hands the viewport what the mouse does: 0 presses `button` the `clicks` time in quick succession, 1 drags it and
/// 2 releases it, where 0 is the left button, 1 the middle and 2 the right. 3 moves the pointer with no button down,
/// and 4 rests it where the link modifier changed or the pointer left. 5 is a finger's tap, which presses the link
/// under it unless the program tracks taps, and otherwise presses as 0 does. Leaves a report for the program in the
/// output buffer, and returns its length shifted left 5, then 16 while a link is engaged, 8 when the selection or the
/// engaged link changed, and what follows: 1 a report, 2 a selection, 3 the menu, 4 opening a link and 5 a plain
/// click that did none of those.
@_expose(wasm, "thrush_pointer")
func pointer(handle: Int32, event: Int32, button: Int32, clicks: Int32, modifiers: Int32, x: Double,
             y: Double) -> Int32 {
    let flags = UInt8(truncatingIfNeeded: modifiers)
    let (modifiers, linkModifier) = (Terminal.Input.Modifiers(rawValue: flags & 7), flags & 8 != 0)
    let button: Terminal.Input.Pointer.Button = button == 0 ? .left : button == 1 ? .middle : .right
    return withViewport(handle) { viewport in
        let before = (viewport.selection, viewport.engagedLink)
        var outcome = Viewport.PointerOutcome.none
        switch event {
        case 0, 5:
            if event == 5, viewport.pressLink(at: (x, y)) { break }
            outcome = viewport.press(button, clicks: Int(clicks), modifiers: modifiers, linkModifier: linkModifier,
                                     at: (x, y))
        case 1: outcome = viewport.drag(button, modifiers: modifiers, at: (x, y))
        case 2: outcome = viewport.release(button, modifiers: modifiers, linkModifier: linkModifier, at: (x, y))
        default:
            viewport.engageLink(at: (x, y), linkModifier: linkModifier)
            if event == 3 { outcome = viewport.hover(modifiers: modifiers, at: (x, y)) }
        }
        var result: Int32 = (viewport.engagedLink == nil ? 0 : 16)
            | (before == (viewport.selection, viewport.engagedLink) ? 0 : 8)
        switch outcome {
        case .report(let pointer): result |= encode(handle, .pointer(pointer)) << 5 | 1
        case .select: result |= 2
        case .menu: result |= 3
        case .open: result |= 4
        case .click: result |= 5
        case .none: break
        }
        return result
    } ?? 0
}

/// A wheel turns `distance` device pixels toward newer lines at a point, with `modifiers` as `thrush_key` takes
/// them. A turn that begins on the screen while the program takes scrolling goes to the program until the scroll
/// ends, and leaves its steps for the program in the output buffer and returns their length. Otherwise it returns -1,
/// and the page's scroller takes the scroll.
@_expose(wasm, "thrush_wheel")
func wheel(handle: Int32, distance: Int32, modifiers: Int32, x: Double, y: Double) -> Int32 {
    let modifiers = Terminal.Input.Modifiers(rawValue: UInt8(truncatingIfNeeded: modifiers))
    return withViewport(handle) { viewport in
        let joins = viewport.isScrolling
        viewport.beginScroll(toward: Int(distance), programTakesScrolling: viewport.programTakesScrolling
            && !modifiers.contains(.shift))
        guard viewport.passes else {
            if !joins { viewport.endScroll() }
            return -1
        }
        let rows = viewport.pass(Int(distance))
        var bytes: [UInt8] = []
        for step in viewport.wheel(rows, modifiers: modifiers, at: (x, y)) {
            bytes += terminals[Int(handle)]!.encode(.pointer(step))
        }
        return output.store(bytes)
    } ?? -1
}

/// The web or app link under a point, which the view covers with a link of the page's own. Leaves the left, top, width
/// and height of the link's run there in the output buffer, as floats in device pixels from the canvas's top-left
/// corner, then its URI as UTF-8, and returns the URI's length. Returns 0 off such a link.
@_expose(wasm, "thrush_link")
func link(handle: Int32, x: Double, y: Double) -> Int32 {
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
        words += repeatElement(0, count: (uri.count + 3) / 4)
        for (index, byte) in uri.enumerated() { words[4 + index / 4] |= UInt32(byte) << (index % 4 * 8) }
        _ = output.store(words: words)
        return Int32(uri.count)
    } ?? 0
}

/// Leaves the selected text in the output buffer as UTF-8, and returns its length, which is 0 with no selection.
@_expose(wasm, "thrush_selected_text")
func selectedText(handle: Int32) -> Int32 {
    withViewport(handle) { viewport in
        guard let selection = viewport.selection, let source = viewport.source else { return 0 }
        return output.store(source.text(in: selection))
    } ?? 0
}

/// Leaves the terminal's last `lines` lines in the output buffer as UTF-8, as a copy of them reads, and returns
/// their length. It reads the terminal, so it doesn't wait for the view to draw.
@_expose(wasm, "thrush_last_lines")
func lastLines(handle: Int32, lines: Int32) -> Int32 {
    output.store(terminals[Int(handle)]!.snapshot().text(lastLines: Int(lines)))
}

/// Works on a view's viewport in place. Reading a member that doesn't change it straight from the view copies the
/// whole viewport first.
private func withViewport(_ handle: Int32, _ body: (inout Viewport) -> Int32) -> Int32? {
    guard let view = views[Int(handle)] else { return nil }
    return body(&view.viewport)
}

// MARK: Finding

// A find before the view's first drawing keeps its query, and that drawing makes a match current. Each drawing
// reports the matches, and docs/design/find.md describes the rest.

/// Finds the first `count` bytes of the input buffer as UTF-8 and makes the next match current, or with `flags` 2
/// the previous one, matching case with `flags` 1. The view shows it at the next drawing.
@_expose(wasm, "thrush_find")
func find(handle: Int32, count: Int32, flags: Int32) {
    let query = String(decoding: UnsafeBufferPointer(start: input.base, count: Int(count)), as: UTF8.self)
    if flags & 2 == 0 {
        views[Int(handle)]?.viewport.findNext(query, matchCase: flags & 1 != 0)
    } else {
        views[Int(handle)]?.viewport.findPrevious(query, matchCase: flags & 1 != 0)
    }
}

/// Clears the query and selects the current match.
@_expose(wasm, "thrush_end_find")
func endFind(handle: Int32) {
    views[Int(handle)]?.viewport.endFind()
}

// MARK: Drawing

// `thrush_layout` gives a terminal its view, and until then the calls below do nothing.

/// Lays out a view of the terminal on a canvas `width` × `height` device pixels, whose bottom `inset` pixels
/// something covers, with the padding and font numbers `GridMetrics` takes. A number the browser can't measure is
/// NaN.
/// Leaves the layout in the output buffer as words, and returns their count:
/// - 0, 1: the columns and rows of the grid that fits
/// - 2, 3: the canvas width and height the terminal's grid takes
/// - 4, 5, 6: the row height, the baseline and a light box-drawing line's width, in pixels
/// - 7, 8, 9: the advance, a line's thickness and how far a curly underline swings, as floats
/// - 10: the grid's left edge, where curly and dotted underlines start their pattern, as a float
@_expose(wasm, "thrush_layout")
func layout(handle: Int32, width: Int32, height: Int32, inset: Int32, scale: Double, paddingTop: Double,
            paddingRight: Double, paddingBottom: Double, paddingLeft: Double, pointSize: Double, lineHeight: Double,
            advance: Double, ascent: Double, xHeight: Double, ascender: Double, underlinePosition: Double,
            underlineThickness: Double, boxStroke: Double) -> Int32 {
    let metrics = GridMetrics(scale: scale, pointSize: pointSize, lineHeight: lineHeight,
                              padding: (paddingTop, paddingRight, paddingBottom, paddingLeft), advance: advance,
                              ascent: ascent, xHeight: xHeight, ascender: ascender,
                              underline: underlinePosition.isNaN || underlineThickness.isNaN
                                  ? nil : (underlinePosition, underlineThickness),
                              boxStroke: boxStroke.isNaN ? nil : boxStroke)
    let index = Int(handle)
    let view = views[index] ?? View()
    view.metrics = metrics
    view.width = Int(width)
    view.height = Int(height)
    view.viewport.layout(height: Int(height), metrics: metrics, inset: Int(inset))
    views[index] = view
    let fits = metrics.size(width: Int(width), height: Int(height), inset: Int(inset))
    let canvas = metrics.canvas(for: terminals[index]!.size)
    let decorations = metrics.decorations
    return output.store(words: [
        UInt32(fits.columns), UInt32(fits.rows), UInt32(canvas.width), UInt32(canvas.height),
        UInt32(metrics.rowHeightPixels), UInt32(metrics.baselinePixels), UInt32(metrics.boxStrokePixels),
        Float(metrics.advancePixels).bitPattern, decorations.thickness.bitPattern, decorations.curl.bitPattern,
        metrics.x(0).bitPattern,
    ])
}

/// Sets the app's theme from the first 24 words of the input buffer, each `0xrrggbb`: the foreground, the
/// background, the 16 ANSI colors, the cursor, the cursor foreground, the selection, the selection foreground, the
/// match and the current match. A foreground or match color past `0xffffff` is left for the core to derive. The
/// background decides whether the theme is dark or light. Leaves the report a program asked for with mode 2031 in
/// the output buffer when that changes, and returns its length shifted left 1, plus 1 when the theme is dark.
@_expose(wasm, "thrush_theme")
func theme(handle: Int32) -> Int32 {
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
        match: derived(22), currentMatch: derived(23)
    )
    let index = Int(handle)
    if views[index] == nil { views[index] = View() }
    views[index]!.theme = theme
    let report = terminals[index]!.setPalette(theme.palette, cursor: theme.cursor).map { encode(handle, $0) } ?? 0
    return report << 1 | (terminals[index]!.appearance == .dark ? 1 : 0)
}

/// Leaves the built-in dark or light theme in the output buffer as the 24 words `thrush_theme` takes, and
/// returns their count.
@_expose(wasm, "thrush_default_theme")
func defaultTheme(dark: Bool) -> Int32 {
    let theme = dark ? TerminalTheme.dark : TerminalTheme.light
    let palette = ([theme.palette.foreground, theme.palette.background] + theme.palette.ansi).map(word)
    return output.store(words: palette + [word(theme.cursor), theme.cursorForeground.map(word) ?? .max,
                                          word(theme.selection), theme.selectionForeground.map(word) ?? .max,
                                          theme.match.map(word) ?? .max, theme.currentMatch.map(word) ?? .max])
}

/// Returns the color of the view's selected text, `0xrrggbb`, which the key row's chosen modifier takes too.
@_expose(wasm, "thrush_selection_foreground")
func selectionForeground(handle: Int32) -> UInt32 {
    word(views[Int(handle)]!.theme.resolvedSelectionForeground)
}

private func word(_ color: Terminal.RGB) -> UInt32 {
    UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
}

/// Takes the terminal's latest output into the view and draws it at `time`, in seconds on the clock the browser
/// draws by. Leaves the drawing in the output buffer as words, as `View.draw` lays them out, and returns their count,
/// which is 0 until the view has something to show. Unless `marksLinks`, as where a pointer finds them, a link
/// shows nothing until it's engaged. Unless `showsCursor`, as while a spinner covers it, the cursor doesn't draw.
/// Unless `focused`, a block cursor outlines its cell. With `blinksCursor`, a focused cursor blinks unless the
/// program chose a steady one, and unless the view `reducesMotion`, blinking text fades.
@_expose(wasm, "thrush_draw")
func draw(handle: Int32, marksLinks: Bool, showsCursor: Bool, focused: Bool, time: Double, blinksCursor: Bool,
          reducesMotion: Bool) -> Int32 {
    let index = Int(handle)
    guard views[index]?.metrics != nil else { return 0 }
    views[index]!.display(terminals[index]!.snapshot(), at: time)
    return output.store(words: views[index]!.draw(marksLinks: marksLinks, showsCursor: showsCursor, focused: focused,
                                                   at: time, blinksCursor: blinksCursor,
                                                   reducesMotion: reducesMotion))
}

/// How many seconds after `time` the view next changes on its own, as blinking or held synchronized output makes
/// it, or NaN when nothing waits.
@_expose(wasm, "thrush_next_draw")
func nextDraw(handle: Int32, time: Double) -> Double {
    guard let view = views[Int(handle)] else { return .nan }
    let next = min(view.viewport.rows.nextDraw(after: time) ?? .infinity, view.gate.deadline ?? .infinity)
    return next.isFinite ? max(0, next - time) : .nan
}

/// Shows a blinking cursor and starts its cycle again at `time`, as a keystroke does. Returns 1 when the cursor was
/// hidden, or input since the last restart took the view to the latest or let go of the selection, so the view
/// draws again at once. Otherwise the picture is the one already drawn.
@_expose(wasm, "thrush_restart_cursor_blink")
func restartCursorBlink(handle: Int32, time: Double) -> Int32 {
    guard let view = views[Int(handle)] else { return 0 }
    defer { view.redraws = false }
    return view.viewport.rows.restartCursorBlink(at: time) || view.redraws ? 1 : 0
}

/// Starts over with a blank terminal for a replay or a new shell, which keeps the app's theme, its focus and the
/// view's layout. The view shows the last screen until it next draws, and then finds the reader's place in the
/// replay written before it.
@_expose(wasm, "thrush_reset")
func reset(handle: Int32) {
    let index = Int(handle)
    terminals[index]!.prepareForReplay(at: terminals[index]!.size)
    views[index]?.replaces = .replay
}

/// Starts over at `columns` by `rows` for the replay a session writes next, as `thrush_reset` does.
@_expose(wasm, "thrush_prepare_replay")
func prepareReplay(handle: Int32, columns: Int32, rows: Int32) {
    let index = Int(handle)
    terminals[index]!.prepareForReplay(at: .init(columns: Int(columns), rows: Int(rows)))
    views[index]?.replaces = .replay
}

/// Starts a session's new shell at `columns` by `rows` on a blank screen, with the previous shell's screen kept in
/// history above it, where the reader's place stays.
@_expose(wasm, "thrush_start_new_shell")
func startNewShell(handle: Int32, columns: Int32, rows: Int32) {
    let index = Int(handle)
    terminals[index]!.startNewShell(at: .init(columns: Int(columns), rows: Int(rows)))
    views[index]?.replaces = .newShell
}

/// Leaves the terminal's progress, title and working directory in the output buffer when any of them changed since
/// the last call, and returns their length, or 0 when none did. The progress is its OSC 9;4 state, 0 without one,
/// and its percent, then the title and the working directory follow as UTF-8 with a NUL between, which neither holds.
@_expose(wasm, "thrush_changes")
func changes(handle: Int32) -> Int32 {
    let index = Int(handle), progress = terminals[index]!.progress
    var report = [UInt8(progress?.state.number ?? 0), UInt8(progress?.percent ?? 0)]
    report += terminals[index]!.title.utf8
    report.append(0)
    report += terminals[index]!.workingDirectory.utf8
    guard let view = views[index], report != view.report else { return 0 }
    view.report = report
    return output.store(report)
}

/// Leaves the theme's appearance in the output buffer for a program that asked to hear it with mode 2031, which a
/// shell a session comes back to hears again, and returns its length.
@_expose(wasm, "thrush_report")
func report(handle: Int32) -> Int32 {
    terminals[Int(handle)]!.appearance.map { encode(handle, .appearance($0)) } ?? 0
}

/// Builds every row again in the next drawing and numbers its glyphs from 0, for a renderer whose atlas
/// starts over.
@_expose(wasm, "thrush_reset_rows")
func resetRows(handle: Int32) {
    views[Int(handle)]?.viewport.rows.reset()
}

// MARK: Scrolling

// A person scrolls the view through the terminal's lines on the page's own scroller, which only moves the view, as
// docs/design/scrolling.md describes. Positions are in device pixels, and each drawing reports the position and
// the latest beside its rows.

/// Moves the view to `position`, beginning a scroll or joining the one in progress.
@_expose(wasm, "thrush_scroll_to")
func scroll(handle: Int32, to position: Int32) {
    views[Int(handle)]?.viewport.beginScroll(toward: 0, programTakesScrolling: false)
    views[Int(handle)]?.viewport.scroll(to: Int(position))
}

/// How far the scroll in progress carries on when it stops where it is, which is to the latest within half a row
/// of it.
@_expose(wasm, "thrush_resting")
func resting(handle: Int32) -> Int32 {
    guard let viewport = views[Int(handle)]?.viewport else { return 0 }
    return Int32(viewport.resting(at: viewport.position) - viewport.position)
}

@_expose(wasm, "thrush_end_scroll")
func endScroll(handle: Int32) {
    views[Int(handle)]?.viewport.endScroll()
}

@_expose(wasm, "thrush_scroll_to_latest")
func scrollToLatest(handle: Int32) {
    views[Int(handle)]?.viewport.scrollToLatest()
}

/// The viewport onto a terminal's lines, which draws them with the metrics and theme a browser gives.
private final class View {
    var viewport = Viewport()
    /// Starts active, since the browser asks for a drawing only while the page shows.
    var gate = SynchronizedOutputGate()
    var metrics: GridMetrics?
    var theme = TerminalTheme.dark
    var width = 0
    var height = 0
    /// What the next snapshot replaces the content the view shows with, if anything.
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

    /// Takes the terminal's latest snapshot at `time`, unless synchronized output holds it.
    func display(_ snapshot: Terminal.Snapshot, at time: Double) {
        if let replacement = replaces {
            replaces = nil
            return replace(snapshot, keepingPreviousShell: replacement == .newShell)
        }
        var shown: SynchronizedOutputGate.Output?
        if snapshot.generation != generation {
            generation = snapshot.generation
            shown = gate.submit(snapshot, receivedAt: nil, at: time)
        } else {
            shown = gate.release(at: time)
        }
        if let shown { viewport.display(shown.snapshot) }
    }

    /// Shows another terminal's content, dropping whatever the gate held.
    func replace(_ snapshot: Terminal.Snapshot, keepingPreviousShell: Bool) {
        generation = snapshot.generation
        gate.reset()
        viewport.replace(snapshot, keepingPreviousShell: keepingPreviousShell)
    }

    /// The drawing at the viewport's position, packed into words for JavaScript. Floats are their bit patterns,
    /// and text is UTF-8, padded with zeros to a whole word.
    ///
    /// It starts with 18 words: flags, where 1 means the color table follows, 2 that the cursor draws and 4
    /// that a row blinks, then the clip's top and bottom, the first new glyph number and how many there are,
    /// how many rows follow, the cursor's top as a float and its quad count, the position, the latest, the
    /// opacity blinking text draws at, and the left and top of the cursor's cell, all three as floats. The cell's
    /// are NaN while its row isn't shown, and it's there whether or not the cursor draws. Then come the left and
    /// top of the cell the spinner covers while the session waits, as floats, and its ink as `0xrrggbb`, as
    /// `Viewport.spinner` gives them, and last how many matches find has and the current match's number, counting
    /// from the newest at 1, or 0 when none is current.
    /// Then come the color table's 266 `0xrrggbb` words, each row's id, top as a float, quad count and quads,
    /// the cursor's quads and each new glyph's key. A quad is `Quad`'s 8 fields in order. A kept row's quad
    /// count is `0xffffffff`, and it draws the quads it last had. A key starts with its kind, 0 for text and 1
    /// for a box-drawing character, with 256 for bold and 512 for italic, then its tile's width. Text follows
    /// with the width its columns take, which its tile's width passes when it may draw across the next cell, then
    /// its byte count and its bytes. A box-drawing character follows with its shapes' word
    /// count, then each fill as 0, its x and y ranges and its alpha as a float, and each stroke as 1 and its
    /// step count, then each step as 0 to move or 1 to draw a line to x and y, or 2 for an arc's x1, y1, x2, y2
    /// and radius, all floats.
    func draw(marksLinks: Bool, showsCursor: Bool, focused: Bool, at time: Double, blinksCursor: Bool,
              reducesMotion: Bool) -> [UInt32] {
        guard let metrics,
              let drawing = viewport.draw(width: width, height: height, theme: theme, marksLinks: marksLinks,
                                          showsCursor: showsCursor, focused: focused, at: time,
                                          blinksCursor: blinksCursor, reducesMotion: reducesMotion)
        else { return [] }
        var words: [UInt32] = []
        words.reserveCapacity(21 + drawing.rows.count * 3)
        let flags = (drawing.colors == nil ? 0 : 1) | (drawing.cursor == nil ? 0 : 2) | (drawing.blinks ? 4 : 0)
        var cell = (x: Float.nan, y: Float.nan)
        if let shown = viewport.shown, shown.rows.indices.contains(shown.cursorRow) {
            cell = (metrics.x(min(shown.cursorColumn, shown.size.columns - 1)),
                    metrics.y(shown.cursorRow) - Float(viewport.part))
        }
        words += [UInt32(flags), UInt32(drawing.clip.lowerBound), UInt32(drawing.clip.upperBound),
                  drawing.glyphs.lowerBound, UInt32(drawing.glyphs.count), UInt32(drawing.rows.count),
                  (drawing.cursor?.top ?? 0).bitPattern, UInt32(drawing.cursor?.quads.count ?? 0),
                  UInt32(viewport.position), UInt32(viewport.latest), drawing.blinkOpacity.bitPattern,
                  cell.x.bitPattern, cell.y.bitPattern]
        let spinner = viewport.spinner(theme: theme)
        words += [metrics.x(spinner.column).bitPattern, (metrics.y(spinner.row) - Float(viewport.part)).bitPattern,
                  UInt32(spinner.ink.red) << 16 | UInt32(spinner.ink.green) << 8 | UInt32(spinner.ink.blue)]
        words += [UInt32(viewport.matches.count), UInt32(viewport.currentMatchNumber)]
        for color in drawing.colors ?? [] {
            words.append(UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue))
        }
        func append(_ quads: [Quad]) {
            for quad in quads {
                words += [quad.x.bitPattern, quad.y.bitPattern, quad.width.bitPattern, quad.height.bitPattern,
                          quad.paint, quad.material, quad.effects, quad.glyph]
            }
        }
        for row in drawing.rows {
            words += [row.id, row.top.bitPattern, row.quads.map { UInt32($0.count) } ?? .max]
            append(row.quads ?? [])
        }
        append(drawing.cursor?.quads ?? [])
        let box = BoxDrawing(light: metrics.boxStrokePixels)
        for number in drawing.glyphs {
            let key = viewport.rows.key(number)
            switch key {
            case .text(let text, let columns, _, let bold, let italic):
                let bytes = Array(text.utf8), start = words.count + 4
                words += [(bold ? 256 : 0) | (italic ? 512 : 0), UInt32(key.width(in: metrics)),
                          UInt32(GlyphKey.width(of: columns, in: metrics)), UInt32(bytes.count)]
                words += repeatElement(0, count: (bytes.count + 3) / 4)
                for (index, byte) in bytes.enumerated() { words[start + index / 4] |= UInt32(byte) << (index % 4 * 8) }
            case .box(let character, let width):
                words += [1, UInt32(width), 0]
                let count = words.count - 1
                for shape in box.shapes(character, width: width, height: metrics.rowHeightPixels) {
                    switch shape {
                    case .fill(let x, let y, let alpha):
                        words += [0, UInt32(x.lowerBound), UInt32(x.upperBound), UInt32(y.lowerBound),
                                  UInt32(y.upperBound), Float(alpha).bitPattern]
                    case .stroke(let steps):
                        words += [1, UInt32(steps.count)]
                        for step in steps {
                            switch step {
                            case .move(let x, let y): words += [0, Float(x).bitPattern, Float(y).bitPattern]
                            case .line(let x, let y): words += [1, Float(x).bitPattern, Float(y).bitPattern]
                            case .arc(let x1, let y1, let x2, let y2, let radius):
                                words += [2] + [x1, y1, x2, y2, radius].map { Float($0).bitPattern }
                            }
                        }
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

    mutating func store(_ bytes: [UInt8]) -> Int32 {
        let base = reserve(bytes.count)
        bytes.withUnsafeBufferPointer { if let start = $0.baseAddress { base.update(from: start, count: $0.count) } }
        return Int32(bytes.count)
    }

    /// Stores `text` as UTF-8, and returns its length.
    mutating func store(_ text: String) -> Int32 { store(Array(text.utf8)) }

    /// Stores `words` in the machine's byte order, which is little-endian in WebAssembly, and returns the count.
    mutating func store(words: [UInt32]) -> Int32 {
        let base = UnsafeMutableRawPointer(reserve(words.count * 4))
        words.withUnsafeBytes { if let start = $0.baseAddress { base.copyMemory(from: start, byteCount: $0.count) } }
        return Int32(words.count)
    }
}
