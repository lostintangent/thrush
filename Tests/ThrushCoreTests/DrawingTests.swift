import Testing
@testable import ThrushCore

private let metrics = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (x: 6, y: 4), advance: 7.8,
                                  ascent: 12, xHeight: 6, ascender: 9.5)
private let escape = "\u{1b}["

private func draw(_ builder: inout RowBuilder, _ terminal: Terminal, metrics: GridMetrics = metrics,
                  theme: TerminalTheme = .dark, selection: Selection? = nil) -> Drawing {
    let canvas = metrics.canvas(for: terminal.snapshot().size)
    return builder.draw(terminal.snapshot(), width: canvas.width, height: canvas.height, metrics: metrics, theme: theme,
                        selection: selection)
}

@Test func theCanvasAGridNeedsFitsThatGridAndNoMore() {
    for advance in [7.2, 7.8, 7.83, 8.4] {
        for scale in [1.0, 2.0, 3.0] {
            let metrics = GridMetrics(scale: scale, pointSize: 13, lineHeight: 1.3, padding: (x: 6, y: 4),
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

@Test func aRowSendsItsQuadsOnceAndAMovingCursorOrANewThemeBuildsNoRow() {
    var terminal = Terminal(size: .init(columns: 10, rows: 3))
    _ = terminal.write((escape + "41mab" + escape + "0m ab\r\nab").utf8)
    var builder = RowBuilder()
    let first = draw(&builder, terminal)
    // The empty third row draws nothing, so the drawing leaves it out.
    #expect(first.rowsBuilt == 3 && first.rows.count == 2 && first.rows.allSatisfy { $0.quads != nil })
    #expect(first.colors == Paint.table(.dark, .init()) && first.glyphs == 0..<2)

    _ = terminal.write((escape + "1;9H").utf8)
    let moved = draw(&builder, terminal)
    #expect(moved.rowsBuilt == 0 && moved.colors == nil && moved.glyphs.isEmpty)
    #expect(moved.rows.map(\.id) == first.rows.map(\.id) && moved.rows.allSatisfy { $0.quads == nil })
    #expect(moved.cursor?.top == metrics.y(0) && first.cursor?.top == metrics.y(1))

    let light = draw(&builder, terminal, theme: .light)
    #expect(light.rowsBuilt == 0 && light.colors == Paint.table(.light, .init()))
}

@Test func rowsWithTheSameCellsAndMarksShareOneId() {
    var builder = RowBuilder()
    let drawing = draw(&builder, Terminal(size: .init(columns: 4, rows: 3)),
                       selection: Selection(anchorRow: 0, anchorColumn: 0, headRow: 2, headColumn: 3))
    #expect(drawing.rowsBuilt == 1 && Set(drawing.rows.map(\.id)).count == 1)
    #expect(drawing.rows.map { $0.quads != nil } == [true, false, false])
    #expect(drawing.rows.map(\.top) == [metrics.y(0), metrics.y(1), metrics.y(2)])
    // The selection's last fill ends at the grid's right edge, so the canvas holds every column.
    #expect(drawing.rows[0].quads?.last.map { $0.x + $0.width } == metrics.x(4))
}

@Test func glyphNumbersNameTheirKeysUntilTheBuilderStartsOver() {
    var terminal = Terminal(size: .init(columns: 8, rows: 1))
    _ = terminal.write(("翼a" + escape + "1ma" + escape + "0m─a").utf8)
    var builder = RowBuilder()
    let drawing = draw(&builder, terminal)
    let box = Int(metrics.x(5) - metrics.x(4))
    #expect(drawing.glyphs.map(builder.key) == [.text("翼", columns: 2, bold: false, italic: false),
                                                .text("a", columns: 1, bold: false, italic: false),
                                                .text("a", columns: 1, bold: true, italic: false), .box("─", width: box)])
    let glyphs = drawing.rows[0].quads!.filter { $0.material == Material.glyph }
    #expect(glyphs.map(\.glyph) == [0, 1, 2, 3, 1])
    // A wide glyph's tile is its columns' advance rounded up, and its quad never samples past the cells' edge.
    #expect(glyphs[0].width == min(metrics.x(2) - metrics.x(0), Float((2 * metrics.advancePixels).rounded(.up))))
    #expect(glyphs[3].width == Float(box))

    builder.reset()
    let again = draw(&builder, terminal)
    #expect(again.glyphs == 0..<4 && again.colors != nil && again.rowsBuilt == 1)
    #expect(again.rows[0].id != drawing.rows[0].id)

    let other = GridMetrics(scale: 3, pointSize: 13, lineHeight: 1.3, padding: (x: 6, y: 4), advance: 7.8,
                            ascent: 12, xHeight: 6, ascender: 9.5)
    let sharper = draw(&builder, terminal, metrics: other)
    #expect(sharper.glyphs == 0..<4 && sharper.colors != nil && sharper.rowsBuilt == 1)
}

@Test func aClusterTakesOneGlyphForItsWholeText() {
    var terminal = Terminal(size: .init(columns: 4, rows: 1))
    _ = terminal.write("e\u{301} \u{301}e".utf8)
    var builder = RowBuilder()
    let drawing = draw(&builder, terminal)
    #expect(drawing.glyphs.map(builder.key) == [.text("e\u{301}", columns: 1, bold: false, italic: false),
                                                .text(" \u{301}", columns: 1, bold: false, italic: false),
                                                .text("e", columns: 1, bold: false, italic: false)])
}

@Test func boxCharactersBecomeWholePixelFillsOrOneStrokeWhereTheirLinesCross() {
    let box = BoxDrawing(light: 2)
    for height in [16, 17, 33] {
        guard case .fill(_, let top, 1)? = box.shapes("▀", width: 9, height: height).first,
              case .fill(_, let bottom, 1)? = box.shapes("▄", width: 9, height: height).first else {
            Issue.record("Half blocks are fills")
            return
        }
        #expect(top.upperBound == bottom.lowerBound && top.lowerBound == 0 && bottom.upperBound == height)
    }
    guard case .stroke(let steps)? = box.shapes("╳", width: 9, height: 17).first else {
        Issue.record("A diagonal is a stroke")
        return
    }
    #expect(box.shapes("╳", width: 9, height: 17).count == 1 && steps.count == 4)
}
