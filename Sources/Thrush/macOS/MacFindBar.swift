#if os(macOS)
import AppKit
import ThrushCore

/// Find's bar: a search field whose magnifier menu has Match Case and which reads the count at its trailing end,
/// arrows to the next and previous match, and a close button, on regular glass. Reduce Transparency gives it the theme's
/// opaque backing, as it does Latest. The bar lays out by frame, so a narrow terminal takes width from the field
/// rather than growing to fit it.
final class MacFindBar: NSView, NSSearchFieldDelegate, NSMenuItemValidation {
    private weak var input: MacTerminalInput?
    let field: Field
    private(set) var matchesCase = false
    private let glass = NSGlassEffectView()
    private let content: Row
    private var theme = TerminalTheme.dark

    /// The bar's size with the field at its full width.
    var idealSize: NSSize { content.idealSize }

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

    init(input: MacTerminalInput) {
        self.input = input
        let field = Field()
        self.field = field
        let next = Self.button("chevron.up", "Next Match")
        let previous = Self.button("chevron.down", "Previous Match")
        let close = Self.button("xmark", "Close")
        (close.target, close.action) = (input, #selector(MacTerminalInput.endFind))
        content = Row(field: field, arrows: [next, previous], close: close)
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find")
        setAccessibilityIdentifier("terminal.find")

        field.delegate = self
        field.target = input
        field.action = #selector(MacTerminalInput.findQuery)
        field.sendsSearchStringImmediately = true
        field.placeholderString = "Find"
        field.focusRingType = .none
        field.setAccessibilityIdentifier("terminal.find.field")
        (field.cell as! FieldCell).editor.input = input
        let menu = NSMenu()
        menu.addItem(withTitle: "Match Case", action: #selector(toggleMatchCase), keyEquivalent: "").target = self
        field.searchMenuTemplate = menu

        (next.target, next.action) = (self, #selector(findNext))
        (previous.target, previous.action) = (self, #selector(findPrevious))
        for (button, identifier) in [(next, "next"), (previous, "previous"), (close, "close")] {
            button.setAccessibilityIdentifier("terminal.find.\(identifier)")
        }

        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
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
        // Hidden glass hides what it holds, so under Reduce Transparency the controls sit on the bar itself. The
        // glass sizes its content itself.
        if opaque, content.superview !== self {
            glass.contentView = nil
            content.translatesAutoresizingMaskIntoConstraints = true
            content.autoresizingMask = [.width, .height]
            content.frame = bounds
            addSubview(content)
        } else if !opaque, glass.contentView !== content {
            content.removeFromSuperview()
            glass.contentView = content
        }
        glass.isHidden = opaque
        layer?.backgroundColor = opaque ? NSColor(terminal: theme.opaqueBacking).cgColor : nil
        layer?.borderColor = NSColor(terminal: theme.palette.ansi[8]).cgColor
        layer?.borderWidth = opaque ? 1 : 0
    }

    private static func button(_ symbol: String, _ label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)!
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    @objc private func findNext() { input?.step(next: true) }
    @objc private func findPrevious() { input?.step(next: false) }

    @objc private func toggleMatchCase() {
        matchesCase.toggle()
        input?.findQuery()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleMatchCase) { menuItem.state = matchesCase ? .on : .off }
        return true
    }

    /// Each keystroke finds as it lands. The field's action, which also comes from its clear button, arrives later.
    func controlTextDidChange(_ notification: Notification) { input?.findQuery() }

    /// Return and ⇧Return find the next and previous match, as the up and down arrows do, and Esc ends find.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)): input?.step(next: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
        case #selector(moveUp(_:)): input?.step(next: true)
        case #selector(moveDown(_:)): input?.step(next: false)
        case #selector(cancelOperation(_:)): input?.endFind()
        default: return false
        }
        return true
    }
}

extension MacFindBar {
    /// The field, then the arrows and the close button, each centered on the row. The field is 180 pt wide where there's
    /// room and gives way down to its least width. A narrower row drops the arrows, then the close button, since
    /// Return, ⇧Return and Esc still step and end find, and the field keeps what's left, because typing is the point.
    /// The field sits the same inset from every edge, so its capsule nests in the bar's.
    private final class Row: NSView {
        private typealias Item = (view: NSView, width: CGFloat, space: CGFloat)
        let field: Field
        let arrows: [NSButton]
        let close: NSButton
        private static let inset: CGFloat = 4
        private static let fieldWidth: CGFloat = 180
        /// Room to type a short query beside a count such as "2 of 6".
        private static let leastFieldWidth: CGFloat = 120

        init(field: Field, arrows: [NSButton], close: NSButton) {
            (self.field, self.arrows, self.close) = (field, arrows, close)
            super.init(frame: .zero)
            for view in [field] + arrows + [close] { addSubview(view) }
        }

        required init?(coder: NSCoder) { nil }

        /// The buttons, in the order a narrow row drops them, each with its width and the space before it.
        private var groups: [[Item]] { [arrows.map { ($0, 24, 4) }, [(close, 24, 4)]] }

        var idealSize: NSSize {
            let height = ([field] + arrows + [close]).map(\.intrinsicContentSize.height).max() ?? 0
            return NSSize(width: 2 * Self.inset + Self.fieldWidth + Self.width(of: groups), height: 2 * Self.inset + height)
        }

        override func layout() {
            super.layout()
            var groups = groups
            while !groups.isEmpty, bounds.width - 2 * Self.inset - Self.width(of: groups) < Self.leastFieldWidth {
                groups.removeFirst()
            }
            let shown = groups.flatMap { $0 }
            var x = bounds.width - Self.inset
            for (view, width, space) in shown.reversed() {
                x -= width
                place(view, x: x, width: width)
                x -= space
            }
            for view in arrows + [close] { view.isHidden = !shown.contains { $0.view === view } }
            place(field, x: Self.inset, width: max(0, x - Self.inset))
        }

        private static func width(of groups: [[Item]]) -> CGFloat {
            groups.joined().reduce(0) { $0 + $1.width + $1.space }
        }

        private func place(_ view: NSView, x: CGFloat, width: CGFloat) {
            let height = view.intrinsicContentSize.height
            view.frame = view.frame(forAlignmentRect: NSRect(x: x, y: (bounds.height - height) / 2, width: width,
                                                              height: height))
        }
    }

    /// A search field that reads the count at its trailing end, before the clear button, as Safari's does. A field too
    /// narrow for the count and a few typed characters hides the count, and VoiceOver still reads it.
    final class Field: NSSearchField {
        let count = NSTextField(labelWithString: "")
        /// Room to type a few characters beside the count.
        private static let leastTextWidth: CGFloat = 32

        init() {
            super.init(frame: .zero)
            count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            count.textColor = .secondaryLabelColor
            count.alignment = .right
            count.setAccessibilityElement(false)
            addSubview(count)
        }

        required init?(coder: NSCoder) { nil }
        override class var cellClass: AnyClass? { get { FieldCell.self } set {} }

        override func layout() {
            let cell = cell as! FieldCell
            // Whole points with one to spare, so the label never clips its last digit.
            let size = NSSize(width: ceil(count.intrinsicContentSize.width) + 1,
                              height: ceil(count.intrinsicContentSize.height))
            cell.reserved = 0
            let room = cell.searchTextRect(forBounds: bounds).width
            count.isHidden = count.stringValue.isEmpty || room < size.width + 4 + Self.leastTextWidth
            cell.reserved = count.isHidden ? 0 : size.width + 4
            super.layout()
            let end = cell.cancelButtonRect(forBounds: bounds).minX
            count.frame = NSRect(x: end - size.width - 2, y: ((bounds.height - size.height) / 2).rounded(),
                                 width: size.width, height: size.height)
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
        weak var input: MacTerminalInput?

        override func responds(to selector: Selector!) -> Bool {
            if selector == #selector(performTextFinderAction(_:)) || selector == #selector(performFindPanelAction(_:)) {
                return false
            }
            return super.responds(to: selector)
        }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.command), input?.findKey(event) == true { return }
            super.keyDown(with: event)
        }
    }
}
#endif
