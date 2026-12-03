/// The selection verbs beside the pointer's: selecting a word or a line, dragging an end of the selection, and where
/// the selection's cells and ends lie on the canvas, so a host can show handles and a menu at them. Points and places
/// are in the canvas's device pixels from its top-left corner, shifted by the part like the drawing.
extension Viewport {
    /// Selects the word under a point. Returns whether a cell is there.
    @discardableResult
    package mutating func selectWord(at point: (x: Double, y: Double)) -> Bool {
        guard let source, let cell = cell(at: point) else { return false }
        selection = source.word(row: cell.row, column: cell.column)
        return true
    }

    /// Selects the word under a point and holds it as the left button's press, as a long press does, so a drag keeps
    /// the word whole and extends by cell either side of it. ``endPress()`` ends it. Returns whether a cell is there.
    package mutating func pressWord(at point: (x: Double, y: Double)) -> Bool {
        endPress()
        guard selectWord(at: point), let selection else { return false }
        press = Press(anchor: selection.anchor, clicks: 1, initial: selection, link: nil, plain: false)
        return true
    }

    /// Selects the logical line through a row, in absolute rows like the selection.
    package mutating func selectLine(throughAbsoluteRow row: Int) {
        selection = source?.line(through: row)
    }

    /// Drags one end of the selection to the cell under a point, its start if `movingStart`, while the other end stays.
    /// An end dragged past the other becomes the other end. Returns whether the start moves now.
    package mutating func moveSelectionEnd(movingStart: Bool, to point: (x: Double, y: Double)) -> Bool {
        // The end's handle sits on the boundary after the last cell, so it takes the cell half a point before it, and
        // a handle dragged straight down stays in its column.
        let x = movingStart ? point.x : point.x - 0.5 * (metrics?.scale ?? 1)
        guard let range = selection, let cell = cell(at: (x, point.y)) else { return movingStart }
        let fixed = movingStart ? max(range.anchor, range.head) : min(range.anchor, range.head)
        selection = Selection(anchor: fixed, head: cell)
        return cell == fixed ? movingStart : cell < fixed
    }

    /// Whether the cell under a point is selected.
    package func isSelected(at point: (x: Double, y: Double)) -> Bool {
        guard let selection, let source, let cell = cell(at: point) else { return false }
        return selection.columns(in: cell.row, width: source.size.columns)?.contains(cell.column) == true
    }

    /// Where the selection starts and ends, as a caret would sit: before its first cell and after its last, with a wide
    /// glyph whole. An end on a row that isn't on the canvas is nil.
    package func selectionEdges() -> (start: (x: Double, top: Double, bottom: Double)?,
                                      end: (x: Double, top: Double, bottom: Double)?) {
        guard let selection, let source, let metrics else { return (nil, nil) }
        let (columns, rows) = (source.size.columns, rowsOnCanvas)
        func edge(_ cell: Cell, after: Bool) -> (x: Double, top: Double, bottom: Double)? {
            guard rows.contains(cell.row), (0..<columns).contains(cell.column) else { return nil }
            let row = source.row(atAbsoluteIndex: cell.row)
            var column = cell.column
            if column > 0, row[column - 1].width == 2 { column -= 1 }
            let boundary = after ? min(columns, column + max(1, row[column].width)) : column
            let y = Double(metrics.y(cell.row - top)) - Double(part)
            return (Double(metrics.x(boundary)), y, y + Double(rowHeight))
        }
        let first = min(selection.anchor, selection.head), last = max(selection.anchor, selection.head)
        return (edge(first, after: false), edge(last, after: true))
    }

    /// The bounds of a selection's cells on the canvas, with wide glyphs whole, or nil when none are on it. A host
    /// places a menu at the selection's, and VoiceOver's frames at the cells of a line or of a range of text.
    package func bounds(of selection: Selection) -> (left: Double, top: Double, right: Double, bottom: Double)? {
        guard let source, let metrics else { return nil }
        let columns = source.size.columns
        var bounds: (left: Double, top: Double, right: Double, bottom: Double)?
        for row in rowsOnCanvas {
            guard var selected = selection.columns(in: row, width: columns) else { continue }
            let cells = source.row(atAbsoluteIndex: row)
            if selected.lowerBound > 0, cells[selected.lowerBound - 1].width == 2 { selected = selected.lowerBound - 1..<selected.upperBound }
            if cells[selected.upperBound - 1].width == 2 { selected = selected.lowerBound..<min(columns, selected.upperBound + 1) }
            let y = Double(metrics.y(row - top)) - Double(part)
            let (left, right) = (Double(metrics.x(selected.lowerBound)), Double(metrics.x(selected.upperBound)))
            bounds = (min(bounds?.left ?? left, left), bounds?.top ?? y, max(bounds?.right ?? right, right), y + Double(rowHeight))
        }
        return bounds
    }

    /// The drawn rows on the canvas, in absolute rows. The lift raises the rows above them past the canvas's top.
    var rowsOnCanvas: Range<Int> {
        top + firstRowOnCanvas..<top + max(firstRowOnCanvas, (source?.rows.count ?? 0) + below)
    }
}
