#if os(iOS)
import ThrushCore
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
        let viewport = metalView.viewport
        if let source = viewport.source {
            let text = viewport.accessibleText()
            for line in text.lines {
                let label = text.text(in: line.range)
                guard !label.isEmpty else { continue }
                let generation = source.row(atAbsoluteIndex: line.rows.lowerBound).generation
                let id = LineID(generation: generation, occurrence: occurrences[generation, default: 0])
                occurrences[generation, default: 0] += 1
                let element = rows[id] ?? UIAccessibilityElement(accessibilityContainer: view)
                element.accessibilityLabel = label
                element.accessibilityTraits = .staticText
                let row = line.rows.lowerBound
                let frame = metalView.cellRect(.init(row: row, column: 0))
                    .union(metalView.cellRect(.init(row: line.rows.upperBound, column: source.size.columns - 1)))
                // Before the view has metrics, its cells have no size.
                element.accessibilityFrameInContainerSpace = frame.isEmpty ? .zero
                    : view.convert(frame, from: metalView)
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
        }
        if let spoken = metalView.spokenSelectedText, !spoken.isEmpty {
            let element = selectionElement ?? UIAccessibilityElement(accessibilityContainer: view)
            element.accessibilityLabel = "Selected text"
            element.accessibilityValue = spoken
            element.accessibilityTraits = [.staticText, .selected]
            if let selection = metalView.selection {
                let shown = metalView.viewport.rowsShown
                let endpoint = max(shown.lowerBound, min(shown.upperBound - 1, selection.head.row))
                // A selection that ends on a row's edge has its head just outside the grid.
                let column = max(0, min((metalView.gridSize?.columns ?? 1) - 1, selection.head.column))
                element.accessibilityFrameInContainerSpace = view.convert(metalView.cellRect(.init(row: endpoint, column: column)),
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
