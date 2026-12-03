import ThrushCore
#if os(macOS)
import AppKit

/// Fixed cursor-colored spokes keep their contrast when AppKit makes the window inactive.
@MainActor final class CursorSpinner: NSView {
    private let spokes = (0..<8).map { _ in CAShapeLayer() }
    private let trail: [Float] = [1, 0.92, 0.82, 0.70, 0.57, 0.45, 0.34, 0.24]
    private(set) var animates = false
    var ink: CGColor? {
        didSet {
            guard ink != oldValue else { return }
            for spoke in spokes { spoke.strokeColor = ink }
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for (index, spoke) in spokes.enumerated() {
            spoke.lineCap = .round
            spoke.opacity = trail[index]
            spoke.actions = ["strokeColor": NSNull(), "path": NSNull(), "lineWidth": NSNull()]
            layer?.addSublayer(spoke)
        }
        setAccessibilityRole(.busyIndicator)
        setAccessibilityElement(true)
        setAccessibilityIdentifier("terminal.cursorSpinner")
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func place(in frame: CGRect) {
        guard frame != self.frame else { return }
        let sizeChanged = frame.size != self.frame.size
        self.frame = frame
        guard sizeChanged else { return }
        let side = min(frame.width, frame.height)
        for (index, spoke) in spokes.enumerated() {
            let angle = -CGFloat(index) * .pi / 4
            func point(_ radius: CGFloat) -> CGPoint {
                CGPoint(x: bounds.midX + side * radius * sin(angle), y: bounds.midY + side * radius * cos(angle))
            }
            let path = CGMutablePath()
            path.move(to: point(0.23))
            path.addLine(to: point(0.39))
            spoke.path = path
            spoke.lineWidth = side * 0.18
        }
    }

    func setAnimating(_ animating: Bool) {
        guard animates != animating else { return }
        animates = animating
        for (index, spoke) in spokes.enumerated() {
            if animating {
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.values = (0..<spokes.count).map { trail[(index + $0) % spokes.count] }
                pulse.calculationMode = .discrete
                pulse.duration = 0.8
                pulse.repeatCount = .infinity
                spoke.add(pulse, forKey: "pulse")
            } else {
                spoke.removeAnimation(forKey: "pulse")
            }
        }
    }
}
#else
import UIKit

@MainActor final class CursorSpinner: UIActivityIndicatorView {
    init() {
        super.init(style: .medium)
        hidesWhenStopped = false
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "terminal.cursorSpinner"
    }

    required init(coder: NSCoder) { super.init(coder: coder) }

    func place(in frame: CGRect) {
        let scale = frame.width / bounds.width
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        if self.transform != transform { self.transform = transform }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if self.center != center { self.center = center }
    }

    func setAnimating(_ animating: Bool) {
        guard isAnimating != animating else { return }
        if animating { startAnimating() } else { stopAnimating() }
    }
}
#endif

extension TerminalMetalView {
    /// Shows the spinner over the cursor's cell while the view waits for its session, with a label VoiceOver reads,
    /// or removes it for `nil`. The view draws no cursor while the spinner shows.
    func setWaiting(_ label: String?) {
        if let label {
            let spinner = cursorSpinner ?? CursorSpinner()
            #if os(macOS)
            if spinner.accessibilityLabel() != label { spinner.setAccessibilityLabel(label) }
            #else
            if spinner.accessibilityLabel != label { spinner.accessibilityLabel = label }
            #endif
            guard cursorSpinner == nil else { return }
            cursorSpinner = spinner
            addSubview(spinner)
            updateCursorSpinner()
        } else {
            guard let spinner = cursorSpinner else { return }
            spinner.removeFromSuperview()
            cursorSpinner = nil
        }
        invalidateFrame()
    }

    private var spinnerPosition: (row: Int, column: Int) {
        let cursor = cursorRect
        guard let snapshot, snapshot.cursorVisible, !cursor.isEmpty, bounds.contains(cursor) else { return (0, 0) }
        return (snapshot.cursorRow, min(snapshot.cursorColumn, snapshot.size.columns - 1))
    }

    private var visibleCursorCell: CGRect {
        let position = spinnerPosition
        let cell = cellRect(row: position.row, column: position.column)
        // Grid coordinates start at the top left. AppKit's Metal view may be unflipped.
        #if os(macOS)
        return macInput.convert(cell, to: self)
        #else
        return cell
        #endif
    }

    func updateCursorSpinner() {
        guard let spinner = cursorSpinner else { return }
        let cell = visibleCursorCell
        let side = min(16, cell.width, cell.height)
        guard side > 0, bounds.contains(cell), active, isInOpenWindow else {
            spinner.setAnimating(false)
            spinner.isHidden = true
            return
        }
        let rect = CGRect(x: cell.midX - side / 2, y: cell.midY - side / 2, width: side, height: side)
        #if os(macOS)
        spinner.ink = spinnerInk.cgColor
        #else
        spinner.color = UIColor(terminal: spinnerInk)
        #endif
        spinner.place(in: rect)
        spinner.isHidden = false
        spinner.setAnimating(!reducesMotion)
    }

    /// Match the painted cursor, allowing contrast headroom for antialiasing at small cell sizes.
    private var spinnerInk: Terminal.RGB {
        var ink = color(.cursor)
        var paper = color(.background)
        if let snapshot {
            let (y, x) = spinnerPosition
            let row = snapshot.rows[y]
            let start = x > 0 && row[x].width == 0 && row[x - 1].width == 2 ? x - 1 : x
            let cell = row[start]
            if selection?.columns(in: y, width: snapshot.size.columns)?.overlaps(start..<(start + max(1, cell.width))) == true {
                ink = resolvedTheme.selectionInk
                paper = resolvedTheme.selection
            } else {
                let style = cell.style
                paper = switch style.inverse ? style.foreground : style.background {
                case .default: style.inverse ? color(.foreground) : paper
                case .indexed(let index): color(.indexed(index))
                case let .rgb(r, g, b): .init(red: r, green: g, blue: b)
                }
            }
        }
        guard ink.contrast(with: paper) < 4.5 else { return ink }
        return paper.isDark ? .white : .init(red: 0, green: 0, blue: 0)
    }

    /// Top-left window coordinates, measured independently from the grid and its native indicator.
    package var cursorCellFrameInWindow: CGRect? { frameInWindow(visibleCursorCell, from: self) }

    package var cursorSpinnerFrameInWindow: CGRect? {
        guard let spinner = cursorSpinner, !spinner.isHidden else { return nil }
        return frameInWindow(spinner.bounds, from: spinner)
    }
}
