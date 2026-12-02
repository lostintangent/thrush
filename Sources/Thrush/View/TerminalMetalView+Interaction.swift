import CoreGraphics
import ThrushCore

extension TerminalMetalView {
    var historyCount: Int { viewport.historyCount }
    var isPointerReporting: Bool { inputAvailability == .live && viewport.isOnScreen && snapshot.map { $0.modes.mouseTracking != .off } == true }
    /// Whether the program takes a scroll that the viewport passes to it. The viewport decides from the position.
    var programTakesScrolling: Bool { inputAvailability == .live && snapshot?.programTakesScrolling == true }
    var selectedText: String? { selection.map { text(in: $0) } }
    /// VoiceOver reads what a sighted reader sees, so concealed text is blank. Copy keeps it.
    var spokenSelectedText: String? { selection.map { text(in: $0, spoken: true) } }

    // A selection here counts rows from the first drawn row, and the snapshot counts them from the oldest in history.
    func text(in selection: Selection, spoken: Bool = false) -> String {
        viewport.source?.text(in: selection.shifted(by: viewport.top), spoken: spoken) ?? ""
    }

    func line(row: Int) -> Selection? { viewport.source?.line(through: viewport.top + row).shifted(by: -viewport.top) }

    func spokenLineText(row: Int) -> String { line(row: row).map { text(in: $0, spoken: true) } ?? "" }

    func selectLine(row: Int) { selection = line(row: row) }

    func selectWord(row: Int, column: Int) {
        selection = viewport.source?.word(row: viewport.top + row, column: column).shifted(by: -viewport.top)
    }

    /// Sends input to the program from the latest. The view keeps Shift-Page Up and Shift-Page Down, which page
    /// through history.
    func sendInput(_ input: Terminal.Input) {
        if case .key(.pageUp, .shift) = input { return scrollPage(by: -1) }
        if case .key(.pageDown, .shift) = input { return scrollPage(by: 1) }
        guard acceptsTerminalInput else { return }
        updateViewport { $0.scrollToLatest() }
        selection = nil
        cursorBlink.restart()
        onInput?(input)
    }

    /// A page is the drawn rows less one, so the line at the edge stays in view. It's a whole scroll of its own, so
    /// it ends any scroll in progress first.
    private func scrollPage(by pages: Int) {
        #if os(macOS)
        macInput.endScroll()
        #else
        historyScrollView.endScroll()
        #endif
        let page = max(1, (snapshot?.size.rows ?? 1) - 1)
        updateViewport { $0.scroll(by: pages * page * $0.rowHeight) }
    }

    /// All native input surfaces use top-left-origin points and the renderer's snapped cell edges, which sit
    /// ``drawnPart`` pixels above their places in the grid.
    func cellRect(row: Int, column: Int) -> CGRect {
        guard let m = metrics else { return .zero }
        return CGRect(x: CGFloat(m.x(column)) / m.scale, y: CGFloat(m.y(row) - Float(drawnPart)) / m.scale,
                      width: CGFloat(m.x(column + 1) - m.x(column)) / m.scale,
                      height: CGFloat(m.rowHeightPixels) / m.scale)
    }

    func cell(at point: CGPoint) -> (row: Int, column: Int)? {
        guard let m = metrics, let snapshot else { return nil }
        let y = Int(floor((point.y * m.scale + CGFloat(drawnPart) - CGFloat(m.y(0))) / CGFloat(m.rowHeightPixels)))
        let x = point.x * m.scale
        // Rounded boundaries can fall either side of the nominal advance.
        var col = max(0, min(snapshot.size.columns - 1, Int(floor((x - CGFloat(m.x(0))) / m.advancePixels))))
        if col + 1 < snapshot.size.columns, x >= CGFloat(m.x(col + 1)) { col += 1 }
        else if col > 0, x < CGFloat(m.x(col)) { col -= 1 }
        return (min(max(y, viewport.firstRowOnCanvas), snapshot.rows.count - 1), col)
    }

    var cursorRect: CGRect {
        guard let snapshot, snapshot.rows.indices.contains(snapshot.cursorRow) else { return .zero }
        return cellRect(row: snapshot.cursorRow, column: min(snapshot.size.columns - 1, snapshot.cursorColumn))
    }
}
