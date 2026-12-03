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
        restartCursorBlink()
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

    func setInputAvailability(_ availability: InputAvailability, dismissKeyboard: Bool) {
        if inputAvailability != availability {
            let acceptedKeys = acceptsTerminalInput
            inputAvailability = availability
            forgetPointer()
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
        forgetPointer()
        engagedLink = nil
        #if os(macOS)
        macInput.resetInteraction()
        #else
        phoneInput.cancelPendingInput()
        #endif
    }

    /// The program's next pointer report starts fresh, with no buttons captured.
    func forgetPointer() { lastPointer = nil; capturedButtons.removeAll() }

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

    /// Reports the pointer at a drawn cell to a program that tracks it, on the screen's rows.
    func reportPointer(_ action: Terminal.Input.Pointer.Action, button: Terminal.Input.Pointer.Button,
                       row: Int, column: Int, modifiers: Terminal.Input.Modifiers = []) -> Bool {
        guard isPointerReporting, !modifiers.contains(.shift) || capturedButtons.contains(button) else { return false }
        switch action {
        case .press where button == .left || button == .middle || button == .right: capturedButtons.insert(button)
        case .release: capturedButtons.remove(button)
        default: break
        }
        let pointer = Terminal.Input.Pointer(action, button: button, row: screenRow(row), column: column, modifiers: modifiers)
        if action != .move || pointer != lastPointer {
            onInput?(.pointer(pointer))
            lastPointer = pointer
        }
        return true
    }

    /// Sends rows of scrolling to the program at a drawn cell, toward earlier output for positive rows. The core
    /// encodes each row as a wheel report, or as an arrow key on the alternate screen without reporting.
    func scrollProgram(rows: Int, row: Int, column: Int, modifiers: Terminal.Input.Modifiers = []) {
        guard programTakesScrolling, !modifiers.contains(.shift), rows != 0 else { return }
        let pointer = Terminal.Input.Pointer(.press, button: rows > 0 ? .wheelUp : .wheelDown, row: screenRow(row),
                                             column: column, modifiers: modifiers)
        for _ in 0..<min(64, abs(rows)) { onInput?(.pointer(pointer)) }
    }

    /// The screen's row at a drawn row. The drawing can show rows above the screen, as at rest on iPhone.
    private func screenRow(_ row: Int) -> Int { max(0, row - viewport.offset) }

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
        guard window != nil else { return }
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

    func cell(at point: CGPoint) -> (row: Int, column: Int)? {
        guard let m = metrics, let snapshot else { return nil }
        let y = Int(floor((point.y * m.scale + CGFloat(viewport.part) - CGFloat(m.y(0))) / CGFloat(m.rowHeightPixels)))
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
