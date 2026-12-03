#if os(macOS)
import AppKit
import ThrushCore

/// A 36 pt native glass capsule inside a 44 pt pointer target, which an inactive window dims like its toolbar
/// buttons. Reduce Transparency gives it the theme's opaque backing.
final class MacLatestControl: NSView {
    var onActivate: (() -> Void)?
    private let button = LatestButton(title: "Latest", target: nil, action: nil)
    private var theme = TerminalTheme.dark
    private var trackingEdge = false

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 104, height: 44))
        button.frame = bounds.insetBy(dx: 0, dy: 4)
        button.autoresizingMask = [.width, .height]
        button.target = self
        button.action = #selector(activate)
        button.bezelStyle = .glass
        button.borderShape = .capsule
        button.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.wantsLayer = true
        button.layer?.cornerRadius = button.frame.height / 2
        button.setAccessibilityLabel("Return to latest output")
        button.setAccessibilityIdentifier("terminal.latest")
        addSubview(button)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ theme: TerminalTheme) {
        guard self.theme != theme else { return }
        self.theme = theme
        updateMaterial()
    }

    /// The glass takes the theme's appearance, as the title bar takes the canvas's. AppKit draws no glass for a
    /// button that draws itself, so the opaque backing is the borderless button's layer, with the selection's
    /// colors while pressed.
    @objc fileprivate func updateMaterial() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let (fill, ink) = button.isHighlighted ? (theme.selection, theme.selectionInk)
            : (theme.opaqueBacking, theme.palette.foreground)
        button.appearance = NSAppearance(named: theme.palette.background.isDark ? .darkAqua : .aqua)
        button.isBordered = !opaque
        button.contentTintColor = opaque ? NSColor(terminal: ink) : nil
        button.layer?.backgroundColor = opaque ? NSColor(terminal: fill).cgColor : nil
        button.layer?.borderColor = NSColor(terminal: theme.palette.ansi[8]).cgColor
        button.layer?.borderWidth = opaque ? 1 : 0
    }

    @objc private func activate() { onActivate?() }

    // AppKit tracks clicks on the visible button. Its four-point margins track the same action.
    override func mouseDown(with event: NSEvent) { trackingEdge = true; button.highlight(true) }
    override func mouseDragged(with event: NSEvent) {
        if trackingEdge { button.highlight(bounds.contains(convert(event.locationInWindow, from: nil))) }
    }
    override func mouseUp(with event: NSEvent) {
        guard trackingEdge else { return }
        trackingEdge = false
        button.highlight(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { activate() }
    }
}

private final class LatestButton: NSButton {
    override class var cellClass: AnyClass? { get { LatestCell.self } set {} }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// AppKit's tracking and the margins' both press the button through its cell.
private final class LatestCell: NSButtonCell {
    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) {
        super.highlight(flag, withFrame: frame, in: view)
        if !isBordered { (view.superview as? MacLatestControl)?.updateMaterial() }
    }
}
#endif
