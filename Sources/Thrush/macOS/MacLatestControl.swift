#if os(macOS)
import AppKit
import ThrushCore

/// An extra-large native glass button that AppKit sizes from its label, which an inactive window dims like its
/// toolbar buttons. Reduce Transparency gives it the theme's opaque backing.
final class MacLatestControl: NSButton {
    var onActivate: (() -> Void)?
    private var theme = TerminalTheme.dark
    /// Without its bezel a button fits only its label, so the opaque backing keeps the glass's size.
    private var glassSize = NSSize.zero

    init() {
        super.init(frame: .zero)
        title = "Latest"
        target = self
        action = #selector(activate)
        bezelStyle = .glass
        borderShape = .capsule
        controlSize = .extraLarge
        image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: nil)
        imagePosition = .imageLeading
        imageHugsTitle = true
        glassSize = super.intrinsicContentSize
        wantsLayer = true
        layer?.cornerRadius = glassSize.height / 2
        setAccessibilityLabel("Return to latest output")
        setAccessibilityIdentifier("terminal.latest")
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }

    required init?(coder: NSCoder) { nil }
    override class var cellClass: AnyClass? { get { LatestCell.self } set {} }
    override var intrinsicContentSize: NSSize { glassSize }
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
        let (fill, ink) = isHighlighted ? (theme.selection, theme.resolvedSelectionForeground)
            : (theme.opaqueBacking, theme.palette.foreground)
        appearance = NSAppearance(named: theme.palette.background.isDark ? .darkAqua : .aqua)
        isBordered = !opaque
        contentTintColor = opaque ? NSColor(terminal: ink) : nil
        layer?.backgroundColor = opaque ? NSColor(terminal: fill).cgColor : nil
        layer?.borderColor = NSColor(terminal: theme.palette.ansi[8]).cgColor
        layer?.borderWidth = opaque ? 1 : 0
    }

    @objc private func activate() { onActivate?() }
}

/// Pressing the borderless button gives its opaque backing the selection's colors.
private final class LatestCell: NSButtonCell {
    override func highlight(_ flag: Bool, withFrame frame: NSRect, in view: NSView) {
        super.highlight(flag, withFrame: frame, in: view)
        if !isBordered { (view as? MacLatestControl)?.updateMaterial() }
    }
}
#endif
