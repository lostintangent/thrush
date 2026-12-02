#if os(iOS)
import UIKit

/// Build an accessible line only when UIKit requests the reading order. Output and frame
/// timing remain independent of the length of history when VoiceOver is idle.
@MainActor
final class PhoneAccessibleText {
    private struct LineID: Hashable {
        let generation: UInt64
        let occurrence: Int
    }

    private var rows: [LineID: UIAccessibilityElement] = [:]
    private var cached: [Any]?
    private var selectionElement: UIAccessibilityElement?

    func invalidate() { cached = nil }

    func elements(in view: PhoneHistoryScrollView, latest: UIButton) -> [Any] {
        if let cached { return cached }
        let metalView = view.metalView
        var result: [Any] = []
        var next: [LineID: UIAccessibilityElement] = [:]
        var occurrences: [UInt64: Int] = [:]
        if let snapshot = metalView.snapshot {
            var start = metalView.viewport.firstRowOnCanvas
            while start < snapshot.rows.count, let line = metalView.line(row: start) {
                // Always advance, so a viewport whose source disagrees with the snapshot can't stall the walk.
                let end = max(start, min(line.headRow, snapshot.rows.count - 1))
                let text = metalView.text(in: line, spoken: true)
                if !text.isEmpty {
                    let generation = snapshot.rows[start].generation
                    let id = LineID(generation: generation, occurrence: occurrences[generation, default: 0])
                    occurrences[generation, default: 0] += 1
                    let element = rows[id] ?? UIAccessibilityElement(accessibilityContainer: view)
                    element.accessibilityLabel = text
                    element.accessibilityTraits = .staticText
                    element.accessibilityFrameInContainerSpace = view.convert(metalView.cellRect(row: start, column: 0)
                        .union(metalView.cellRect(row: end, column: snapshot.size.columns - 1)), from: metalView)
                    let row = start
                    element.accessibilityCustomActions = [
                        UIAccessibilityCustomAction(name: "Select line") { [weak view] _ in
                            guard let view else { return false }
                            view.selectAccessibleLine(row)
                            return true
                        },
                    ]
                    if metalView.onDisplacedTap != nil {
                        element.accessibilityCustomActions?.append(UIAccessibilityCustomAction(name: "Reconnect") { [weak view] _ in
                            view?.metalView.tapDisplacedGrid() ?? false
                        })
                    } else if metalView.acceptsTerminalInput {
                        element.accessibilityCustomActions?.append(UIAccessibilityCustomAction(name: "Type in terminal") { [weak view] _ in
                            view?.metalView.focusInput() ?? false
                        })
                    }
                    next[id] = element
                    result.append(element)
                }
                start = end + 1
            }
        }
        if let selected = metalView.selectedText, !selected.isEmpty {
            let element = selectionElement ?? UIAccessibilityElement(accessibilityContainer: view)
            element.accessibilityLabel = "Selected text"
            element.accessibilityValue = metalView.spokenSelectedText
            element.accessibilityTraits = [.staticText, .selected]
            if let selection = metalView.selection {
                let endpoint = max(0, min(metalView.snapshot.map { $0.rows.count - 1 } ?? 0, selection.headRow))
                element.accessibilityFrameInContainerSpace = view.convert(metalView.cellRect(row: endpoint, column: selection.headColumn),
                                                                          from: metalView)
            }
            element.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Copy") { [weak view] _ in
                    guard let value = view?.metalView.selectedText else { return false }
                    UIPasteboard.general.string = value
                    return true
                },
                UIAccessibilityCustomAction(name: "Clear selection") { [weak view] _ in
                    view?.metalView.selection = nil
                    return view != nil
                },
            ]
            selectionElement = element
            result.append(element)
        }
        if result.isEmpty {
            let element = EmptyTerminalElement(accessibilityContainer: view)
            element.accessibilityLabel = "Terminal"
            element.accessibilityTraits = .button
            element.accessibilityFrameInContainerSpace = view.bounds
            result.append(element)
        }
        rows = next
        if !latest.isHidden { result.append(latest) }
        cached = result
        return result
    }

    private final class EmptyTerminalElement: UIAccessibilityElement {
        override func accessibilityActivate() -> Bool {
            guard let metalView = (accessibilityContainer as? PhoneHistoryScrollView)?.metalView else { return false }
            return metalView.tapDisplacedGrid() || metalView.focusInput()
        }
    }
}
#endif
