import Testing
@testable import ThrushCore
import ThrushFixtures

/// A Retina window's grid.
let metrics = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (5, 6, 4, 6), advance: 7.8,
                          ascent: 12, xHeight: 6, ascender: 9.5)

func draw(_ builder: inout RowBuilder, _ terminal: Terminal, metrics: GridMetrics = metrics,
          theme: TerminalTheme = .dark, selection: Selection? = nil, focused: Bool = true, at time: Double = 0,
          cursorBlinks: Bool = false, cursorShape: Terminal.CursorShape = .block,
          reducesMotion: Bool = false) -> Viewport.Frame {
    let canvas = metrics.canvas(for: terminal.size)
    return builder.frame(terminal.rows, of: terminal, cursorRow: terminal.cursorRow, width: canvas.width,
                         height: canvas.height, metrics: metrics, theme: theme, selection: selection,
                         focused: focused, at: time, cursorBlinks: cursorBlinks, cursorShape: cursorShape,
                         reducesMotion: reducesMotion)
}

/// A viewport of the terminal on the canvas its grid needs.
private func viewport(_ terminal: Terminal, metrics: GridMetrics = metrics) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: metrics.canvas(for: terminal.size).height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

private func draw(_ viewport: inout Viewport, accent: Terminal.RGB? = nil, at time: Double = 0,
                  reducesMotion: Bool = false) -> Viewport.Frame {
    let canvas = viewport.metrics!.canvas(for: viewport.terminal!.size)
    return viewport.frame(width: canvas.width, height: canvas.height, theme: .dark, accent: accent, at: time,
                          reducesMotion: reducesMotion)!
}

@Test func theCanvasAGridNeedsFitsThatGridAndNoMore() {
    // Some of these advances put an edge on a half pixel, where `x` and any formula of its own could round apart.
    for advance in stride(from: 5.0, through: 8.5, by: 0.01) {
        for scale in [1.0, 2.0, 3.0] {
            let metrics = GridMetrics(scale: scale, pointSize: 13, lineHeight: 1.3, padding: (5, 6, 4, 4),
                                      advance: advance, ascent: 12, xHeight: 6, ascender: 9.5)
            for columns in 2...240 {
                let size = Terminal.Size(columns: columns, rows: columns % 70 + 1)
                let canvas = metrics.canvas(for: size)
                #expect(metrics.size(width: canvas.width, height: canvas.height) == size)
                let less = metrics.size(width: canvas.width - 1, height: canvas.height - 1)
                #expect(less.columns == columns - 1 || columns == 2)
                #expect(less.rows == size.rows - 1 || size.rows == 1)
            }
        }
    }
}

@Test func aRowSendsItsQuadsOnceAndANewThemeBuildsOnlyTheRowsWhoseTextKeepsItsContrast() {
    var terminal = Terminal(columns: 10, rows: 3, "\(esc)[41mab\(esc)[0m ab\r\nab")
    var builder = RowBuilder()
    let first = draw(&builder, terminal)
    // The empty third row draws nothing, so the frame leaves it out.
    #expect(first.rowsBuilt == 3 && first.rows.count == 2 && first.rows.allSatisfy { $0.quads != nil })
    #expect(first.colors == Paint.table(.dark, .init()) && first.glyphs == 0..<2)

    terminal.write("\(esc)[1;9H")
    let moved = draw(&builder, terminal)
    #expect(moved.rowsBuilt == 0 && moved.colors == nil && moved.glyphs.isEmpty)
    #expect(moved.rows.map(\.id) == first.rows.map(\.id) && moved.rows.allSatisfy { $0.quads == nil })
    #expect(moved.cursor?.top == metrics.y(0) && first.cursor?.top == metrics.y(1))

    // Text on the theme's red takes its ink from the table, so only its row builds again.
    let light = draw(&builder, terminal, theme: .light)
    #expect(light.rowsBuilt == 1 && light.colors == Paint.table(.light, .init()))
    #expect(light.rows[0].id != first.rows[0].id && light.rows[1].id == first.rows[1].id)
    var glass = TerminalTheme.light
    glass.backgroundOpacity = 0.7
    #expect(draw(&builder, terminal, theme: glass).rowsBuilt == 0)
}

@Test func textOnTheThemesColorsKeepsItsContrastWhileAProgramsOwnColorsDrawAsItChose() throws {
    func rgb(_ hex: UInt32) -> Terminal.RGB {
        Terminal.RGB(red: UInt8(truncatingIfNeeded: hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8),
                     blue: UInt8(truncatingIfNeeded: hex))
    }
    // The ink of each glyph and line in the first row, left to right.
    func inks(_ text: String, theme: TerminalTheme = .light) throws -> [Terminal.RGB] {
        let terminal = Terminal(columns: 10, rows: 1, text)
        var builder = RowBuilder()
        let frame = draw(&builder, terminal, theme: theme)
        let colors = try #require(frame.colors)
        return try #require(frame.rows.first?.quads).filter { $0.material == Material.glyph || $0.y > 0 }.map {
            $0.paint & 0x80000000 == 0 ? colors[Int($0.paint)] : rgb($0.paint)
        }
    }
    let white = rgb(0xffffff), gray = rgb(0x757575), blue = rgb(0x005e9e)
    // Bright white on the theme's blue and on a standard blue, on the theme's background, on its own blue as hidden
    // text, as a powerline separator, as the program's own RGB pair, and a standard gray on the theme's blue.
    let line = "\(esc)[97;44ma\(esc)[48;5;24mb\(esc)[0;97mc\(esc)[34;44md"
        + "\(esc)[97;44m\u{E0B0}\(esc)[0;38;2;117;117;117;48;2;0;94;158me\(esc)[0;38;5;250;44mf"
    #expect(try inks(line) == [white, white, gray, blue, gray, gray, white])
    // Once the program sets the blue, it's the program's, so the standard gray on it is the program's own pair.
    #expect(try inks("\(esc)]4;4;#005e9e\u{7}\(esc)[38;5;250;44mf") == [rgb(0xbcbcbc)])
    // In the dark theme, text on its light blue takes black.
    #expect(try inks("\(esc)[97;44ma", theme: .dark) == [rgb(0x000000)])
    // An underline keeps its contrast too, under a blank cell as under text.
    #expect(try inks("\(esc)[38;5;250;44;4m ") == [white])
}

@Test func aThemeWithOnlyABackgroundAndACursorDrawsTheirTextInBlackOrWhite() throws {
    let black = Terminal.RGB(red: 0, green: 0, blue: 0), white = Terminal.RGB(red: 255, green: 255, blue: 255)
    let dark = TerminalTheme.dark.palette
    var theme = TerminalTheme(
        palette: .init(foreground: dark.foreground, background: .init(red: 0x1e, green: 0x1e, blue: 0x1e), ansi: dark.ansi),
        cursor: .init(red: 0x7e, green: 0xe7, blue: 0x87), selection: .init(red: 0x46, green: 0x6b, blue: 0x85))
    var terminal = Terminal(columns: 4, rows: 1, "ab\(esc)[H")
    // The colors of the block cursor's glyph and of the selected glyph beside it.
    func inks() throws -> [Terminal.RGB] {
        var builder = RowBuilder()
        let frame = draw(&builder, terminal, theme: theme,
                           selection: Selection(anchor: .init(row: 0, column: 1), head: .init(row: 0, column: 1)))
        let colors = try #require(frame.colors)
        let cursor = try #require(frame.cursor?.quads.first { $0.material == Material.glyph })
        let selected = try #require(frame.rows[0].quads?.first { $0.material == Material.glyph && $0.x == metrics.x(1) })
        return [colors[Int(cursor.paint)], colors[Int(selected.paint)]]
    }
    #expect(try inks() == [black, white])

    // A color the theme sets wins, except under a cursor the program sets, which takes its own black or white.
    let gray = Terminal.RGB(red: 0x30, green: 0x30, blue: 0x30), gold = Terminal.RGB(red: 0xff, green: 0xd4, blue: 0x76)
    theme.cursorForeground = gray
    theme.selectionForeground = gold
    #expect(try inks() == [gray, gold])
    terminal.write("\(esc)]12;#1f3a5f\u{7}")
    #expect(try inks() == [white, gold])
}

@Test func findsMatchesDrawUnderTheSelectionOverTheProgramsColorsAndRebuildOnlyTheRowsTheyChange() throws {
    let terminal = Terminal(columns: 6, rows: 3, "\(esc)[41mabab\(esc)[0m\r\nabab\r\nab")
    // The rows count from 4, as if history held 4 more, and the first match starts on the row above the screen's.
    let row4 = [Selection(anchor: .init(row: 3, column: 4), head: .init(row: 4, column: 1)),
                Selection(anchor: .init(row: 4, column: 2), head: .init(row: 4, column: 3))]
    let row5 = Selection(anchor: .init(row: 5, column: 0), head: .init(row: 5, column: 1))
    var builder = RowBuilder()
    func frame(current: Selection) -> Viewport.Frame {
        let canvas = metrics.canvas(for: terminal.size)
        return builder.frame(terminal.rows, of: terminal, cursorRow: terminal.cursorRow, width: canvas.width, height: canvas.height, metrics: metrics,
                            theme: .dark, firstRow: 4,
                            selection: Selection(anchor: .init(row: 4, column: 2), head: .init(row: 4, column: 2)),
                            matches: row4 + [row5], currentMatch: current, showsCursor: false)
    }
    // Each cell's paper and its glyph's ink, by column.
    func paints(_ quads: [Quad]?) -> [Int: [UInt32]] {
        Dictionary(grouping: (quads ?? []).filter { $0.material != Material.solid || $0.height > 4 },
                   by: { quad in (0..<6).last { metrics.x($0) <= quad.x }! }).mapValues { $0.map(\.paint) }
    }
    let first = frame(current: row5)
    let black = Terminal.RGB(red: 0, green: 0, blue: 0), white = Terminal.RGB(red: 255, green: 255, blue: 255)
    // The dark theme's yellow, and it mixed 35% over the background, each with the ink that reads on it.
    #expect(Array(first.colors?[262...265] ?? []) == [.init(red: 0x60, green: 0x53, blue: 0x2f), white,
                                                      .init(red: 0xf0, green: 0xb7, blue: 0x3f), black])
    #expect(paints(first.rows[0].quads) == [0: [Paint.match, Paint.match + 1], 1: [Paint.match, Paint.match + 1],
                                            2: [Paint.selection, Paint.selectionForeground],
                                            3: [Paint.match, Paint.match + 1]])
    #expect(paints(first.rows[1].quads) == [0: [Paint.currentMatch, Paint.currentMatch + 1],
                                            1: [Paint.currentMatch, Paint.currentMatch + 1], 2: [Paint.foreground], 3: [Paint.foreground]])
    #expect(frame(current: row5).rowsBuilt == 0)
    #expect(frame(current: row4[0]).rowsBuilt == 2)
}

@Test func theCursorTakesTheSelectionsInkOnlyWhenItsOwnRowIsSelected() {
    var terminal = Terminal(columns: 4, rows: 2, "\(esc)[6 qa\r\nb")
    let canvas = metrics.canvas(for: terminal.size)
    var builder = RowBuilder()
    // A row of history sits above the screen's rows, so the bar cursor is on the content's row 2.
    func cursorPaint(selecting row: Int) -> UInt32? {
        builder.frame(terminal.rows, of: terminal, cursorRow: terminal.cursorRow, width: canvas.width, height: canvas.height, metrics: metrics, theme: .dark,
                     firstRow: 1,
                     selection: Selection(anchor: .init(row: row, column: 0), head: .init(row: row, column: 3)))
            .cursor?.quads.first?.paint
    }
    #expect(cursorPaint(selecting: 2) == Paint.selectionForeground)
    #expect(cursorPaint(selecting: 1) == Paint.cursor)
    // A block cursor's cell takes the selection's colors swapped, as its own colors are.
    terminal.write("\(esc)[2 q")
    #expect(cursorPaint(selecting: 2) == Paint.selectionForeground)
}

@Test func rowsWithTheSameCellsAndMarksShareOneId() {
    var builder = RowBuilder()
    let frame = draw(&builder, Terminal(columns: 4, rows: 3),
                       selection: Selection(anchor: .init(row: 0, column: 0), head: .init(row: 2, column: 3)))
    #expect(frame.rowsBuilt == 1 && Set(frame.rows.map(\.id)).count == 1)
    #expect(frame.rows.map { $0.quads != nil } == [true, false, false])
    #expect(frame.rows.map(\.top) == [metrics.y(0), metrics.y(1), metrics.y(2)])
    // The selection's last fill ends at the grid's right edge, so the canvas holds every column.
    #expect(frame.rows[0].quads?.last.map { $0.x + $0.width } == metrics.x(4))
}

@Test func glyphNumbersNameTheirKeysUntilTheBuilderStartsOver() {
    let terminal = Terminal(columns: 8, rows: 1, "翼a\(esc)[1ma\(esc)[0m─a")
    var builder = RowBuilder()
    let frame = draw(&builder, terminal)
    let box = Int(metrics.x(5) - metrics.x(4))
    #expect(frame.glyphs.map(builder.key) == [.text("翼", columns: 2, room: 2, bold: false, italic: false),
                                                .text("a", columns: 1, room: 1, bold: false, italic: false),
                                                .text("a", columns: 1, room: 1, bold: true, italic: false), .box("─", width: box)])
    let glyphs = frame.rows[0].quads!.filter { $0.material == Material.glyph }
    #expect(glyphs.map(\.glyph) == [0, 1, 2, 3, 1])
    // A wide glyph's tile is its columns' advance rounded up, and its quad never samples past the cells' edge.
    #expect(glyphs[0].width == min(metrics.x(2) - metrics.x(0), Float((2 * metrics.advancePixels).rounded(.up))))
    #expect(glyphs[3].width == Float(box))

    builder.reset()
    let again = draw(&builder, terminal)
    #expect(again.glyphs == 0..<4 && again.colors != nil && again.rowsBuilt == 1)
    #expect(again.rows[0].id != frame.rows[0].id)

    let other = GridMetrics(scale: 3, pointSize: 13, lineHeight: 1.3, padding: (5, 6, 4, 6), advance: 7.8,
                            ascent: 12, xHeight: 6, ascender: 9.5)
    let sharper = draw(&builder, terminal, metrics: other)
    #expect(sharper.glyphs == 0..<4 && sharper.colors != nil && sharper.rowsBuilt == 1)
}

@Test func aClusterTakesOneGlyphForItsWholeText() {
    let terminal = Terminal(columns: 5, rows: 1, "e\u{301} \u{301}e👨‍👩‍👧")
    var builder = RowBuilder()
    let frame = draw(&builder, terminal)
    #expect(frame.glyphs.map(builder.key) == [.text("e\u{301}", columns: 1, room: 1, bold: false, italic: false),
                                                .text(" \u{301}", columns: 1, room: 1, bold: false, italic: false),
                                                .text("e", columns: 1, room: 1, bold: false, italic: false),
                                                .text("👨‍👩‍👧", columns: 2, room: 2, bold: false, italic: false)])
}

@Test func aGlyphMayDrawAcrossABlankNextCellOverItsBackground() throws {
    var terminal = Terminal(columns: 8, rows: 2, "⚠\(esc)[41m \(esc)[0m⚠b翼 ⚠\r\na")
    var builder = RowBuilder()
    let frame = draw(&builder, terminal)
    func text(_ text: String, _ columns: Int, room: Int) -> GlyphKey {
        .text(text, columns: columns, room: room, bold: false, italic: false)
    }
    // A blank next cell is room, and a filled one or the row's end isn't. ASCII fits its own cell.
    #expect(frame.glyphs.map(builder.key) == [text("⚠", 1, room: 2), text("⚠", 1, room: 1), text("b", 1, room: 1),
                                                text("翼", 2, room: 3), text("a", 1, room: 1)])
    let quads = try #require(frame.rows[0].quads)
    let glyphs = quads.filter { $0.material == Material.glyph }
    func reach(_ columns: Range<Int>) -> Float {
        min(metrics.x(columns.upperBound) - metrics.x(columns.lowerBound),
            Float(GlyphKey.width(of: columns.count, in: metrics)))
    }
    #expect(glyphs.map(\.x) == [0, 2, 3, 4, 7].map(metrics.x))
    #expect(glyphs.map(\.width) == [reach(0..<2), reach(2..<3), reach(3..<4), reach(4..<7), reach(7..<8)])
    // The blank cell's background draws first, so the glyph crossing it stays on top.
    let background = try #require(quads.firstIndex { $0.material == Material.solid && $0.x == metrics.x(1) })
    #expect(background < quads.firstIndex(of: glyphs[0])!)

    // The cursor's copy of the glyph keeps to its own cell, over the row's copy that crosses the next one.
    terminal.write("\(esc)[H")
    let cursor = try #require(draw(&builder, terminal).cursor).quads.filter { $0.material == Material.glyph }
    #expect(cursor.map(\.glyph) == [glyphs[0].glyph] && cursor.map(\.width) == [reach(0..<1)])
    // On a wide glyph's right half the cursor covers the whole glyph, as on its left.
    terminal.write("\(esc)[1;5H")
    let left = try #require(draw(&builder, terminal).cursor).quads
    terminal.write("\(esc)[1;6H")
    #expect(try #require(draw(&builder, terminal).cursor).quads == left)
}

@Test func boxCharactersBecomeWholePixelFillsOrOneStrokeWhereTheirLinesCross() {
    let box = BoxDrawing(light: 2)
    for height in [16, 17, 33] {
        guard case .fill(_, let top, 1)? = box.steps("▀", width: 9, height: height).first,
              case .fill(_, let bottom, 1)? = box.steps("▄", width: 9, height: height).first else {
            Issue.record("Half blocks are fills")
            return
        }
        #expect(top.upperBound == bottom.lowerBound && top.lowerBound == 0 && bottom.upperBound == height)
    }
    let cross = box.steps("╳", width: 9, height: 17)
    #expect(cross.count == 5 && cross.last == .stroke && cross.dropLast().allSatisfy { $0 != .stroke })
}

@Test func powerlineSeparatorsThatPointLeftMirrorThoseThatPointRight() {
    let box = BoxDrawing(light: 2)
    #expect(BoxDrawing.draws(0xE0B0) && BoxDrawing.draws(0xE0BF) && !BoxDrawing.draws(0xE0AF) && !BoxDrawing.draws(0xE0C0))
    func mirrored(_ step: BoxDrawing.Step) -> BoxDrawing.Step {
        switch step {
        case .move(let x, let y): .move(x: 9 - x, y: y)
        case .line(let x, let y): .line(x: 9 - x, y: y)
        case .curve(let x1, let y1, let x2, let y2, let x, let y): .curve(x1: 9 - x1, y1: y1, x2: 9 - x2, y2: y2, x: 9 - x, y: y)
        default: step
        }
    }
    // Arrows, chevrons, solid and thin half circles, and the lower and upper triangles.
    for (right, left) in [(0xE0B0, 0xE0B2), (0xE0B1, 0xE0B3), (0xE0B4, 0xE0B6), (0xE0B5, 0xE0B7), (0xE0B8, 0xE0BA),
                          (0xE0BC, 0xE0BE)] as [(UInt32, UInt32)] {
        let steps = box.steps(Unicode.Scalar(right)!, width: 9, height: 17)
        #expect(steps.contains(.fillPath) != steps.contains(.stroke))
        #expect(box.steps(Unicode.Scalar(left)!, width: 9, height: 17) == steps.map(mirrored), "\(right)")
    }
}

@Test func brailleDotsAreEvenlySpacedSquaresAcrossCellsAndRows() {
    let box = BoxDrawing(light: 2)
    func dots(_ character: Unicode.Scalar, width: Int, height: Int) -> [(x: Range<Int>, y: Range<Int>)] {
        box.steps(character, width: width, height: height).compactMap {
            guard case .fill(let x, let y, 1) = $0 else { return nil }
            return (x, y)
        }
    }
    #expect(BoxDrawing.draws(0x2800) && BoxDrawing.draws(0x28FF) && !BoxDrawing.draws(0x27FF) && !BoxDrawing.draws(0x2900))
    #expect(dots("\u{2800}", width: 16, height: 33).isEmpty)
    // Dots 1, 4, 7 and 8 are the corners: upper left, upper right, lower left and lower right.
    for (character, x, y) in [("\u{2801}", 2, 2), ("\u{2808}", 10, 2), ("\u{2840}", 2, 27), ("\u{2880}", 10, 27)]
        as [(Unicode.Scalar, Int, Int)] {
        let found = dots(character, width: 16, height: 33)
        #expect(found.count == 1 && found.first?.x == x..<(x + 4) && found.first?.y == y..<(y + 4), "\(character)")
    }
    // A 2× Mac's cells are 15 or 16 pixels wide and 33 tall, and a 3× iPhone's 23 or 24 wide and 54 tall. Across a
    // run of cells and rows, each dot is the same square and lies a whole step from the last, rounded either way.
    for (widths, height, size) in [([16, 15, 16, 15], 33, 4), ([23, 24, 23, 24], 54, 7)] {
        var columns: [Int] = [], left = 0
        for width in widths {
            let full = dots("⣿", width: width, height: height)
            #expect(full.count == 8 && full.allSatisfy { $0.x.count == size && $0.y.count == size })
            columns += Set(full.map(\.x.lowerBound)).sorted().map { left + $0 }
            left += width
        }
        let rows = (0..<3).flatMap { row in Set(dots("⣿", width: widths[0], height: height).map(\.y.lowerBound)).sorted()
            .map { row * height + $0 } }
        for (starts, step) in [(columns, Double(left) / Double(columns.count)), (rows, Double(height) / 4)] {
            let gaps = zip(starts, starts.dropFirst()).map { $1 - $0 }
            #expect(gaps.allSatisfy { Double($0) == step.rounded(.down) || Double($0) == step.rounded(.up) }, "\(gaps)")
        }
    }
}

@Test func blinkingTextDrawsHiddenAnywhereInItsHiddenWindowHoweverItGotThere() {
    let terminal = Terminal(columns: 4, rows: 1, "\(esc)[5mH")
    let hiddenFrom = TextBlink.shown + TextBlink.fadeOut, hiddenUntil = TextBlink.period - TextBlink.fadeIn
    var jumping = RowBuilder()
    for cycle in stride(from: 0, to: 2_000, by: 37) {
        let start = 86_400 + Double(cycle) * TextBlink.period
        for offset in [0.001, 0.1, 0.2, 0.299] {
            let time = start + hiddenFrom + offset
            var fresh = RowBuilder()
            let frame = draw(&fresh, terminal, at: time)
            #expect(frame.blinks && frame.blinkOpacity == 0, "At \(time)")
            // It sleeps until the fade in.
            #expect(abs(fresh.nextFrame(after: time)! - (start + hiddenUntil)) < 1e-6, "At \(time)")
            // A view that last drew mid-fade, and missed every frame since, still draws it hidden.
            let midFade = start + TextBlink.shown + TextBlink.fadeOut / 2
            let fading = draw(&jumping, terminal, at: midFade)
            #expect(fading.blinkOpacity > 0 && fading.blinkOpacity < 1 && jumping.nextFrame(after: midFade) == midFade)
            #expect(draw(&jumping, terminal, at: time).blinkOpacity == 0, "At \(time)")
        }
    }
    // With Reduce Motion it stays shown and asks for no frame.
    let hidden = 86_400 + hiddenFrom
    var still = RowBuilder()
    #expect(draw(&still, terminal, at: hidden, reducesMotion: true).blinkOpacity == 1
        && still.nextFrame(after: hidden) == nil)
    // A blinking cursor whose cycle began while the text hid switches before the text next fades, so it's next.
    var both = RowBuilder()
    _ = draw(&both, terminal, at: hidden + 0.2, cursorBlinks: true)
    let shown = 86_400 + TextBlink.period + 0.05
    _ = draw(&both, terminal, at: shown, cursorBlinks: true)
    #expect(abs(both.nextFrame(after: shown)! - (hidden + 0.2 + CursorBlink.interval)) < 1e-6)
}

@Test func onlyVisibleBlinkingInkAsksForBlinkFrames() {
    let cases = [("H", false), ("\(esc)[5m ", false), ("\(esc)[5;41m ", false), ("\(esc)[5;8mH", false),
                 ("\(esc)[5;4m ", true), ("\(esc)[5m🐦", true)]
    var terminal = Terminal(columns: 8, rows: 2)
    var builder = RowBuilder()
    for (bytes, blinks) in cases {
        terminal.write("\(esc)[2J\(esc)[H" + bytes + "\(esc)[0m")
        #expect(draw(&builder, terminal).blinks == blinks, "\(bytes.debugDescription)")
    }
}

@Test func aFocusedCursorBlinksEachHalfSecondAndShowsWhenItMovesOrAKeyGoesToTheProgram() {
    var terminal = Terminal(columns: 8, rows: 2)
    var builder = RowBuilder()
    func frame(at time: Double) -> Viewport.Frame { draw(&builder, terminal, at: time, cursorBlinks: true) }
    let start = 1_000.25, interval = CursorBlink.interval
    let first = frame(at: start)
    #expect(first.cursor != nil && builder.nextFrame(after: start) == start + interval)
    // Between switches the frame holds.
    #expect(frame(at: start + 0.3).cursor != nil)
    for time in [start + interval, start + 0.9] {
        let hidden = frame(at: time)
        // The blink builds no row.
        #expect(hidden.cursor == nil && hidden.rowsBuilt == 0 && builder.nextFrame(after: time) == start + 2 * interval)
    }
    #expect(frame(at: start + 2 * interval).cursor != nil)

    // A keystroke while the cursor hides shows it at once and starts its cycle again.
    let keystroke = start + 1.6
    let showed = builder.restartCursorBlink(at: keystroke)
    #expect(showed)
    #expect(builder.nextFrame(after: keystroke) == keystroke + interval)
    #expect(frame(at: keystroke + 0.01).cursor != nil && frame(at: keystroke + interval).cursor == nil)
    // One while it shows moves the next switch later.
    let again = keystroke + 1.2
    let showedAgain = builder.restartCursorBlink(at: again)
    #expect(!showedAgain)
    #expect(builder.nextFrame(after: again) == again + interval)

    // Moving the cursor shows it and starts its cycle where it moved.
    let moved = again + 0.6
    #expect(frame(at: moved - 0.1).cursor == nil)
    terminal.write("x")
    let after = frame(at: moved)
    #expect(after.cursor != nil && builder.nextFrame(after: moved) == moved + interval)

    // A view that hides stops the blink, so it starts shown when it draws again.
    builder.stopBlinking()
    let restarted = builder.restartCursorBlink(at: moved)
    #expect(builder.nextFrame(after: moved) == nil && !restarted)
    #expect(frame(at: moved + interval).cursor != nil)

    // Another terminal with its cursor in the same cell starts shown, and asks for no frame before it draws.
    #expect(frame(at: moved + 2 * interval).cursor == nil)
    builder.reset()
    #expect(builder.nextFrame(after: moved + 2 * interval) == nil)
    terminal = Terminal(columns: 8, rows: 2)
    terminal.write("x")
    #expect(frame(at: moved + 2 * interval + 0.1).cursor != nil)
}

@Test func onlyAFocusedCursorThatTheProgramLeftBlinkingBlinks() {
    var terminal = Terminal(columns: 8, rows: 2)
    func blinks(focused: Bool = true, cursorBlinks: Bool = true) -> Bool {
        var builder = RowBuilder()
        let first = draw(&builder, terminal, focused: focused, at: 0, cursorBlinks: cursorBlinks)
        let next = builder.nextFrame(after: 0)
        let later = draw(&builder, terminal, focused: focused, at: CursorBlink.interval, cursorBlinks: cursorBlinks)
        #expect(first.cursor != nil)
        #expect((next != nil) == (later.cursor == nil))
        return later.cursor == nil
    }
    #expect(blinks() && !blinks(cursorBlinks: false))
    // An unfocused view outlines the cursor and holds it steady.
    #expect(!blinks(focused: false))
    // Only a steady DECSCUSR style holds it, and turning off DECSET 12 leaves the view's choice.
    for (bytes, expected) in [("?12l", true), ("2 q", false), ("1 q", true), ("4 q", false), ("6 q", false), ("0 q", true)] {
        terminal.write("\(esc)[" + bytes)
        #expect(blinks() == expected, "\(bytes)")
    }
    // A cursor the program hides doesn't blink either.
    terminal.write("\(esc)[?25l")
    var builder = RowBuilder()
    _ = draw(&builder, terminal, at: 0, cursorBlinks: true)
    #expect(builder.nextFrame(after: 0) == nil)
}

@Test func theViewsCursorShapeDrawsUntilTheProgramAsksForItsOwnAndComesBackWithTheDefault() {
    var terminal = Terminal(columns: 8, rows: 2, "ab\r")
    func cursor(_ shape: Terminal.CursorShape) -> [Quad] {
        var builder = RowBuilder()
        return draw(&builder, terminal, cursorShape: shape).cursor?.quads ?? []
    }
    let block = cursor(.block), bar = cursor(.bar), underline = cursor(.underline)
    let height = Float(metrics.rowHeightPixels)
    #expect(block.contains { $0.material == Material.glyph })
    #expect(bar.count == 1 && bar[0].width == 4 && bar[0].height == height)
    #expect(underline.count == 1 && underline[0].height == 4 && underline[0].y == height - 4)
    // The program's block wins over the view's bar, and its bar over the view's block.
    terminal.write("\(esc)[2 q")
    #expect(cursor(.bar) == block)
    terminal.write("\(esc)[6 q")
    #expect(cursor(.block) == bar)
    // Asking for the default, or a reset, gives the cursor back to the view.
    terminal.write("\(esc)[0 q")
    #expect(cursor(.bar) == bar && cursor(.underline) == underline)
    terminal.write("\(esc)[4 q\(esc)[!p")
    #expect(cursor(.bar) == bar)
    terminal.write("\(esc)[4 q\(esc)c")
    #expect(cursor(.bar) == bar)
}

@Test func aCopysGlowFadesFromItsFirstFrameEvenWhenTheViewReducesMotionAndThenAsksForNoFrame() {
    let terminal = Terminal(columns: 10, rows: 2, "hello")
    let selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 4))
    for reducesMotion in [false, true] {
        var viewport = viewport(terminal)
        viewport.selection = selection
        _ = draw(&viewport)
        // A copy comes while the view is idle, so the glow begins with the next frame, whenever that is, and then
        // plays over a frame at each refresh of a 60 Hz display, which its 0.45 s spans 27 of.
        viewport.copyGlow.start()
        let opacities = (0...28).map { refresh in
            let time = 3 + Double(refresh) / 60
            let frame = draw(&viewport, at: time, reducesMotion: reducesMotion)
            #expect(viewport.nextFrame(after: time) == (frame.overlays.isEmpty ? nil : time) && !frame.moves)
            return frame.overlays.first?.opacity
        }
        #expect(opacities[0] == 0.45 && opacities[12]! < 0.45 && opacities[26]! < 0.01 && opacities[28] == nil)
    }
    // With nothing selected anymore, or the selection out of view, there's nothing to light up.
    var viewport = viewport(terminal)
    viewport.copyGlow.start()
    #expect(draw(&viewport).overlays.isEmpty && viewport.nextFrame(after: 0) == nil)
    viewport.selection = Selection(anchor: .init(row: 5, column: 0), head: .init(row: 5, column: 4))
    viewport.copyGlow.start()
    #expect(draw(&viewport, at: 1).overlays.isEmpty)
}

@Test func findsPopGrowsIntoThePaddingAndDrawsAGlyphThatSpillsAsItsRowDoes() throws {
    let terminal = Terminal(columns: 10, rows: 2, "a → b")
    let canvas = metrics.canvas(for: terminal.size)
    var viewport = viewport(terminal)
    // Find shows the match before the view's first frame, which builds the row and its arrow, which draws across
    // the space after it.
    viewport.find("→", matchCase: false, next: true)
    #expect(!draw(&viewport).glyphs.isEmpty)
    for refresh in 1...4 {
        let grown = draw(&viewport, at: Double(refresh) / 60)
        let pop = try #require(grown.overlays.first)
        #expect(pop.scale > 1 && grown.glyphs.isEmpty)
        #expect(pop.clip.lowerBound < grown.clip.lowerBound && pop.clip.upperBound > grown.clip.upperBound)
        #expect(pop.clip.lowerBound >= 0 && pop.clip.upperBound <= canvas.height)
    }
    // A split's drag can leave a canvas shorter than the padding above its rows, where there's nothing to pop.
    #expect(viewport.frame(width: canvas.width, height: 2, theme: .dark, at: 5 / 60)!.overlays.isEmpty)
}

@Test func anAnimationPausesThroughAStallRatherThanPlayingOutUnseen() {
    var pop = Viewport.Animation(duration: 0.22)
    pop.start()
    #expect(pop.progress(at: 10) == 0)
    // UIKit holds the main thread for longer than the whole pop, just after its first frame, as find's bar shows.
    #expect(pop.progress(at: 10.3) == Viewport.Animation.longestStep / 0.22)
    #expect(pop.progress(at: 10.31)! > Viewport.Animation.longestStep / 0.22 && pop.isPlaying)
}

/// The rows of a frame: where each sits and what it draws.
private func pictured(_ frame: Viewport.Frame?) -> [String] {
    frame?.rows.map { "\($0.top) \($0.quads ?? [])" } ?? []
}

/// What a fresh `RowBuilder` draws for the terminal's screen, or for `rows` of it with the cursor on `cursorRow` of
/// them, on the canvas for `size` or for the terminal's own grid, with the selection and links given by hand.
private func expected(_ terminal: Terminal, rows: [Terminal.Row]? = nil, cursorRow: Int? = nil,
                      on size: Terminal.Size? = nil, selection: Selection? = nil, links: [RowLinks]) -> [String] {
    var builder = RowBuilder()
    let canvas = metrics.canvas(for: size ?? terminal.size)
    return pictured(builder.frame(rows ?? terminal.rows, of: terminal, cursorRow: cursorRow ?? terminal.cursorRow,
                                 width: canvas.width, height: canvas.height, metrics: metrics, theme: .dark,
                                 selection: selection, links: links))
}

@Test func aViewportDrawsTheWebURLsItFindsAndTheLinkAPersonEngages() {
    let terminal = Terminal(columns: 32, rows: 2,
                            "see https://a.io/x https://0x7f\r\n\(esc)]8;;https://b.io\u{7}docs\(esc)]8;;\u{7}")
    let snapshot = terminal.snapshot()
    var viewport = Viewport()
    let canvas = metrics.canvas(for: snapshot.size)
    viewport.layout(height: canvas.height, metrics: metrics, inset: 0)
    viewport.display(snapshot)
    func draw(marksLinks: Bool = true) -> [String] {
        viewport.rows.reset()
        let frame = viewport.frame(width: canvas.width, height: canvas.height, theme: .dark, marksLinks: marksLinks)
        return pictured(frame)
    }
    // Where a pointer finds links, none shows until the person engages one, so the frame doesn't look for URLs.
    let unmarked = RowLinks(restingMark: .none)
    #expect(draw(marksLinks: false) == expected(snapshot, links: [unmarked, unmarked]))
    #expect(viewport.found == nil)
    let found = viewport.foundLinks
    #expect(found.map(\.link.uri) == ["https://a.io/x"])
    #expect(draw() == expected(snapshot, links: [RowLinks(found: [4..<18]), RowLinks()]))

    viewport.holdLink(found[0].number)
    #expect(draw() == expected(snapshot, links: [RowLinks(found: [4..<18], engaged: [4..<18], engagedMark: .pressed),
                                                 RowLinks()]))
    // A program's link is engaged through its cells, which carry its number.
    viewport.holdLink(snapshot.rows[1][0].style.link, lifted: true)
    #expect(draw() == expected(snapshot, links: [RowLinks(found: [4..<18]),
                                                 RowLinks(engaged: [0..<4], engagedMark: .lifted)]))
    viewport.releaseLink(snapshot.rows[1][0].style.link)
    viewport.pointedLink = found[0].number
    #expect(draw(marksLinks: false) == expected(snapshot, links: [RowLinks(engaged: [4..<18], restingMark: .none),
                                                                 unmarked]))
}

@Test func engagingAndReleasingAURLWhereAPointerFindsItRebuildsOnlyItsRow() {
    let terminal = Terminal(columns: 16, rows: 2, "https://a.io/0\r\nhttps://b.io/1")
    var viewport = Viewport()
    let canvas = metrics.canvas(for: terminal.size)
    viewport.layout(height: canvas.height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    func built() -> Int? {
        viewport.frame(width: canvas.width, height: canvas.height, theme: .dark, marksLinks: false)?.rowsBuilt
    }
    #expect(built() == 2)
    viewport.pointedLink = viewport.foundLinks[0].number
    #expect(built() == 1)
    viewport.pointedLink = nil
    #expect(built() == 1)
}

@Test func rowsHeldAroundTheViewportShowTheirURLsAndKeepTheSelectionOnItsText() throws {
    let terminal = Terminal(columns: 16, rows: 2, "zero\r\nhttps://a.io/0\r\nplain\r\nhttps://b.io/2\r\nlast\r\n$ ")
    var viewport = Viewport()
    viewport.layout(height: metrics.canvas(for: terminal.size).height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -2 * viewport.rowHeight)
    // A turn holds the 2-row frame while the canvas grows by a row, which draws around the held rows.
    viewport.beginHold()
    viewport.layout(height: metrics.canvas(for: .init(columns: 16, rows: 3)).height, metrics: metrics, inset: 0)
    let shown = try #require(viewport.terminal)
    #expect(viewport.top == 2 && viewport.shown.count == 3 && viewport.rowsAround == 1)
    viewport.selection = shown.line(through: 2)
    viewport.pointedLink = viewport.foundLinks[0].number

    // A row above and below the shown ones, so the held rows start at row 1 of the content and end on the cursor's,
    // on a canvas the held grid's 2 rows and the 2 around them fill.
    let held = (1..<shown.rowCount).map(shown.row(atAbsoluteIndex:))
    let size = Terminal.Size(columns: 16, rows: 4)
    let canvas = metrics.canvas(for: size)
    let frame = viewport.frame(width: canvas.width, height: canvas.height, theme: .dark)
    #expect(pictured(frame) == expected(shown, rows: held, cursorRow: held.count - 1, on: size,
                                          selection: shown.line(through: 2).shifted(by: -1),
                                          links: [RowLinks(found: [0..<14]), RowLinks(),
                                                  RowLinks(found: [0..<14], engaged: [0..<14]), RowLinks(),
                                                  RowLinks()]))
    #expect(pictured(frame).count == 4)
    // On a canvas tall enough for every drawn row, the cursor draws on the prompt's.
    let tall = metrics.canvas(for: .init(columns: 16, rows: 5))
    let whole = viewport.frame(width: tall.width, height: tall.height, theme: .dark)
    #expect(whole?.cursor != nil && whole?.cursor?.top == whole?.rows.last?.top)
    viewport.endHold()
    #expect(viewport.rowsAround == 0)
    // The turn ends on a canvas that takes as many rows below as the held frame did, without the row above.
    viewport.layout(height: metrics.canvas(for: .init(columns: 16, rows: 4)).height, metrics: metrics, inset: 0)
    #expect(viewport.top == 2 && viewport.shown.count == 4)
}

@Test func aFrameResizedAheadOfTheAnswerDrawsWhatTheAnswerWillAndTheAnswerReplacesIt() throws {
    var terminal = Terminal(columns: 24, rows: 6)
    for i in 0..<6 { terminal.write("plain \(i)\r\nhttps://a.io/\(i)\r\n") }
    terminal.write("$ ")
    var viewport = Viewport()
    viewport.layout(height: metrics.canvas(for: terminal.size).height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    func draw(_ size: Terminal.Size) -> Viewport.Frame? {
        let canvas = metrics.canvas(for: size)
        return viewport.frame(width: canvas.width, height: canvas.height, theme: .dark)
    }
    func links(_ terminal: Terminal) -> [RowLinks] {
        terminal.rows.map { $0.text.hasPrefix("https") ? RowLinks(found: [0..<14]) : RowLinks() }
    }
    _ = draw(terminal.size)

    // The canvas narrows, and a frame draws before the program answers.
    let narrow = Terminal.Size(columns: 16, rows: 6)
    viewport.layout(height: metrics.canvas(for: narrow).height, metrics: metrics, inset: 0)
    viewport.resizeAhead(to: narrow)
    var resized = terminal
    resized.resize(to: narrow)
    #expect(viewport.isResizedAhead)
    func lines(_ terminal: Terminal) -> [String] { (0..<terminal.rowCount).map { terminal.row(atAbsoluteIndex: $0).text } }
    #expect(lines(try #require(viewport.terminal)) == lines(resized))
    #expect(pictured(draw(narrow)) == expected(resized, links: links(resized)))

    // The answer follows output the program wrote at the old size. The copy numbered its rows on its own, so the
    // answer's rows are built and read afresh.
    terminal.write("z")
    terminal.resize(to: narrow)
    viewport.display(terminal.snapshot())
    #expect(!viewport.isResizedAhead)
    let answered = draw(narrow)
    #expect(answered?.rowsBuilt == narrow.rows)
    #expect(pictured(answered) == expected(terminal, links: links(terminal)))

    // Scrolled back through more history than a resize can bring onto the screen, the copy reflows all of it.
    terminal.write("\r\n" + numbered(0..<20))
    viewport.display(terminal.snapshot())
    viewport.scroll(by: -viewport.position)
    let narrower = Terminal.Size(columns: 10, rows: 6)
    viewport.resizeAhead(to: narrower)
    resized = terminal
    resized.resize(to: narrower)
    func rows(_ terminal: Terminal) -> [String] { (0..<terminal.rowCount).map { terminal.row(atAbsoluteIndex: $0).text } }
    #expect(viewport.terminal.map(rows) == rows(resized))
}

@Test func theSpinnerTakesTheCursorsColorWhereverItIs() {
    var terminal = Terminal(columns: 8, rows: 3)
    var viewport = Viewport()
    viewport.layout(height: metrics.canvas(for: terminal.size).height, metrics: metrics, inset: 0)
    let theme = TerminalTheme.dark
    #expect(viewport.spinner(theme: theme) == (.init(row: 0, column: 0), theme.cursor))
    func spinner(_ output: String) -> (cell: Viewport.Cell, ink: Terminal.RGB) {
        terminal.write(output)
        viewport.display(terminal.snapshot())
        return viewport.spinner(theme: theme)
    }
    #expect(spinner("\r\n  ") == (.init(row: 1, column: 2), theme.cursor))
    let green = Terminal.RGB(red: 0x93, green: 0xcb, blue: 0xa2)
    #expect(spinner("\(esc)]12;#93cba2\u{7}") == (.init(row: 1, column: 2), green))
    // The program paints the cursor's cell close to its cursor color.
    #expect(spinner("\(esc)[48;2;150;200;160m \(esc)[D") == (.init(row: 1, column: 2), green))
    viewport.selection = Selection(anchor: .init(row: 1, column: 0), head: .init(row: 1, column: 4))
    #expect(viewport.spinner(theme: theme) == (.init(row: 1, column: 2), green))
    viewport.selection = nil
    // A hidden cursor's spinner goes on the first cell.
    #expect(spinner("\(esc)]112\u{7}\(esc)[?25l") == (.init(row: 0, column: 0), theme.cursor))
}

// MARK: The command bar

/// The metrics above with room in the leading padding for the command bar and a failed command's dot. The dot is
/// 10 px across, 7 px from the canvas's left edge and 12 px down its 34 px row. The bar is 6 px wide, 9 px from the
/// edge, and 4 px inside each row it runs beside.
private let barred = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (5, 6, 4, 12), advance: 7.8,
                                 ascent: 12, xHeight: 6, ascender: 9.5)

/// `false` fails, then `ls` prints a line, and the last prompt waits. The prompts start on rows 0, 1 and 3.
private func commands() -> Terminal {
    let a = "\(esc)]133;A\u{7}", c = "\(esc)]133;C\u{7}"
    let terminal = Terminal(columns: 12, rows: 4,
                            "\(a)$ false\r\n\(c)\(esc)]133;D;1\u{7}\(a)$ ls\r\n\(c)x\r\n\(esc)]133;D;0\u{7}\(a)$ ")
    return terminal
}

private func capsule(_ rows: ClosedRange<Int>, paint: UInt32) -> Quad {
    let top = barred.y(rows.lowerBound) + 4
    return Quad(x: 9, y: top, width: 6, height: barred.y(rows.upperBound + 1) - 4 - top, paint: paint,
                material: Material.capsule)
}

/// A failed command's dot, from the top of its prompt's row.
private let failedDot = Quad(x: 7, y: 12, width: 10, height: 10, paint: Paint.failed, material: Material.capsule)

@Test func aFailedCommandsPromptDrawsARedDotAndMarksDrawNothingElse() {
    let terminal = commands()
    var builder = RowBuilder()
    let frame = draw(&builder, terminal, metrics: barred)
    #expect(frame.rows.map { $0.quads!.filter { $0.material == Material.capsule } } == [[failedDot], [], [], []])
    #expect(frame.colors?[Int(Paint.failed)] == TerminalTheme.dark.palette.ansi[1])
    // Otherwise a session that marks its commands draws as one that doesn't.
    let unmarked = Terminal(columns: 12, rows: 4, "$ false\r\n$ ls\r\nx\r\n$ ")
    builder = RowBuilder()
    let plain = draw(&builder, unmarked, metrics: barred).rows.map(\.quads)
    #expect(frame.rows.map { $0.quads!.filter { $0.material != Material.capsule } } == plain)
    // Padding too narrow for the bar draws none.
    builder = RowBuilder()
    #expect(draw(&builder, terminal).rows.allSatisfy { $0.quads!.allSatisfy { $0.material != Material.capsule } })
}

@Test func theHoveredCommandsBarFadesInFaintlyAndOutFromAsFarAsItShowed() throws {
    let terminal = commands()
    var viewport = viewport(terminal, metrics: barred)
    func beside(_ row: Int) -> (x: Double, y: Double) { (12, Double(barred.y(row)) + 1) }
    // `ls` runs from its prompt through its output, and its bar fades in over 0.1 s, at 22% of the label color.
    viewport.hoverCommand(at: beside(1))
    #expect(draw(&viewport, at: 1).overlays.isEmpty && viewport.nextFrame(after: 1) == 1)
    let rising = draw(&viewport, at: 1 + 3 / 60)
    #expect(rising.overlays.map(\.quads) == [[capsule(1...2, paint: 0x80FF_FFFF)]] && viewport.nextFrame(after: 1 + 3 / 60) == 1 + 3 / 60)
    #expect(abs(rising.overlays[0].opacity - 0.11) < 0.001 && rising.overlays[0].clip == rising.clip)
    let shown = draw(&viewport, at: 2)
    #expect(shown.overlays.map(\.opacity) == [0.22] && viewport.nextFrame(after: 2) == nil)

    // A pointer that crosses the padding in a frame or two takes the bar only as far as it faded in, and it fades
    // out over 0.15 s, here at a frame every 1/64 s. A reset builds every row again, since another terminal's rows
    // can carry the same generations.
    viewport.reset()
    viewport.display(terminal.snapshot())
    viewport.hoverCommand(at: beside(1))
    #expect(draw(&viewport, at: 3).rowsBuilt == terminal.size.rows)
    let crossing = draw(&viewport, at: 3 + 1 / 64)
    viewport.hoverCommand(at: nil)
    var opacities: [Float] = []
    for refresh in 0... {
        let time = 4 + Double(refresh) / 64
        let fading = draw(&viewport, at: time)
        guard let opacity = fading.overlays.first?.opacity else {
            #expect(viewport.nextFrame(after: time) == nil && viewport.hoveredCommand == nil)
            break
        }
        opacities.append(opacity)
    }
    #expect(opacities.first == crossing.overlays[0].opacity && opacities.count == 10)
    #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0 > $1 })

    // A failed command's bar hangs from the middle of its dot, which stays red, and a bar past the clip stops a row
    // beyond it, so the clip cuts it square. This command printed 40 lines.
    var make = Terminal(size: terminal.size)
    let printed = String(repeating: "x\r\n", count: 40)
    make.write("\(esc)]133;A\u{7}$ make\r\n\(esc)]133;C\u{7}\(printed)\(esc)]133;D;2\u{7}\(esc)]133;A\u{7}$ ")
    viewport.display(make.snapshot())
    _ = viewport.scroll(by: -viewport.position)
    viewport.hoverCommand(at: beside(0))
    _ = draw(&viewport, at: 5)
    _ = draw(&viewport, at: 6)
    let failed = draw(&viewport, at: 7)
    let clip = Float(failed.clip.upperBound), rowHeight = Float(barred.rowHeightPixels)
    var long = capsule(0...0, paint: 0x80FF_FFFF)
    long.y = barred.y(0) + 17
    long.height = clip + rowHeight - long.y
    #expect(failed.overlays.map(\.quads) == [[long], [failedDot]])
    #expect(failed.overlays.map(\.top) == [0, barred.y(0)] && failed.overlays.map(\.opacity) == [0.22, 1])
}

@Test func theLandedCommandsBarHoldsInTheAccentForASecondWithNoFramesThenFades() {
    let terminal = commands()
    var viewport = viewport(terminal, metrics: barred)
    let pink = Terminal.RGB(red: 255, green: 45, blue: 85)
    viewport.landedCommand = .init(prompt: 1)
    let landed = draw(&viewport, accent: pink, at: 5)
    #expect(landed.overlays.map(\.quads) == [[capsule(1...2, paint: 0x80FF_2D55)]])
    #expect(landed.overlays.map(\.opacity) == [1] && viewport.nextFrame(after: 5) == 6)
    _ = draw(&viewport, accent: pink, at: 5.5)
    #expect(viewport.nextFrame(after: 5.5) == 6)
    var opacities: [Float] = []
    for refresh in 0... {
        let time = 6 + Double(refresh) / 64
        let fading = draw(&viewport, accent: pink, at: time)
        guard let opacity = fading.overlays.first?.opacity else {
            #expect(viewport.nextFrame(after: time) == nil && viewport.landedCommand == nil)
            break
        }
        #expect(viewport.nextFrame(after: time) == time)
        opacities.append(opacity)
    }
    #expect(opacities.first == 1 && opacities.count == 16)
    // Without an accent, it takes the theme's blue.
    viewport.landedCommand = .init(prompt: 1)
    let blue = TerminalTheme.dark.palette.ansi[4]
    #expect(draw(&viewport, at: 7).overlays.map(\.quads)
            == [[capsule(1...2, paint: Paint.token(.rgb(blue.red, blue.green, blue.blue), default: 0))]])
}

@Test func aViewThatHidesStopsEverythingPlayingOverItsRows() {
    var terminal = commands()
    terminal.write("\(esc)[5mblinks")
    var viewport = viewport(terminal, metrics: barred)
    viewport.find("ls", matchCase: true, next: true)
    viewport.selection = viewport.matches[0]
    viewport.copyGlow.start()
    viewport.hoverCommand(at: (12, Double(barred.y(1)) + 1))
    viewport.landedCommand = .init(prompt: 1)
    _ = draw(&viewport, at: 1)
    #expect(draw(&viewport, at: 1 + 1 / 60).overlays.count == 4)
    viewport.stopAnimating()
    #expect(viewport.nextFrame(after: 2) == nil && draw(&viewport, at: 2).overlays.isEmpty)
}
