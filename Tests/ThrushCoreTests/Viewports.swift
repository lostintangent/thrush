@testable import ThrushCore
import ThrushFixtures

/// Lines a program prints that say which they are.
func numbered(_ lines: Range<Int>) -> String { lines.map { "row \($0)\r\n" }.joined() }

extension Viewport {
    /// A program writes `output`, and the view shows it.
    mutating func display(_ output: String, from terminal: inout Terminal) {
        terminal.write(output)
        display(terminal.snapshot())
    }
}

/// The text under a viewport's selection, whose rows count from the oldest in history.
func selectedText(_ viewport: Viewport) -> String? { viewport.selection.flatMap { viewport.terminal?.text(in: $0) } }

/// A 40-row canvas of 10 px rows. The keyboard covers 19 of them, so a grid of 21 fits above it.
let keyboard = 190

/// Cells 10 px square, from the canvas's top-left corner.
let cells = GridMetrics(scale: 1, pointSize: 10, lineHeight: 1, padding: (0, 0, 0, 0), advance: 10, ascent: 8,
                        xHeight: 5, ascender: 7)

/// An iPhone's viewport onto `terminal`, whose grid fits above `inset` unless `height` says otherwise.
func phone(_ terminal: Terminal, inset: Int = keyboard, height: Int? = nil) -> Viewport {
    var viewport = Viewport(lifts: true)
    viewport.layout(height: height ?? terminal.size.rows * 10 + inset, metrics: cells, inset: inset)
    viewport.display(terminal.snapshot())
    return viewport
}

extension Viewport {
    /// The keyboard rises, hides or changes height over the same canvas.
    mutating func cover(_ inset: Int) { layout(height: height, metrics: metrics!, inset: inset) }

    /// The program answers the resize: the terminal takes the grid that fits above the inset, with `columns` when a
    /// turn changes them, and the view shows it.
    mutating func answer(_ terminal: inout Terminal, columns: Int? = nil) {
        terminal.resize(to: .init(columns: columns ?? terminal.size.columns, rows: max(1, (height - inset) / rowHeight)))
        display(terminal.snapshot())
    }

    /// The lines above the inset, from the canvas's top: the rows the view draws at the offset, raised by the lift.
    var canvasLines: [String] {
        guard let terminal else { return [] }
        let rows = max(1, (height - inset) / rowHeight), first = rowsOnCanvas.lowerBound
        return (first..<(first + rows)).map { $0 < terminal.rowCount ? terminal.row(atAbsoluteIndex: $0).text : "" }
    }
}

/// A shell at its prompt, after `lines` numbered lines.
func shell(rows: Int = 21, lines: Int = 60) -> Terminal {
    var terminal = Terminal(columns: 20, rows: rows, numbered(0..<lines))
    terminal.write("$ ")
    return terminal
}

/// A coding agent's page: its conversation, an input box holding the cursor, a footer and a model line.
func agent(rows: Int = 21, mouse: Bool = false) -> Terminal {
    var terminal = Terminal(columns: 20, rows: rows, "\(esc)[?1049h\(mouse ? "\(esc)[?1000h" : "")")
    for row in 0..<rows - 3 { terminal.write("\(esc)[\(row + 1);1Hturn \(row)") }
    terminal.write("\(esc)[\(rows - 1);1Hfooter\(esc)[\(rows);1Hmodel\(esc)[\(rows - 2);1H> ")
    return terminal
}

/// A Mac's viewport onto `terminal` at the latest, with every row on the canvas.
func mac(_ terminal: Terminal) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: terminal.size.rows * 10, metrics: cells, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

/// The middle of the cell at a row and column on the canvas.
func at(_ row: Int, _ column: Int) -> (x: Double, y: Double) { (Double(column * 10 + 5), Double(row * 10 + 5)) }

/// The edge before the cell at a row and column on the canvas, halfway down the row.
func before(_ row: Int, _ column: Int) -> (x: Double, y: Double) { (Double(column * 10), Double(row * 10 + 5)) }

/// What an outcome asks the host to do, as a test names it.
func named(_ outcome: Viewport.PointerOutcome) -> String {
    switch outcome {
    case .none: "none"
    case .report: "report"
    case .select: "select"
    case .menu: "menu"
    case .open(_, let link): "open \(link.uri)"
    case .click: "click"
    case .arrows(let key, let count): "\(key) \(count)"
    }
}

/// The bytes a reported outcome sends the program.
func sent(_ outcome: Viewport.PointerOutcome, to terminal: Terminal) -> String? {
    guard case .report(let pointer) = outcome else { return nil }
    return terminal.sends(.pointer(pointer))
}

extension Viewport {
    mutating func press(_ clicks: Int = 1, _ point: (x: Double, y: Double), modifiers: Terminal.Input.Modifiers = [],
                        button: Terminal.Input.Pointer.Button = .left, linkModifier: Bool = false) -> PointerOutcome {
        press(button, clicks: clicks, modifiers: modifiers, linkModifier: linkModifier, at: point)
    }

    mutating func drag(_ point: (x: Double, y: Double), button: Terminal.Input.Pointer.Button = .left,
                       modifiers: Terminal.Input.Modifiers = []) -> PointerOutcome {
        drag(button, modifiers: modifiers, at: point)
    }

    mutating func release(_ point: (x: Double, y: Double), button: Terminal.Input.Pointer.Button = .left,
                          modifiers: Terminal.Input.Modifiers = [], linkModifier: Bool = false,
                          cancelled: Bool = false) -> PointerOutcome {
        release(button, modifiers: modifiers, linkModifier: linkModifier, at: point, cancelled: cancelled)
    }
}
