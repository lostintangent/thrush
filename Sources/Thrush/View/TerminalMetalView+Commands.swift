#if os(macOS)
import AppKit
#else
import UIKit
#endif
import ThrushCore

// ⌘↑ and ⌘↓ jump between the commands a shell marks, and Select Output selects one's output. Beside a finished command,
// a pointer shows its bar, which a click on selects its output.
extension TerminalMetalView {
    /// Where ⌘↑ goes, or ⌘↓ unless `older`, from where a scroll in progress is headed, `from`, below the canvas's top
    /// `barHeight` points, as ``Viewport/landOnCommand(older:from:barHeight:)`` finds it. The command it lands on
    /// shows its bar from the next frame. Returns the position to scroll to, or nil when there's nowhere to go.
    func landOnCommand(older: Bool, from: Int? = nil, barHeight: CGFloat = 0) -> Int? {
        let barHeight = pixels(barHeight)
        let target = updateViewport { $0.landOnCommand(older: older, from: from, barHeight: barHeight) }
        if target != nil { invalidateFrame() }
        return target
    }

    /// The pointer rests at a point, or leaves the canvas at nil, as ``Viewport/hoverCommand(at:)`` takes it. Returns
    /// whether the point is beside a finished command, where the pointer shows as the arrow.
    @discardableResult
    func hoverCommand(at point: CGPoint?) -> Bool {
        let hovered = (viewport.hoveredCommand?.rows, viewport.hoveredCommand?.left)
        let point = point.map(pixel)
        let beside = updateViewport { $0.hoverCommand(at: point) }
        if hovered != (viewport.hoveredCommand?.rows, viewport.hoveredCommand?.left) { invalidateFrame() }
        return beside
    }

    /// The output of the finished command around a point, which Select Output and Copy Output take from a menu there.
    func output(at point: CGPoint) -> Selection? { viewport.output(at: pixel(point)) }

    /// The output Select Output takes without a point, below the canvas's top `barHeight` points, as
    /// ``Viewport/output(barHeight:)`` finds it.
    func output(barHeight: CGFloat = 0) -> Selection? { viewport.output(barHeight: pixels(barHeight)) }

    /// Selects a command's output.
    func select(output: Selection) { updateViewport { $0.selection = output } }

    /// The color the bar a jump lands on draws in: the system accent on a Mac, and the view's tint on iPhone.
    var accent: Terminal.RGB? {
        #if os(macOS)
        var color: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.controlAccentColor.cgColor }
        return color.flatMap(Terminal.RGB.init)
        #else
        return Terminal.RGB(tintColor.resolvedColor(with: traitCollection).cgColor)
        #endif
    }

    private func pixels(_ points: CGFloat) -> Int { Int((points * (metrics?.scale ?? 1)).rounded(.up)) }
}

#if os(iOS)
// ⌘↑ and ⌘↓ from a hardware keyboard reach the terminal, as find's keys do, so they work on a closed client too. They
// come before the text system's moves to the start and end, since the caret is the program's.
extension TerminalMetalView {
    static let jumpCommands = [
        UIKeyCommand(title: "Previous Command", action: #selector(previousCommand), input: UIKeyCommand.inputUpArrow,
                     modifierFlags: .command),
        UIKeyCommand(title: "Next Command", action: #selector(nextCommand), input: UIKeyCommand.inputDownArrow,
                     modifierFlags: .command),
    ].map { command in
        command.wantsPriorityOverSystemBehavior = true
        return command
    }

    @objc private func previousCommand() { historyScrollView.landOnCommand(older: true) }
    @objc private func nextCommand() { historyScrollView.landOnCommand(older: false) }
}
#endif
