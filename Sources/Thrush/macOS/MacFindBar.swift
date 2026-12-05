#if os(macOS)
import AppKit
import ThrushCore

/// Find's bar: a search field whose magnifier menu has Match Case and which reads the count at its trailing end,
/// arrows to the next and previous match, and Done, on regular glass. Reduce Transparency gives it the theme's
/// opaque backing, as it does Latest.
final class MacFindBar: NSView, NSSearchFieldDelegate, NSMenuItemValidation {
    /// The query or Match Case changed.
    var onChange: (() -> Void)?
    /// The person asked for the next match, or else the previous one.
    var onStep: ((_ next: Bool) -> Void)?
    var onDone: (() -> Void)?
    /// A ⌘ key the field editor got because no menu item claimed it. Returns whether find took it.
    var onCommandKey: ((NSEvent) -> Bool)?
    let field: Field
    private(set) var matchesCase = false
    private let glass = NSGlassEffectView()
    private let content: NSStackView
    private var theme = TerminalTheme.dark

    var query: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    /// "2 of 6", "Not found", or nothing.
    var status: String {
        get { field.count.stringValue }
        set {
            guard newValue != field.count.stringValue else { return }
            field.count.stringValue = newValue
            // The count's frame follows its text before the window next draws, or the label clips the new text.
            field.needsLayout = true
            field.layoutSubtreeIfNeeded()
        }
    }

    init() {
        let field = Field()
        self.field = field
        let next = Self.arrow("chevron.up", "Next Match")
        let previous = Self.arrow("chevron.down", "Previous Match")
        let done = NSButton(title: "Done", target: nil, action: nil)
        content = NSStackView(views: [field, next, previous, done])
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")
        setAccessibilityIdentifier("terminal.find")

        field.delegate = self
        field.target = self
        field.action = #selector(queryChanged)
        field.sendsSearchStringImmediately = true
        field.placeholderString = "Find"
        field.setAccessibilityIdentifier("terminal.find.field")
        (field.cell as! FieldCell).editor.onCommandKey = { [weak self] in self?.onCommandKey?($0) ?? false }
        let menu = NSMenu()
        menu.addItem(withTitle: "Match Case", action: #selector(toggleMatchCase), keyEquivalent: "").target = self
        field.searchMenuTemplate = menu

        for (button, action, identifier) in [(next, #selector(findNext), "next"), (previous, #selector(findPrevious), "previous"),
                                             (done, #selector(finish), "done")] {
            (button.target, button.action) = (self, action)
            button.setAccessibilityIdentifier("terminal.find.\(identifier)")
        }
        content.orientation = .horizontal
        content.spacing = 4
        content.setCustomSpacing(8, after: previous)
        content.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let width = field.widthAnchor.constraint(equalToConstant: 180)
        width.priority = .defaultHigh
        width.isActive = true
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true

        addSubview(glass)
        Self.pin(glass, to: self)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMaterial),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        updateMaterial()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func layout() {
        super.layout()
        glass.cornerRadius = bounds.height / 2
        layer?.cornerRadius = bounds.height / 2
    }

    func apply(_ theme: TerminalTheme) {
        guard self.theme != theme else { return }
        self.theme = theme
        updateMaterial()
    }

    /// The glass and the controls take the theme's appearance, as Latest does.
    @objc private func updateMaterial() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        appearance = NSAppearance(named: theme.palette.background.isDark ? .darkAqua : .aqua)
        // Hidden glass hides what it holds, so under Reduce Transparency the controls sit on the bar itself.
        if opaque, content.superview !== self {
            glass.contentView = nil
            addSubview(content)
            Self.pin(content, to: self)
        } else if !opaque, glass.contentView !== content {
            content.removeFromSuperview()
            glass.contentView = content
            Self.pin(content, to: glass)
        }
        glass.isHidden = opaque
        layer?.backgroundColor = opaque ? NSColor(terminal: theme.opaqueBacking).cgColor : nil
        layer?.borderColor = NSColor(terminal: theme.palette.ansi[8]).cgColor
        layer?.borderWidth = opaque ? 1 : 0
    }

    private static func pin(_ view: NSView, to container: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    private static func arrow(_ symbol: String, _ label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)!
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    @objc private func queryChanged() { onChange?() }
    @objc private func findNext() { onStep?(true) }
    @objc private func findPrevious() { onStep?(false) }
    @objc private func finish() { onDone?() }

    @objc private func toggleMatchCase() {
        matchesCase.toggle()
        onChange?()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleMatchCase) { menuItem.state = matchesCase ? .on : .off }
        return true
    }

    /// Each keystroke finds as it lands. The field's action, which also comes from its clear button, arrives later.
    func controlTextDidChange(_ notification: Notification) { onChange?() }

    /// Return and ⇧Return find the next and previous match, as the up and down arrows do, and Esc ends find.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): onStep?(!(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
        case #selector(moveUp(_:)): onStep?(true)
        case #selector(moveDown(_:)): onStep?(false)
        case #selector(cancelOperation(_:)): onDone?()
        default: return false
        }
        return true
    }
}

extension MacFindBar {
    /// A search field that reads the count at its trailing end, before the clear button, as Safari's does.
    final class Field: NSSearchField {
        let count = NSTextField(labelWithString: "")

        init() {
            super.init(frame: .zero)
            count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            count.textColor = .secondaryLabelColor
            count.setAccessibilityElement(false)
            addSubview(count)
        }

        required init?(coder: NSCoder) { nil }
        override class var cellClass: AnyClass? { get { FieldCell.self } set {} }

        override func layout() {
            let cell = cell as! FieldCell
            let size = count.intrinsicContentSize
            cell.reserved = count.stringValue.isEmpty ? 0 : size.width + 4
            super.layout()
            let end = cell.cancelButtonRect(forBounds: bounds).minX
            count.frame = NSRect(x: end - size.width - 2, y: (bounds.height - size.height) / 2, width: size.width,
                                 height: size.height)
            currentEditor()?.frame = cell.searchTextRect(forBounds: bounds)
        }

        override func accessibilityValueDescription() -> String? { count.stringValue.isEmpty ? nil : count.stringValue }
    }

    private final class FieldCell: NSSearchFieldCell {
        let editor: FieldEditor = {
            let editor = FieldEditor(frame: .zero)
            editor.isFieldEditor = true
            return editor
        }()
        /// The width the count takes from the end of the text.
        var reserved: CGFloat = 0
        override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }

        override func searchTextRect(forBounds rect: NSRect) -> NSRect {
            var text = super.searchTextRect(forBounds: rect)
            text.size.width = max(0, text.width - reserved)
            return text
        }
    }

    /// The field's own editor, which leaves the find menu's actions to the terminal behind it, so the app's Find Next
    /// finds in the terminal while the field has the keyboard.
    private final class FieldEditor: NSTextView {
        var onCommandKey: ((NSEvent) -> Bool)?

        override func responds(to selector: Selector!) -> Bool {
            if selector == #selector(performTextFinderAction(_:)) || selector == #selector(performFindPanelAction(_:)) {
                return false
            }
            return super.responds(to: selector)
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command), onCommandKey?(event) == true { return }
            super.keyDown(with: event)
        }
    }
}
#endif
