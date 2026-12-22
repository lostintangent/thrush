#if os(iOS)
import ThrushCore
import UIKit

/// UIKit owns the editable document only until its input method commits. The terminal owns all echo.
final class PhoneTerminalInput: UITextView, UITextViewDelegate, UITextPasteDelegate {
    private weak var metalView: TerminalMetalView?
    private lazy var terminalKeyCommands = makeKeyCommands()
    private var editingDepth = 0
    private var cursorRect = CGRect.zero
    private var viewportWidth: CGFloat = 0
    private var theme: TerminalTheme?
    private var fontFamily: String?
    private var ink: Terminal.RGB?
    private var paper: Terminal.RGB?
    private var isResigning = false
    private lazy var keyRow = KeyRow(
        metalView: metalView,
        onKey: { [weak self] key in self?.sendKey(key) },
        onHide: { [weak self] in _ = self?.resignFirstResponder() },
        onMove: { [weak self] in self?.metalView?.canvas?.layoutViewport() }
    )

    init(metalView: TerminalMetalView) {
        self.metalView = metalView
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        pasteDelegate = self
        // Accessibility sees the input as the terminal's text field at the cursor, so Full Keyboard Access, a braille
        // keyboard and UI tests type into it. VoiceOver reads the lines through the history view.
        isAccessibilityElement = true
        accessibilityLabel = "Terminal"
        accessibilityIdentifier = "terminal.input"
        isScrollEnabled = false
        contentInsetAdjustmentBehavior = .never
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        writingToolsBehavior = .none
        allowsEditingTextAttributes = false
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        backgroundColor = .clear
        tintColor = .clear
        isOpaque = false
        inputAccessoryView = keyRow
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (self: Self, _) in self.matchKeyRowToWindow() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // The history scroll view handles terminal selection, scrolling and keyboard focus.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
    // Otherwise VoiceOver taps the cursor's cell, which a program that tracks taps would hear as a click.
    override func accessibilityActivate() -> Bool { metalView?.focusInput() ?? false }
    override var hasText: Bool { true }
    // The shell owns echo, so Shake to Undo and ⌘Z find nothing to undo here.
    override var undoManager: UndoManager? { nil }
    private var acceptsInput: Bool { metalView?.acceptsTerminalInput == true }
    override var canBecomeFirstResponder: Bool { acceptsInput && super.canBecomeFirstResponder }

    var showsKeyRow = true {
        didSet {
            guard showsKeyRow != oldValue else { return }
            keyRow.clearModifier()
            inputAccessoryView = showsKeyRow ? keyRow : nil
            if isFirstResponder { reloadInputViews() }
        }
    }

    /// UIKit measures the key row before the row joins the keyboard's window. A row that only then
    /// learns it is compact changes height as the keyboard arrives, and UIKit leaves the keyboard
    /// guide 16 points short of it. So the row takes the terminal window's size class from the start.
    private func matchKeyRowToWindow() {
        let sizeClass = traitCollection.verticalSizeClass
        guard sizeClass != .unspecified else { return }
        keyRow.traitOverrides.verticalSizeClass = sizeClass
        keyRow.updateTraitsIfNeeded()
    }

    /// Composition draws in the terminal's ink on its paper. The key row stays on the theme.
    func synchronize(cursorRect: CGRect, fontFamily: String?, pointSize: CGFloat, theme: TerminalTheme,
                     ink: Terminal.RGB, paper: Terminal.RGB) {
        if keyRow.isUserInteractionEnabled != acceptsInput {
            keyRow.isUserInteractionEnabled = acceptsInput
            keyRow.accessibilityElementsHidden = !acceptsInput
            accessibilityElementsHidden = !acceptsInput
            if !acceptsInput { keyRow.clearModifier() }
        }
        let width = metalView?.bounds.width ?? 0
        let themeChanged = self.theme != theme
        let inkChanged = self.ink != ink || self.paper != paper
        let fontChanged = font?.pointSize != pointSize || self.fontFamily != fontFamily
        guard themeChanged || inkChanged || fontChanged || self.cursorRect != cursorRect || viewportWidth != width else { return }
        self.cursorRect = cursorRect
        viewportWidth = width
        self.theme = theme
        self.ink = ink
        self.paper = paper
        if fontChanged {
            self.fontFamily = fontFamily
            font = GridMetrics.font(family: fontFamily, size: pointSize) as UIFont
        }
        if inkChanged {
            textColor = UIColor(terminal: ink)
            markedTextStyle = [
                .foregroundColor: UIColor(terminal: ink),
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
        }
        if themeChanged {
            keyRow.apply(theme)
            // The keyboard takes the input's appearance, so it matches the key row above it.
            overrideUserInterfaceStyle = theme.palette.background.isDark ? .dark : .light
        }
        layoutComposition()
    }

    private func layoutComposition() {
        guard let font, let metalView, let ink, let paper else { return }
        let marked = markedTextRange != nil
        let measuredWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2
        let width = min(metalView.bounds.width, max(cursorRect.width, measuredWidth))
        let x = min(cursorRect.minX, max(0, metalView.bounds.maxX - width))
        let rect = CGRect(x: x, y: cursorRect.minY, width: width,
                          height: max(cursorRect.height, ceil(font.lineHeight)))
        if frame != rect { frame = rect }
        backgroundColor = marked ? UIColor(terminal: paper) : .clear
        tintColor = marked ? UIColor(terminal: ink) : .clear
    }

    /// UITextInput implementations can call one another. Observe the complete edit after returning
    /// to the outermost call, when UIKit has updated both the text storage and its marked range.
    private func edit(_ action: () -> Void) {
        guard acceptsInput else { return }
        editingDepth += 1
        action()
        editingDepth -= 1
        if editingDepth == 0 { deliverCommittedText() }
    }

    func textViewDidChange(_ textView: UITextView) {
        if editingDepth == 0 { deliverCommittedText() }
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        if let markedText, !markedText.isEmpty {
            edit { super.setMarkedText(markedText, selectedRange: selectedRange) }
        } else {
            clearDocument()
        }
    }

    override func unmarkText() { edit { super.unmarkText() } }
    override func insertText(_ text: String) { edit { super.insertText(text) } }

    override func replace(_ range: UITextRange, withText text: String) {
        edit { super.replace(range, withText: text) }
    }

    override func deleteBackward() {
        if text.isEmpty && markedTextRange == nil {
            sendKey(.backspace)
        } else {
            edit { super.deleteBackward() }
        }
    }

    private func deliverCommittedText() {
        guard acceptsInput else { clearDocument(); return }
        guard markedTextRange == nil, let committed = text, !committed.isEmpty else {
            layoutComposition()
            return
        }
        clearDocument()
        switch committed {
        case "\n", "\r": sendKey(.enter)
        case "\t": sendKey(.tab)
        default:
            if !keyRow.armed.isEmpty, let character = Self.scalar(of: committed) {
                // An armed Shift types what the keyboard's own Shift would.
                sendKey(.character(Self.scalar(of: committed.lowercased()) ?? character,
                                   shifted: Self.scalar(of: committed.uppercased())))
            } else {
                keyRow.clearModifier()
                metalView?.sendInput(.text(committed))
            }
        }
    }

    private func clearDocument() {
        editingDepth += 1
        if markedTextRange != nil { super.unmarkText() }
        if !text.isEmpty { text = "" }
        // UIKit still records each edit privately, so drop its steps along with the text they describe.
        super.undoManager?.removeAllActions()
        editingDepth -= 1
        layoutComposition()
    }

    func cancelPendingInput() {
        clearDocument()
        keyRow.clearModifier()
    }

    override func becomeFirstResponder() -> Bool {
        if !isFirstResponder, canBecomeFirstResponder { matchKeyRowToWindow() }
        guard super.becomeFirstResponder() else { return false }
        metalView?.inputFocusDidChange()
        return true
    }

    override func resignFirstResponder() -> Bool {
        cancelPendingInput()
        isResigning = true
        defer { isResigning = false }
        guard super.resignFirstResponder() else { return false }
        metalView?.inputFocusDidChange()
        return true
    }

    /// The keyboard's height with the key row counted on time, from the keyboard layout guide's. The guide counts
    /// the key row while it's in the keyboard's window, wherever it is there, so it counts it a moment late both
    /// ways. As the keyboard shows, the guide adds it just after the keyboard's animation begins, and as it hides,
    /// the guide drops it just after the animation ends. So inside the show's animation, a key row that isn't in
    /// the window yet counts on top of the guide. From this input's resign or the key row's removal, where UIKit
    /// lays the canvas out for a hide, until the key row leaves the window, a guide no taller than the key row is
    /// the key row leaving. Over a hardware keyboard the key row is all of the keyboard, and UIKit can count it
    /// before the row reaches the screen, so until then a guide no taller than the key row is the key row arriving.
    /// A key row the app turns on over a software keyboard joins the window at the keyboard's top, where the guide
    /// counts it at once, outside any animation, and then rises above the keyboard inside the keyboard's animation.
    /// So outside an animation, a key row on the screen counts only as far as it has risen.
    func keyboardHeight(fromGuide height: CGFloat) -> CGFloat {
        let keyRowHeight = keyRow.intrinsicContentSize.height
        if inputAccessoryView !== keyRow || isResigning || !isFirstResponder {
            return keyRow.window != nil && height <= keyRowHeight ? 0 : height
        }
        if height <= keyRowHeight { return keyRow.isShown ? height : 0 }
        guard let window = keyRow.window else {
            return UIView.inheritedAnimationDuration > 0 ? height + keyRowHeight : height
        }
        guard keyRow.isShown, UIView.inheritedAnimationDuration == 0 else { return height }
        let risen = window.bounds.maxY - keyRow.convert(keyRow.bounds, to: window).minY
        return min(height, max(height - keyRowHeight, risen))
    }

    override func paste(_ sender: Any?) {
        guard acceptsInput else { return }
        metalView?.paste(from: .general)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard acceptsInput else { return }
        super.paste(itemProviders: itemProviders)
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        acceptsInput && super.canPaste(itemProviders)
    }

    // UIKit also delivers item-provider paste and drop operations through UITextPasteDelegate.
    func textPasteConfigurationSupporting(_ support: any UITextPasteConfigurationSupporting,
                                          performPasteOf attributedString: NSAttributedString,
                                          to textRange: UITextRange) -> UITextRange {
        pasteText(attributedString.string)
        return textRange
    }

    func pasteText(_ content: String) {
        guard acceptsInput, !content.isEmpty else { return }
        if markedTextRange != nil { unmarkText() }
        keyRow.clearModifier()
        metalView?.sendInput(.paste(content))
    }

    override func copy(_ sender: Any?) {
        if let selected = metalView?.selectedText, !selected.isEmpty {
            UIPasteboard.general.string = selected
            metalView?.glowCopy()
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(terminalKey(_:)) { return acceptsInput && markedTextRange == nil }
        if action == #selector(copy(_:)) { return metalView?.selectedText?.isEmpty == false }
        if action == #selector(paste(_:)) { return acceptsInput && UIPasteboard.general.hasStrings }
        if action == #selector(cut(_:)) { return false }
        return super.canPerformAction(action, withSender: sender)
    }

    private func sendKey(_ key: Terminal.Input.Key, modifiers: Terminal.Input.Modifiers = []) {
        guard acceptsInput else { return }
        var modifiers = modifiers
        modifiers.formUnion(keyRow.armed)
        keyRow.clearModifier()
        metalView?.sendInput(.key(key, modifiers: modifiers))
    }

    // UIKit binds unmodified arrows, Tab and several Control keys to local text editing before
    // delivering raw presses. Claim those commands while the remote terminal owns the caret.
    private static let navigation: [String: UIKeyboardHIDUsage] = [
        UIKeyCommand.inputUpArrow: .keyboardUpArrow, UIKeyCommand.inputDownArrow: .keyboardDownArrow,
        UIKeyCommand.inputLeftArrow: .keyboardLeftArrow, UIKeyCommand.inputRightArrow: .keyboardRightArrow,
        UIKeyCommand.inputHome: .keyboardHome, UIKeyCommand.inputEnd: .keyboardEnd,
        UIKeyCommand.inputPageUp: .keyboardPageUp, UIKeyCommand.inputPageDown: .keyboardPageDown,
        UIKeyCommand.inputEscape: .keyboardEscape, "\t": .keyboardTab,
    ]

    private func makeKeyCommands() -> [UIKeyCommand] {
        let modifiers: [UIKeyModifierFlags] = [[], .shift, .alternate, [.shift, .alternate],
                                              .control, [.control, .shift], [.control, .alternate],
                                              [.control, .alternate, .shift]]
        func command(_ input: String, _ flags: UIKeyModifierFlags) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(terminalKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            command.allowsAutomaticMirroring = false
            command.allowsAutomaticLocalization = false
            return command
        }
        let navigation = Self.navigation.keys.flatMap { key in modifiers.map { command(key, $0) } }
        let line = [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow].flatMap { key in
            [command(key, .command), command(key, [.command, .shift])]
        }
        let control = "abcdefghijklmnopqrstuvwxyz".map { command(String($0), .control) }
        return navigation + line + control
    }

    override var keyCommands: [UIKeyCommand]? {
        if !acceptsInput || markedTextRange != nil { return super.keyCommands }
        return terminalKeyCommands + (super.keyCommands ?? [])
    }

    @objc private func terminalKey(_ command: UIKeyCommand) {
        guard acceptsInput, markedTextRange == nil, let characters = command.input else { return }
        if command.modifierFlags.contains(.command), let metalView {
            let end = characters == UIKeyCommand.inputRightArrow, shift = command.modifierFlags.contains(.shift)
            return metalView.sendInput(metalView.viewport.lineKey(end: end, shift: shift))
        }
        let code = Self.navigation[characters] ?? .keyboardErrorUndefined
        guard let (key, mods) = Self.hardwareKey(code, characters: characters, flags: command.modifierFlags) else { return }
        sendKey(key, modifiers: mods)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard acceptsInput, markedTextRange == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        var unhandled = presses
        for press in presses.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let key = press.key, !key.modifierFlags.contains(.command) else { continue }
            guard let (input, modifiers) = Self.hardwareKey(key.keyCode, characters: key.charactersIgnoringModifiers,
                                                           shifted: Self.shifted(key), flags: key.modifierFlags)
            else { continue }
            sendKey(input, modifiers: modifiers)
            unhandled.remove(press)
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    /// What the key types with Shift. UIKit's characters hold it unless Control made them a control code or Option
    /// composed them, and then a letter's capital stands in.
    private static func shifted(_ key: UIKey) -> String {
        let typed = key.characters
        let printable = !typed.isEmpty && typed.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
        if printable && !key.modifierFlags.contains(.alternate) { return typed }
        return key.charactersIgnoringModifiers.uppercased()
    }

    /// The key a hardware press names, where `characters` is what it types alone and `shifted` what it types with
    /// Shift.
    static func hardwareKey(_ code: UIKeyboardHIDUsage, characters: String, shifted: String = "",
                            flags: UIKeyModifierFlags) -> (Terminal.Input.Key, Terminal.Input.Modifiers)? {
        let key: Terminal.Input.Key
        switch code {
        case .keyboardUpArrow: key = .up
        case .keyboardDownArrow: key = .down
        case .keyboardLeftArrow: key = .left
        case .keyboardRightArrow: key = .right
        case .keyboardHome: key = .home
        case .keyboardEnd: key = .end
        case .keyboardPageUp: key = .pageUp
        case .keyboardPageDown: key = .pageDown
        case .keyboardDeleteForward: key = .delete
        case .keyboardDeleteOrBackspace: key = .backspace
        case .keyboardEscape: key = .escape
        case .keyboardTab: key = .tab
        case .keyboardReturnOrEnter, .keypadEnter: key = .enter
        case .keyboardInsert: key = .insert
        case .keyboardF1, .keyboardF2, .keyboardF3, .keyboardF4, .keyboardF5, .keyboardF6,
             .keyboardF7, .keyboardF8, .keyboardF9, .keyboardF10, .keyboardF11, .keyboardF12:
            key = .function(code.rawValue - UIKeyboardHIDUsage.keyboardF1.rawValue + 1)
        default:
            // Physical printable keys go through the input method.
            guard flags.contains(.control), let character = scalar(of: characters) else { return nil }
            key = .character(character, shifted: scalar(of: shifted))
        }
        return (key, flags.terminalModifiers)
    }

    private static func scalar(of text: String) -> Unicode.Scalar? {
        text.unicodeScalars.count == 1 ? text.unicodeScalars.first : nil
    }
}

extension UIKeyModifierFlags {
    /// The modifiers a program hears. ⌘ stays with the system.
    var terminalModifiers: Terminal.Input.Modifiers {
        var modifiers = Terminal.Input.Modifiers()
        if contains(.shift) { modifiers.insert(.shift) }
        if contains(.alternate) { modifiers.insert(.alt) }
        if contains(.control) { modifiers.insert(.control) }
        return modifiers
    }
}

extension TerminalMetalView {
    /// The standard edit command uses the system pasteboard. A packaged benchmark can use its own.
    package func paste(from pasteboard: UIPasteboard) {
        if let text = pasteboard.string { phoneInput.pasteText(text) }
    }
}
#endif
