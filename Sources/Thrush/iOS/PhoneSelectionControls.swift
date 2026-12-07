#if os(iOS)
import UIKit

/// UIKit supplies the handle shapes and edit menu. Their geometry comes from the same
/// terminal cells as Metal's selection, including the second column of a wide character.
@MainActor
final class PhoneSelectionControls: NSObject, UITextSelectionDisplayInteractionDelegate, @MainActor UIEditMenuInteractionDelegate {
    private unowned let scrollView: PhoneHistoryScrollView
    private var metalView: TerminalMetalView { scrollView.metalView }
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private var handles: [UIView & UITextSelectionHandleView] = []
    private var visibleButtons: [HandleTarget] = []
    private var active = false
    private var menuVisible = false
    private var lastSelection: Selection?
    private var movingStart = false
    private var dragOffset: CGPoint = .zero

    init(scrollView: PhoneHistoryScrollView) {
        self.scrollView = scrollView
        super.init()
        scrollView.addInteraction(menu)
    }

    func beginSelection() {
        active = true
        dismissMenu()
        if handles.isEmpty {
            // Obtain UIKit's standard selection handles for the same text input context as
            // the keyboard. Their positions track terminal cells rather than shaped text.
            let display = UITextSelectionDisplayInteraction(textInput: metalView.phoneInput, delegate: self)
            handles = display.handleViews
            for (index, handle) in handles.prefix(2).enumerated() {
                let target = HandleTarget()
                target.isAccessibilityElement = false
                target.accessibilityElementsHidden = true
                handle.direction = index == 0 ? .leading : .trailing
                handle.isUserInteractionEnabled = false
                handle.tintColor = nil  // Inherit the scroll view's tint; the input's idle caret is clear.
                target.addSubview(handle)
                target.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
                scrollView.addSubview(target)
                visibleButtons.append(target)
            }
        }
        if metalView.selection != nil { update() }
    }

    func update() {
        guard active else { return }
        guard let selection = metalView.selection else { return endSelection() }
        let edges = metalView.viewport.selectionEdges()
        // Rows clip at the canvas's padding, and so do the handles that mark them.
        let clipTop = metalView.superview.map { scrollView.convert($0.bounds, from: $0).minY } ?? -.infinity
        for (index, target) in visibleButtons.enumerated() {
            guard let pixels = index == 0 ? edges.start : edges.end else {
                target.isHidden = true
                continue
            }
            // The handles sit in the scroll view, which the terminal's lift doesn't move, and mark cells in the terminal.
            let scale = metalView.metrics?.scale ?? 1
            let edge = scrollView.convert(CGRect(x: pixels.x / scale, y: pixels.top / scale, width: 0,
                                                 height: (pixels.bottom - pixels.top) / scale), from: metalView)
            guard edge.midY >= clipTop else {
                target.isHidden = true
                continue
            }
            let handle = handles[index]
            let frame = handle.preferredFrame(for: edge)
            let hit = CGRect(x: frame.midX - 22, y: frame.midY - 22, width: 44, height: 44)
            target.isHidden = false
            target.frame = hit
            handle.frame = frame.offsetBy(dx: -hit.minX, dy: -hit.minY)
            target.edge = CGPoint(x: edge.minX, y: edge.midY)
        }
        if menuVisible {
            menu.updateVisibleMenuPosition(animated: false)
            if lastSelection != selection { menu.reloadVisibleMenu() }
        }
        lastSelection = selection
    }

    /// Hides the handles and the menu, leaving the selection drawn.
    func endSelection() {
        active = false
        visibleButtons.forEach { $0.isHidden = true }
        dismissMenu()
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: scrollView)
        guard let target = gesture.view as? HandleTarget else { return }
        switch gesture.state {
        case .began:
            dismissMenu()
            // The drag holds the other end until it lifts, so a press left from before mustn't hold one.
            metalView.updateViewport { $0.endPress() }
            movingStart = target === visibleButtons.first
            dragOffset = CGPoint(x: target.edge.x - point.x, y: target.edge.y - point.y)
        case .changed, .ended:
            let edge = CGPoint(x: point.x + dragOffset.x, y: point.y + dragOffset.y)
            let pixel = metalView.pixel(scrollView.convert(edge, to: metalView))
            movingStart = metalView.updateViewport { [movingStart] in $0.moveSelectionEnd(movingStart: movingStart, to: pixel) }
        default: break
        }
        if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
            metalView.updateViewport { $0.endPress() }
        }
        if gesture.state == .ended { showMenu() }
    }

    /// A short selection can put both 44 pt hit targets under the same fingertip.
    /// Pick the nearer system handle so the trailing target cannot mask the leading one.
    func hitTarget(at point: CGPoint) -> UIView? {
        guard active else { return nil }
        let candidates = visibleButtons.filter { !$0.isHidden && $0.frame.contains(point) }
        return candidates.min { a, b in
            hypot(a.center.x - point.x, a.center.y - point.y) < hypot(b.center.x - point.x, b.center.y - point.y)
        }
    }

    var protectedRects: [CGRect] {
        guard active else { return [] }
        var rects = visibleButtons.filter { !$0.isHidden }.map(\.frame)
        if menuVisible, let selectedRect { rects.append(selectedRect) }
        return rects
    }

    func showMenu() {
        guard let rect = selectedRect else { return }
        menu.presentEditMenu(with: .init(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.midY)))
    }

    func dismissMenu() {
        menu.dismissMenu()
        menuVisible = false
    }

    private var selectedRect: CGRect? {
        guard let selection = metalView.viewport.selection,
              let rect = metalView.rect(ofAbsolute: selection) else { return nil }
        return scrollView.convert(rect, from: metalView).intersection(scrollView.bounds)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        selectedRect ?? .null
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        var actions: [UIMenuElement] = []
        if metalView.viewport.selection != nil {
            actions.append(UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self, let text = metalView.selectedText else { return }
                UIPasteboard.general.string = text
                metalView.glowCopy()
            })
            actions.append(UIAction(title: "Select Line", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward"),
                                    attributes: .keepsMenuPresented) { [weak self] _ in
                self?.metalView.updateViewport { viewport in
                    if let selection = viewport.selection { viewport.selectLine(throughAbsoluteRow: selection.headRow) }
                }
            })
        }
        if let query = metalView.findableSelection {
            // The selection stays drawn while find runs, and its handles go, as the navigator takes the screen's bottom.
            actions.append(UIAction(title: "Find Selection", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                self?.endSelection()
                self?.metalView.findNavigator.present(query: query)
            })
        }
        if metalView.acceptsTerminalInput && UIPasteboard.general.hasStrings {
            actions.append(UIAction(title: "Paste", image: UIImage(systemName: "document.on.clipboard")) { [weak self] _ in
                self?.metalView.phoneInput.paste(nil)
            })
        }
        return UIMenu(children: actions)
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        menuVisible = true
        scrollView.layoutLatest()
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        menuVisible = false
        scrollView.layoutLatest()
    }

    private final class HandleTarget: UIView {
        var edge: CGPoint = .zero
    }
}
#endif
