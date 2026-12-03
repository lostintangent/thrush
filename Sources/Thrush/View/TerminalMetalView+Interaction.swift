#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ThrushCore

extension TerminalMetalView {
    enum InputAvailability {
        case live, holdingKeys, blocked
    }

    var acceptsTerminalInput: Bool { inputAvailability != .blocked }
    var historyCount: Int { viewport.historyCount }
    var isPointerReporting: Bool { viewport.reportsPointer }
    /// Whether the program takes a scroll that the viewport passes to it. The viewport decides from the position.
    var programTakesScrolling: Bool { viewport.programTakesScrolling }
    var selectedText: String? { selection.map { text(in: $0) } }
    /// VoiceOver reads what a sighted reader sees, so concealed text is blank. Copy keeps it.
    var spokenSelectedText: String? { selection.map { text(in: $0, spoken: true) } }

    // A selection here counts rows from the first drawn row, and the snapshot counts them from the oldest in history.
    func text(in selection: Selection, spoken: Bool = false) -> String {
        viewport.source?.text(in: selection.shifted(by: viewport.top), spoken: spoken) ?? ""
    }

    func line(row: Int) -> Selection? { viewport.source?.line(through: viewport.top + row).shifted(by: -viewport.top) }

    func spokenLineText(row: Int) -> String { line(row: row).map { text(in: $0, spoken: true) } ?? "" }

    func selectLine(row: Int) { updateViewport { $0.selectLine(throughAbsoluteRow: $0.top + row) } }

    func selectWord(row: Int, column: Int) {
        selection = viewport.source?.word(row: viewport.top + row, column: column).shifted(by: -viewport.top)
    }

    /// Sends input to the program from the latest. The view keeps Shift-Page Up and Shift-Page Down, which page
    /// through history once the native scroll in progress stops.
    func sendInput(_ input: Terminal.Input) {
        if let pages = Viewport.pages(for: input) {
            #if os(macOS)
            macInput.endScroll()
            #else
            historyScrollView.endScroll()
            #endif
            return updateViewport { $0.scrollPage(by: pages) }
        }
        guard acceptsTerminalInput else { return }
        updateViewport { $0.prepareForInput() }
        restartCursorBlink()
        onInput?(input)
    }

    func setInputAvailability(_ availability: InputAvailability, dismissKeyboard: Bool) {
        if inputAvailability != availability {
            let acceptedKeys = acceptsTerminalInput
            inputAvailability = availability
            updateViewport { $0.programListens = availability == .live }
            refreshInteraction()
            if acceptedKeys != acceptsTerminalInput { invalidateFrame() }
        }
        if dismissKeyboard {
            cancelPendingInput()
            #if os(iOS)
            _ = phoneInput.resignFirstResponder()
            #endif
        }
    }

    /// Discard local composition and latched modifiers when the session detaches from the PTY.
    package func cancelPendingInput() {
        updateViewport {
            $0.forgetPointer()
            $0.endPress()
            $0.engageLink(at: nil, linkModifier: false)
        }
        #if os(macOS)
        macInput.resetInteraction()
        #else
        phoneInput.cancelPendingInput()
        #endif
    }

    func refreshInteraction() {
        #if os(macOS)
        macInput.refresh()
        #else
        phoneInput.synchronize(cursorRect: cursorRect, pointSize: metrics?.pointSize ?? GridMetrics.defaultPointSize, theme: resolvedTheme,
                               ink: color(.foreground), paper: color(.background))
        historyScrollView.synchronize()
        #endif
        if cursorSpinner != nil { updateCursorSpinner() }
    }

    /// Sends rows of scrolling to the program at a point, toward newer lines when positive, as the viewport passes
    /// them.
    func wheel(_ rows: Int, modifiers: Terminal.Input.Modifiers = [], at point: CGPoint) {
        for step in viewport.wheel(rows, modifiers: modifiers, at: pixel(point)) { onInput?(.pointer(step)) }
    }

    /// A deliberate primary tap may reclaim a displaced session. It sends no terminal input.
    @discardableResult package func tapDisplacedGrid() -> Bool {
        guard let action = onDisplacedTap else { return false }
        onDisplacedTap = nil
        action()
        return true
    }

    /// Requests native keyboard focus for this viewport and returns whether it was granted.
    @discardableResult package func focusInput() -> Bool {
        guard acceptsTerminalInput else { return false }
        #if os(macOS)
        return window?.makeFirstResponder(macInput) ?? false
        #else
        return phoneInput.becomeFirstResponder()
        #endif
    }

    /// Whether the terminal's input is first responder, so keystrokes reach it while its window has focus.
    var hasInputFocus: Bool {
        #if os(macOS)
        window?.firstResponder === macInput
        #else
        phoneInput.isFirstResponder
        #endif
    }

    // The responder chain finishes updating after become and resign return.
    func inputFocusDidChange() {
        Task { @MainActor [weak self] in self?.onInputFocusChange?() }
    }

    /// Queue speech without redirecting accessibility focus away from the viewport.
    func announce(_ text: String) {
        guard isInOpenWindow else { return }
        #if os(macOS)
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.low.rawValue])
        #else
        let speech = NSAttributedString(string: text, attributes: [
            .accessibilitySpeechAnnouncementPriority: UIAccessibilityPriority.low.rawValue
        ])
        UIAccessibility.post(notification: .announcement, argument: speech)
        #endif
        onAccessibilityAnnouncement?(text)
    }

    /// All native input surfaces use top-left-origin points and the renderer's snapped cell edges, which sit
    /// the viewport's part above their places in the grid.
    func cellRect(row: Int, column: Int) -> CGRect {
        guard let m = metrics else { return .zero }
        return CGRect(x: CGFloat(m.x(column)) / m.scale, y: CGFloat(m.y(row) - Float(viewport.part)) / m.scale,
                      width: CGFloat(m.x(column + 1) - m.x(column)) / m.scale,
                      height: CGFloat(m.rowHeightPixels) / m.scale)
    }

    /// The bounds of cells on the canvas, with wide glyphs whole, or nil when none are on it. Unlike ``selection``,
    /// the cells' rows count from the oldest in history, as the viewport's do.
    func rect(ofAbsolute cells: Selection) -> CGRect? {
        guard let bounds = viewport.bounds(of: cells) else { return nil }
        let scale = metrics?.scale ?? 1
        return CGRect(x: bounds.left / scale, y: bounds.top / scale, width: (bounds.right - bounds.left) / scale,
                      height: (bounds.bottom - bounds.top) / scale)
    }

    /// The rect a link's run covers.
    func rect(of run: LinkRun) -> CGRect {
        cellRect(row: run.row, column: run.columns.lowerBound)
            .union(cellRect(row: run.row, column: run.columns.upperBound - 1))
    }

    /// Where the link at a point sits: its run there and its runs on adjoining rows. A menu shown beside this rect
    /// clears every row of a link the program wrapped, without reaching a repeat of it further down.
    func linkRect(at point: CGPoint) -> CGRect? {
        guard let number = link(at: point)?.number else { return nil }
        let runs = linkRuns(of: number)
        guard let hit = runs.firstIndex(where: { rect(of: $0).contains(point) }) else { return nil }
        var (first, last) = (hit, hit)
        while first > 0, runs[first].row - runs[first - 1].row <= 1 { first -= 1 }
        while last < runs.count - 1, runs[last + 1].row - runs[last].row <= 1 { last += 1 }
        return runs[first...last].reduce(rect(of: runs[hit])) { $0.union(rect(of: $1)) }
    }

    /// The drawn cell under a point, as the viewport finds it.
    func cell(at point: CGPoint) -> (row: Int, column: Int)? {
        viewport.cell(at: pixel(point)).map { ($0.row - viewport.top, $0.column) }
    }

    /// A point in the view in the viewport's device pixels.
    func pixel(_ point: CGPoint) -> (x: Double, y: Double) {
        let scale = metrics?.scale ?? 1
        return (Double(point.x * scale), Double(point.y * scale))
    }

    var cursorRect: CGRect {
        guard let snapshot, snapshot.rows.indices.contains(snapshot.cursorRow) else { return .zero }
        return cellRect(row: snapshot.cursorRow, column: min(snapshot.size.columns - 1, snapshot.cursorColumn))
    }

    package func cellFrameInWindow(row: Int, column: Int) -> CGRect? {
        guard let gridSize, (0..<gridSize.rows).contains(row), (0..<gridSize.columns).contains(column) else { return nil }
        let cell = cellRect(row: row, column: column)
        #if os(macOS)
        return frameInWindow(cell, from: macInput)
        #else
        return frameInWindow(cell, from: self)
        #endif
    }

    func frameInWindow(_ rect: CGRect, from view: PlatformView) -> CGRect? {
        guard let window, !rect.isEmpty else { return nil }
        #if os(macOS)
        let frame = view.convert(rect, to: nil)
        return CGRect(x: frame.minX, y: window.frame.height - frame.maxY, width: frame.width, height: frame.height)
        #else
        return view.convert(rect, to: window)
        #endif
    }
}
