/// The selection verbs beside the pointer's: selecting a word or a line, dragging an end of the selection, and where
/// the selection's cells and ends lie on the canvas, so a host can show handles and a menu at them. Points and places
/// are in the canvas's device pixels from its top-left corner, shifted by the part like the frame.
extension Viewport {
    /// Selects the word under a point. Returns whether a cell is there.
    @discardableResult
    package mutating func selectWord(at point: (x: Double, y: Double)) -> Bool {
        guard let box, let cell = cell(at: point) else { return false }
        selection = box.terminal.word(row: cell.row, column: cell.column)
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
        selection = box?.terminal.line(through: row)
    }

    /// Selects the output of the finished command under a point, as ``Terminal/output(around:)`` finds it. Returns
    /// whether there was output to select.
    @discardableResult
    package mutating func selectOutput(at point: (x: Double, y: Double)) -> Bool {
        guard let box, let cell = cell(at: point), let output = box.terminal.output(around: cell.row) else { return false }
        selection = output
        return true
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
        guard let selection, let box, let cell = cell(at: point) else { return false }
        return selection.columns(in: cell.row, of: box.terminal)?.contains(cell.column) == true
    }

    /// Where the selection starts and ends, as a caret would sit: before its first cell and after its last, with a wide
    /// glyph whole. An end on a row that isn't on the canvas is nil.
    package func selectionEdges() -> (start: (x: Double, top: Double, bottom: Double)?,
                                      end: (x: Double, top: Double, bottom: Double)?) {
        guard let selection, let box, let metrics else { return (nil, nil) }
        func edge(_ row: Int, after: Bool) -> (x: Double, top: Double, bottom: Double)? {
            guard rowsOnCanvas.contains(row), let columns = selection.columns(in: row, of: box.terminal) else { return nil }
            let y = Double(metrics.y(row - top)) - Double(part)
            return (Double(metrics.x(after ? columns.upperBound : columns.lowerBound)), y, y + Double(rowHeight))
        }
        return (edge(min(selection.anchorRow, selection.headRow), after: false),
                edge(max(selection.anchorRow, selection.headRow), after: true))
    }

    /// The bounds of a selection's cells on the canvas, with wide glyphs whole, or nil when none are on it. A host
    /// places a menu at the selection's, and VoiceOver's frames at the cells of a line or of a range of text.
    package func bounds(of selection: Selection) -> (left: Double, top: Double, right: Double, bottom: Double)? {
        guard let box, let metrics else { return nil }
        var bounds: (left: Double, top: Double, right: Double, bottom: Double)?
        for row in rowsOnCanvas {
            guard let selected = selection.columns(in: row, of: box.terminal) else { continue }
            let y = Double(metrics.y(row - top)) - Double(part)
            let (left, right) = (Double(metrics.x(selected.lowerBound)), Double(metrics.x(selected.upperBound)))
            bounds = (min(bounds?.left ?? left, left), bounds?.top ?? y, max(bounds?.right ?? right, right), y + Double(rowHeight))
        }
        return bounds
    }

    /// The drawn rows on the canvas, in absolute rows. The lift raises the rows above them past the canvas's top.
    var rowsOnCanvas: Range<Int> {
        top + firstRowOnCanvas..<top + max(firstRowOnCanvas, shownCount)
    }
}
