#if os(macOS)
import AppKit
import Carbon.HIToolbox
import ThrushCore

/// AppKit owns key interpretation and candidate windows. Only committed text leaves this responder.
@MainActor
final class MacTerminalInput: NSView, @MainActor NSTextInputClient, NSMenuItemValidation,
    NSViewToolTipOwner, @MainActor NSAccessibilityCustomRotorItemSearchDelegate {
    unowned let metalView: TerminalMetalView
    private var marked = NSAttributedString()
    private var insertion = NSRange(location: 0, length: 0)
    private var preview: NSTextView?
    /// When a displaced terminal's primary button came down, which may reclaim its client as a click.
    private var displacedClick: TimeInterval?
    private var singleClick: Task<Void, Never>?
    /// The scroll view that scrolls history, built and placed in the window when a scroll first needs it, or as the
    /// terminal shows under a title bar that draws its background. A scroll view lays out macOS's scroll edge effects
    /// as it joins a window or leaves it, and AppKit lays out every scroll view in a window as the window resizes, so
    /// elsewhere a terminal that hasn't scrolled since it showed keeps none there.
    private var history: MacHistoryScrollView?
    /// Whether the terminal holds its size while hidden, as a hidden tab's does. Its history scroll view then leaves
    /// the window once the frame that hides it shows, as `frameShown()` hears, keeping its position for the next
    /// scroll. Each one's scroll edge effect lays out in a pass of its own as the window resizes, even a hidden one
    /// whose size holds, so without that a resize's work grows with the window's hidden tabs.
    var holdsHistoryLayout = false {
        didSet { placeHistoryUnderTitleBar() }
    }
    /// Latest and find's bar, each built the first time it shows, so a new terminal costs neither.
    private var latest: MacLatestControl?
    private var findBar: MacFindBar?
    /// The query and Match Case the viewport last found, until find ends.
    private var found: (query: String, matchesCase: Bool)?
    /// Where find shares its query with Safari, Xcode and the other apps that find.
    var findPasteboard = NSPasteboard(name: .find)
    /// The adapter's own changes to the clip view, and a resize's, aren't scrolls.
    private var syncingHistory = false
    /// Ends the animation that carries a scroll to where it rests, `restingTarget`. While it runs, the clip view leads.
    private var restingTimer: Timer?
    private var restingTarget = 0
    /// A trackpad gesture's began event, held until its first travel picks history or the program.
    private var heldBegan: NSEvent?
    /// Whether the last trackpad gesture went to the program, so its momentum does too.
    private var gesturePassed = false
    private var previousCursor = CGRect.null
    private var accessibilityText: (text: AccessibleText, string: NSString)?
    private var readingCaret: AccessibleText.Caret?
    private var previousGeneration: UInt64?
    private var previousOffset: Int?
    private var accessibleLinks: [MacLinkElement]?
    private var modifierMonitor: Any?
    /// The cursor the terminal last showed, while the pointer is over the terminal rather than off it or over a view
    /// on top of it.
    private var shownCursor: NSCursor?
    /// The terminal's own cursor, the I-beam, or the shape the program gave the pointer with OSC 22.
    private var programCursor = (shape: "", cursor: NSCursor.iBeam)
    /// Whether the pointer is beside a finished command, where its bar shows.
    private var besideCommand = false
    private var linkToolTips: (layout: LinkToolTipLayout, installed: TimeInterval)?

    init(metalView: TerminalMetalView) {
        self.metalView = metalView
        super.init(frame: metalView.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Terminal")
        registerForDraggedTypes([.fileURL, .string])
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func invalidateAccessibleText() {
        previousGeneration = nil
        accessibilityText = nil
        accessibleLinks = nil
    }

    func refresh() {
        if !metalView.acceptsTerminalInput { discardComposition() }
        if previousGeneration != metalView.viewport.source?.generation || previousOffset != metalView.viewport.offset {
            accessibilityText = nil
            accessibleLinks = nil
            previousGeneration = metalView.viewport.source?.generation
            previousOffset = metalView.viewport.offset
            if isInOpenWindow, NSWorkspace.shared.isVoiceOverEnabled {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
        // A caret that's gone stays gone, even if the text it rested on comes back.
        if let readingCaret, metalView.selection != nil || accessible.text.index(of: readingCaret) == nil {
            self.readingCaret = nil
        }
        if let latest, !latest.isHidden { latest.apply(metalView.resolvedTheme) }
        if findBar?.isHidden == false { showMatches() }
        let cursor = metalView.cursorRect
        if cursor != previousCursor || preview != nil {
            previousCursor = cursor
            layoutMarkedText()
            if window?.firstResponder === self { inputContext?.invalidateCharacterCoordinates() }
        }
        syncHistory()
        // A program shapes the pointer as it draws, under a pointer that holds still.
        if let shape = metalView.viewport.source?.pointerShape, shape != programCursor.shape {
            programCursor = (shape, Self.cursor(named: shape))
            if pointerLocation != nil { showCursor() }
        }
        // Output, a reset or a detach can end the engagement between pointer events.
        if metalView.viewport.engagedLink == nil, shownCursor == .pointingHand { showCursor() }
        // Output and scrolling move text and commands under a pointer that holds still.
        if metalView.viewport.engagedLink != nil || modifierMonitor != nil {
            updatePointer(at: pointerLocation, flags: NSEvent.modifierFlags)
        }
    }

    func resetInteraction() {
        discardComposition()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(takeUnclaimedKeyboard),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        takeUnclaimedKeyboard()
        placeHistoryUnderTitleBar()
    }

    /// The terminal takes the keyboard as its window opens or becomes key while no view in it holds the keyboard, as
    /// a terminal window's does. A field the app focused keeps it, and of two terminals in a window the first takes it.
    @objc private func takeUnclaimedKeyboard() {
        guard let window, window.firstResponder === window, isInOpenWindow, !isHiddenOrHasHiddenAncestor else { return }
        window.makeFirstResponder(self)
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        metalView.inputFocusDidChange()
        Self.learnKeyboardLanguages()
        return true
    }

    private static var learnedKeyboardLanguages = false

    /// macOS works out the keyboard's languages the first time a text view in an app takes a key, which holds the
    /// main thread for about 8 ms after the key reaches the view. The first terminal to take the keyboard asks for
    /// them half a second later, once its window has drawn, so that wait comes before a person's first keystroke
    /// rather than with it. macOS answers only on the main thread, and the default mode keeps it out of a drag.
    private static func learnKeyboardLanguages() {
        guard !learnedKeyboardLanguages else { return }
        learnedKeyboardLanguages = true
        RunLoop.main.add(Timer(timeInterval: 0.5, repeats: false) { _ in
            guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
            _ = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages)
        }, forMode: .default)
    }

    override func resignFirstResponder() -> Bool {
        discardComposition()
        guard super.resignFirstResponder() else { return false }
        metalView.inputFocusDidChange()
        return true
    }

    private func discardComposition() {
        guard hasMarkedText() else { return }
        clearMarkedText()
        inputContext?.discardMarkedText()
    }

    private func clearMarkedText() {
        marked = NSAttributedString()
        insertion = NSRange(location: 0, length: 0)
        preview?.removeFromSuperview()
        preview = nil
    }

    // MARK: - Hardware keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.contains(.command) else {
            if !findKey(event), !commandKey(event) { super.keyDown(with: event) }
            return
        }
        // Give the active input method its navigation, escape and confirmation keys.
        if !hasMarkedText() {
            let modifiers = Self.modifiers(flags)
            if let key = Self.specialKey(event.keyCode) { return metalView.sendInput(.key(key, modifiers: modifiers)) }
            guard metalView.acceptsTerminalInput else { return }
            if flags.contains(.control) || optionIsMeta(flags), let key = Self.scalar(typedBy: event, with: []) {
                let shifted = Self.scalar(typedBy: event, with: .shift)
                metalView.sendInput(.key(.character(key, shifted: shifted), modifiers: modifiers))
                return
            }
        }
        if metalView.acceptsTerminalInput { interpretKeyEvents([event]) }
    }

    /// Whether the Option key held is one the app made Meta, so the key skips the text system that would compose
    /// with it. The flags' device bits say which Option key is down. An event that marks neither, as a synthesized
    /// one can, counts as either.
    private func optionIsMeta(_ flags: NSEvent.ModifierFlags) -> Bool {
        let meta = metalView.optionAsMeta
        guard flags.contains(.option), !meta.isEmpty else { return false }
        let left = flags.rawValue & Self.leftOptionBit != 0, right = flags.rawValue & Self.rightOptionBit != 0
        return (!left && !right) || (left && meta.contains(.left)) || (right && meta.contains(.right))
    }

    /// What the event's key types with only `modifiers` in the keyboard's layout, whatever Caps Lock does, when that's
    /// one scalar.
    private static func scalar(typedBy event: NSEvent, with modifiers: NSEvent.ModifierFlags) -> Unicode.Scalar? {
        guard let scalars = event.characters(byApplyingModifiers: modifiers)?.unicodeScalars, scalars.count == 1
        else { return nil }
        return scalars.first
    }

    /// The device bits IOKit sets in a key event's flags for the left and right Option keys.
    private static let leftOptionBit: UInt = 0x20, rightOptionBit: UInt = 0x40

    private static func specialKey(_ keyCode: UInt16) -> Terminal.Input.Key? {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        case 36, 76: .enter
        case 48: .tab
        case 51: .backspace
        case 53: .escape
        case 115: .home
        case 116: .pageUp
        case 117: .delete
        case 119: .end
        case 121: .pageDown
        case 114: .insert
        default: functionKeyCodes.firstIndex(of: keyCode).map { .function($0 + 1) }
        }
    }

    /// The virtual key codes of F1 through F12.
    private static let functionKeyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> Terminal.Input.Modifiers {
        var result: Terminal.Input.Modifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.alt) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }

    override func doCommand(by selector: Selector) {
        guard metalView.acceptsTerminalInput else { return }
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)): metalView.sendInput(.key(.enter))
        case #selector(insertTab(_:)): metalView.sendInput(.key(.tab))
        case #selector(insertBacktab(_:)): metalView.sendInput(.key(.tab, modifiers: .shift))
        case #selector(deleteBackward(_:)): metalView.sendInput(.key(.backspace))
        case #selector(deleteForward(_:)): metalView.sendInput(.key(.delete))
        case #selector(moveLeft(_:)): metalView.sendInput(.key(.left))
        case #selector(moveRight(_:)): metalView.sendInput(.key(.right))
        case #selector(moveUp(_:)): metalView.sendInput(.key(.up))
        case #selector(moveDown(_:)): metalView.sendInput(.key(.down))
        case #selector(cancelOperation(_:)):
            if hasMarkedText() { discardComposition() } else { metalView.sendInput(.key(.escape)) }
        default: super.doCommand(by: selector)
        }
    }

    // MARK: - Text composition

    private func attributed(_ value: Any) -> NSAttributedString? {
        if let value = value as? NSAttributedString { return value }
        if let value = value as? String { return NSAttributedString(string: value) }
        return nil
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard metalView.acceptsTerminalInput, let text = attributed(string)?.string else { return }
        let commit: String
        if hasMarkedText(), let valid = bounded(replacementRange, to: marked.length) {
            commit = (marked.string as NSString).replacingCharacters(in: valid, with: text)
        } else {
            commit = text
        }
        clearMarkedText()
        if !commit.isEmpty { metalView.sendInput(.text(commit)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard metalView.acceptsTerminalInput, let text = attributed(string) else { return }
        let buffer = NSMutableAttributedString(attributedString: marked)
        let replacement = bounded(replacementRange, to: buffer.length) ?? NSRange(location: 0, length: buffer.length)
        buffer.replaceCharacters(in: replacement, with: text)
        guard buffer.length > 0 else { clearMarkedText(); return }
        marked = buffer
        let local = bounded(selectedRange, to: text.length) ?? NSRange(location: text.length, length: 0)
        insertion = NSRange(location: replacement.location + local.location, length: local.length)
        layoutMarkedText()
        inputContext?.invalidateCharacterCoordinates()
    }

    func unmarkText() {
        guard metalView.acceptsTerminalInput else { clearMarkedText(); return }
        guard hasMarkedText() else { return }
        let commit = marked.string
        clearMarkedText()
        metalView.sendInput(.text(commit))
    }

    func selectedRange() -> NSRange { insertion }
    func markedRange() -> NSRange { NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: marked.length) }
    func hasMarkedText() -> Bool { marked.length > 0 }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .markedClauseSegment, .glyphInfo]
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), let valid = bounded(range, to: marked.length) else { return nil }
        actualRange?.pointee = valid
        return marked.attributedSubstring(from: valid)
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        if let preview, let valid = bounded(range, to: marked.length) {
            return preview.firstRect(forCharacterRange: valid, actualRange: actualRange)
        }
        actualRange?.pointee = NSRange(location: 0, length: 0)
        return window?.convertToScreen(convert(metalView.cursorRect, to: nil)) ?? .zero
    }

    func characterIndex(for point: NSPoint) -> Int { preview?.characterIndex(for: point) ?? 0 }

    // NSTextView supplies native shaping and candidate geometry for the transient marked string.
    private func layoutMarkedText() {
        guard hasMarkedText() else { return }
        let field: NSTextView
        if let preview { field = preview } else {
            field = MacPreeditView()
            field.isEditable = false
            field.isSelectable = false
            field.setAccessibilityElement(false)
            field.textContainerInset = .zero
            field.textContainer?.lineFragmentPadding = 0
            field.textContainer?.widthTracksTextView = false
            field.drawsBackground = true
            addSubview(field)
            preview = field
        }
        field.backgroundColor = NSColor(terminal: metalView.color(.background))
        let text = NSMutableAttributedString(attributedString: marked)
        let full = NSRange(location: 0, length: text.length)
        let font = GridMetrics.font(family: metalView.fontFamily,
                                    size: metalView.fontSize ?? GridMetrics.defaultPointSize) as NSFont
        text.addAttributes([.font: font, .foregroundColor: NSColor(terminal: metalView.color(.foreground))], range: full)
        text.enumerateAttribute(.underlineStyle, in: full) { value, range, _ in
            if value == nil { text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
        if insertion.length > 0 {
            text.addAttributes([.backgroundColor: NSColor.selectedTextBackgroundColor,
                                .foregroundColor: NSColor.selectedTextColor], range: insertion)
        }
        field.textStorage?.setAttributedString(text)
        let cell = metalView.cursorRect
        let width = min(max(1, bounds.width), max(cell.width, ceil(text.size().width) + 1))
        field.textContainer?.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        var height = cell.height
        if let container = field.textContainer, let manager = field.layoutManager {
            manager.ensureLayout(for: container)
            height = max(height, ceil(manager.usedRect(for: container).height))
        }
        field.frame = CGRect(x: max(0, min(cell.minX, bounds.maxX - width)),
                             y: max(0, min(cell.minY, bounds.maxY - height)), width: width, height: height)
    }

    // MARK: - Pasteboard and edit menu

    @objc func copy(_ sender: Any?) { copySelection(to: .general) }

    func copySelection(to pasteboard: NSPasteboard) {
        guard let text = metalView.selectedText, !text.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        metalView.glowCopy()
    }

    @objc func paste(_ sender: Any?) { paste(from: .general) }

    func paste(from pasteboard: NSPasteboard) {
        if metalView.acceptsTerminalInput, let text = pasteboard.string(forType: .string), !text.isEmpty {
            discardComposition()
            metalView.sendInput(.paste(text))
        }
    }

    override func selectAll(_ sender: Any?) {
        guard let size = metalView.viewport.source?.size else { return }
        let top = metalView.viewport.top
        metalView.selection = .init(anchor: .init(row: top, column: 0),
                                    head: .init(row: top + size.rows - 1, column: size.columns - 1))
        selectionDidChange()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): metalView.selectedText?.isEmpty == false
        case #selector(paste(_:)): metalView.acceptsTerminalInput && NSPasteboard.general.availableType(from: [.string]) != nil
        case #selector(selectAll(_:)): metalView.viewport.source != nil
        case #selector(selectOutput(_:)): menuItem.representedObject is Selection || metalView.output(barHeight: barHeight) != nil
        case #selector(performTextFinderAction(_:)), #selector(performFindPanelAction(_:)):
            NSTextFinder.Action(rawValue: menuItem.tag).map(canFind) ?? false
        default: true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        // AppKit's plug-ins would add AutoFill, which has nothing to fill in a terminal.
        menu.allowsContextMenuPlugIns = false
        let point = convert(event.locationInWindow, from: nil)
        if let link = metalView.link(at: point)?.link {
            addItems(for: link, to: menu)
            menu.addItem(.separator())
        }
        if let output = metalView.output(at: point) {
            for (title, action) in [("Select Output", #selector(selectOutput(_:))),
                                    ("Copy Output", #selector(copyOutput(_:)))] {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                (item.target, item.representedObject) = (self, output)
            }
            menu.addItem(.separator())
        }
        for (title, action) in [("Copy", #selector(copy(_:))), ("Paste", #selector(paste(_:))),
                                ("Select All", #selector(selectAll(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if let items = metalView.menuItems?(), !items.isEmpty {
            menu.addItem(.separator())
            items.forEach(menu.addItem)
        }
        return menu
    }

    // MARK: - Commands

    /// ⌘↑ and ⌘↓, which scroll to the previous and next command, and ⌘← and ⌘→, which move to the start and end of
    /// the line as ``Viewport/lineKey(end:shift:)`` sends them, and with ⇧ select to them, when no menu item claims them.
    /// ⌘ can't reach the program, so ⌘↑ and ⌘↓ are the reader's wherever there's nowhere to go.
    private func commandKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (event.keyCode, flags) {
        case (126, .command), (125, .command): landOnCommand(older: event.keyCode == 126)
        case (123, .command), (124, .command), (123, [.command, .shift]), (124, [.command, .shift]):
            guard !hasMarkedText() else { return false }
            metalView.sendInput(metalView.viewport.lineKey(end: event.keyCode == 124, shift: flags.contains(.shift)))
        default: return false
        }
        return true
    }

    /// Scrolls to the previous command, or the next unless `older`, as Latest does, from where a scroll it started
    /// is headed.
    private func landOnCommand(older: Bool) {
        let from = restingTimer == nil ? nil : restingTarget
        guard let target = metalView.landOnCommand(older: older, from: from, barHeight: barHeight) else { return }
        guard !metalView.reducesMotion else {
            return metalView.updateViewport { viewport in
                if target == viewport.latest { viewport.scrollToLatest() } else { viewport.scroll(by: target - viewport.position) }
            }
        }
        metalView.updateViewport { $0.beginScroll() }
        rest(at: target)
    }

    /// Select Output, from the menu over a command's output, or an app's menu item: selects that output, or else the
    /// output of the command at the top, or of the last finished command at the latest.
    @objc func selectOutput(_ sender: Any?) {
        guard let output = (sender as? NSMenuItem)?.representedObject as? Selection ?? metalView.output(barHeight: barHeight)
        else { return }
        metalView.select(output: output)
        readingCaret = nil
        selectionDidChange()
    }

    /// Copy Output, from the menu over a command's output, which selects the output so its copy lights up.
    @objc private func copyOutput(_ item: NSMenuItem) {
        selectOutput(item)
        copySelection(to: .general)
    }

    /// The height of find's bar where it covers the canvas's top, which a jump and Select Output keep below.
    private var barHeight: CGFloat { findBar?.isHidden == false ? findBar?.frame.maxY ?? 0 : 0 }

    // MARK: - Dropped files and text

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        metalView.acceptsTerminalInput && Self.dropped(on: sender.draggingPasteboard) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        drop(from: sender.draggingPasteboard)
    }

    /// Pastes what was dropped and takes the keyboard.
    func drop(from pasteboard: NSPasteboard) -> Bool {
        guard metalView.acceptsTerminalInput, let text = Self.dropped(on: pasteboard) else { return false }
        discardComposition()
        metalView.focusInput()
        metalView.sendInput(.paste(text))
        return true
    }

    /// Dropped files' paths, quoted for a shell, with a space after each so the next drop or argument stays apart, or
    /// else dropped text.
    private static func dropped(on pasteboard: NSPasteboard) -> String? {
        let files = files(on: pasteboard)
        if !files.isEmpty { return files.map { shellQuoted($0.path) + " " }.joined() }
        return pasteboard.string(forType: .string).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The files on a pasteboard, leaving out a Finder reference to a file that's gone, which reads as no path.
    private static func files(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.filter(\.isFileURL) ?? []
    }

    /// Letters, digits and the characters no shell treats specially, which a path can hold bare, as `shlex.quote` says.
    private static let bare = CharacterSet(charactersIn: "a"..."z").union(CharacterSet(charactersIn: "A"..."Z"))
        .union(CharacterSet(charactersIn: "0"..."9")).union(CharacterSet(charactersIn: "@%+=:,./_-"))

    /// The path bare when it can be, and in single quotes otherwise, with each quote it holds closed, escaped and
    /// reopened.
    private static func shellQuoted(_ path: String) -> String {
        if !path.isEmpty, path.unicodeScalars.allSatisfy(bare.contains) { return path }
        return "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    // MARK: - Find

    /// The standard Find menu's items, and an app's own find controls, reach the terminal through the responder chain.
    override func performTextFinderAction(_ sender: Any?) {
        if let tag = (sender as? NSValidatedUserInterfaceItem)?.tag, let action = NSTextFinder.Action(rawValue: tag) {
            find(action)
        }
    }

    /// The Find menu items from before `NSTextFinder`, whose tags number the same actions.
    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    /// ⌘F, ⌘G, ⌘⇧G and ⌘E, when no menu item claims them.
    func findKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let action: NSTextFinder.Action? = switch (event.charactersIgnoringModifiers?.lowercased(), flags) {
        case ("f", .command): .showFindInterface
        case ("g", .command): .nextMatch
        case ("g", [.command, .shift]): .previousMatch
        case ("e", .command): .setSearchString
        default: nil
        }
        guard let action, canFind(action) else { return false }
        find(action)
        return true
    }

    private func canFind(_ action: NSTextFinder.Action) -> Bool {
        guard metalView.viewport.source != nil else { return false }
        switch action {
        case .showFindInterface, .nextMatch, .previousMatch: return true
        case .setSearchString: return metalView.findableSelection != nil
        case .hideFindInterface: return findBar?.isHidden == false
        default: return false
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            let bar = showFindBar()
            window?.makeFirstResponder(bar.field)
            bar.field.selectText(nil)
        case .nextMatch, .previousMatch:
            guard !showFindBar().query.isEmpty else { return find(.showFindInterface) }
            step(next: action == .nextMatch)
        case .setSearchString:
            guard let text = metalView.findableSelection else { return }
            findBar?.query = text
            share(text)
            if findBar?.isHidden == false { findQuery() }
        case .hideFindInterface: endFind()
        default: break
        }
    }

    /// Shows the bar with the find pasteboard's query, which Safari and Xcode share. Nothing on the canvas moves
    /// until the person types or steps.
    @discardableResult private func showFindBar() -> MacFindBar {
        let findBar = self.findBar ?? addFindBar()
        guard findBar.isHidden else { return findBar }
        if let shared = findPasteboard.string(forType: .string), !shared.isEmpty { findBar.query = shared }
        findBar.apply(metalView.resolvedTheme)
        findBar.isHidden = false
        layoutSubtreeIfNeeded()
        showMatches()
        return findBar
    }

    private func addFindBar() -> MacFindBar {
        let findBar = MacFindBar(input: self)
        findBar.isHidden = true
        addSubview(findBar)
        self.findBar = findBar
        placeControls()
        return findBar
    }

    /// Finds the query as it changes, from where the person is looking.
    @objc func findQuery() {
        guard let findBar else { return }
        let query = (findBar.query, findBar.matchesCase)
        // The field sends its action again as it ends editing, after find ends.
        guard !findBar.isHidden, found.map({ $0 != query }) ?? true else { return }
        found = query
        metalView.find(query.0, matchCase: query.1, next: true, barHeight: findBar.frame.maxY)
        showMatches()
        metalView.announceMatches(query: query.0, stepped: false)
    }

    /// Goes to the next match or the previous one.
    func step(next: Bool) {
        guard let findBar, !findBar.query.isEmpty else { return }
        found = (findBar.query, findBar.matchesCase)
        metalView.find(findBar.query, matchCase: findBar.matchesCase, next: next, barHeight: findBar.frame.maxY)
        share(findBar.query)
        showMatches()
        metalView.announceMatches(query: findBar.query, stepped: true)
    }

    /// Ends find: the current match becomes the selection, and the terminal takes the keyboard back.
    @objc func endFind() {
        guard let findBar, !findBar.isHidden else { return }
        if found != nil {
            metalView.endFind()
            selectionDidChange()
        }
        found = nil
        share(findBar.query)
        findBar.isHidden = true
        window?.makeFirstResponder(self)
    }

    private func showMatches() {
        guard let findBar else { return }
        findBar.apply(metalView.resolvedTheme)
        findBar.status = found.map { metalView.matchStatus(query: $0.query) } ?? ""
    }

    /// Puts the query on the find pasteboard, where Safari and Xcode find it.
    private func share(_ query: String) {
        guard !query.isEmpty else { return }
        guard findPasteboard.string(forType: .string) != query else { return }
        findPasteboard.clearContents()
        findPasteboard.setString(query, forType: .string)
    }

    // MARK: - Pointer and selection

    override func mouseDown(with event: NSEvent) {
        cancelDisplacedClick()
        let outcome = press(.left, event)
        showCursor()
        // ⌘ can't reach the program, so a ⌘-click on a link is always the reader's, and leaves focus where it is.
        if case .none = outcome, metalView.viewport.engagedLink?.pressed == true { return }
        if metalView.inputAvailability == .displaced { displacedClick = event.timestamp }
        window?.makeFirstResponder(self)
        if case .select = outcome {
            readingCaret = nil
            selectionDidChange()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        // A drag within half a cell is still a click, which may reclaim a displaced terminal, so the release decides.
        let outcome = drag(.left, event)
        // A press that moves is no click on a command's bar.
        hover(at: convert(event.locationInWindow, from: nil))
        if case .select = outcome { selectionDidChange() }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let outcome = release(.left, event)
        hover(at: uncovered(event.locationInWindow))
        switch outcome {
        case .open(let number, let link):
            activate((number, link), at: point)
            updatePointer(at: uncovered(event.locationInWindow), flags: event.modifierFlags)
        case .click:
            // A second click selects a word and cancels this single click.
            if let pressed = displacedClick, event.timestamp - pressed <= NSEvent.doubleClickInterval,
               bounds.contains(point) {
                singleClick = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
                    self?.metalView.reclaim()
                }
            }
        case .select:
            // A click on a command's bar selected its output.
            readingCaret = nil
            selectionDidChange()
        default:
            break
        }
        displacedClick = nil
    }

    private func cancelDisplacedClick() {
        displacedClick = nil
        singleClick?.cancel()
        singleClick = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        cancelDisplacedClick()
        guard case .report = press(.right, event) else { return super.rightMouseDown(with: event) }
    }
    override func rightMouseDragged(with event: NSEvent) { drag(.right, event) }
    override func rightMouseUp(with event: NSEvent) { release(.right, event) }
    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, case .report = press(.middle, event) else {
            return super.otherMouseDown(with: event)
        }
    }
    override func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { drag(.middle, event) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { release(.middle, event) }
    }
    override func mouseMoved(with event: NSEvent) {
        watchModifiers(true)
        // Tracking areas don't see views on top, so this one keeps reporting the pointer over them. Crossing onto one,
        // the pointer takes its cursor, as AppKit asks a view for its cursor when the pointer crosses into it.
        let top = view(under: event.locationInWindow)
        if top !== self, shownCursor != nil { top?.cursorUpdate(with: event) }
        let point = top === self ? convert(event.locationInWindow, from: nil) : nil
        updatePointer(at: point, flags: event.modifierFlags)
        installLinkToolTips(at: event.timestamp)
        guard let point else { return }
        metalView.pointer { $0.hover(modifiers: Self.modifiers(event.modifierFlags), at: metalView.pixel(point)) }
    }

    override func mouseEntered(with event: NSEvent) {
        watchModifiers(true)
        updatePointer(at: uncovered(event.locationInWindow), flags: event.modifierFlags)
        installLinkToolTips(at: event.timestamp)
    }

    override func mouseExited(with event: NSEvent) {
        watchModifiers(false)
        updatePointer(at: nil, flags: event.modifierFlags)
    }

    /// The terminal left its window, or the window closed, so no event ends what the pointer or a scroll started.
    func leaveWindow() {
        watchModifiers(false)
        updatePointer(at: nil, flags: [])
        heldBegan = nil
        gesturePassed = false
        stopResting()
    }

    /// A resize can clamp the clip view, and one that returns before the next layout leaves the viewport as it was,
    /// so the clip view goes back to the position here.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        syncingHistory = true
        super.resizeSubviews(withOldSize: oldSize)
        syncingHistory = false
        placeControls()
        syncHistory()
    }

    override func updateTrackingAreas() {
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited,
                                                              .cursorUpdate, .inVisibleRect],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    private func press(_ button: Terminal.Input.Pointer.Button, _ event: NSEvent) -> Viewport.PointerOutcome {
        let point = convert(event.locationInWindow, from: nil)
        return metalView.pointer {
            $0.press(button, clicks: event.clickCount, modifiers: Self.modifiers(event.modifierFlags),
                     linkModifier: event.modifierFlags.contains(.command), at: metalView.pixel(point))
        }
    }

    @discardableResult
    private func drag(_ button: Terminal.Input.Pointer.Button, _ event: NSEvent) -> Viewport.PointerOutcome {
        let point = convert(event.locationInWindow, from: nil)
        return metalView.pointer {
            $0.drag(button, modifiers: Self.modifiers(event.modifierFlags), at: metalView.pixel(point))
        }
    }

    @discardableResult
    private func release(_ button: Terminal.Input.Pointer.Button, _ event: NSEvent) -> Viewport.PointerOutcome {
        let point = convert(event.locationInWindow, from: nil)
        return metalView.pointer {
            $0.release(button, modifiers: Self.modifiers(event.modifierFlags),
                       linkModifier: event.modifierFlags.contains(.command), at: metalView.pixel(point))
        }
    }

    /// Shows a command's bar while the pointer at `point` is beside it, and the cursor for where the pointer is. Off
    /// the terminal, at nil, the cursor is another view's.
    private func hover(at point: CGPoint?) {
        besideCommand = metalView.hoverCommand(at: point)
        guard point != nil else { return shownCursor = nil }
        showCursor()
    }

    /// AppKit asks for the cursor as the pointer crosses into the terminal or out of a view over it. Where a view is on
    /// top, the cursor is that view's.
    override func cursorUpdate(with event: NSEvent) {
        guard uncovered(event.locationInWindow) != nil else { return super.cursorUpdate(with: event) }
        shownCursor = nil
        showCursor()
    }

    /// Shows the pointing hand over an engaged link, the arrow beside a finished command, and otherwise the terminal's
    /// own cursor.
    private func showCursor() {
        let cursor = metalView.viewport.engagedLink != nil ? .pointingHand
            : besideCommand ? .arrow : programCursor.cursor
        guard cursor !== shownCursor else { return }
        shownCursor = cursor
        cursor.set()
    }

    /// The view the pointer at `location` in the window is over: the terminal, one of its own controls such as the
    /// find bar, or a view an app floats over it.
    private func view(under location: CGPoint) -> NSView? { window?.contentView?.superview?.hitTest(location) }

    /// The terminal's point at `location` in the window, or nil where the terminal isn't the view on top.
    private func uncovered(_ location: CGPoint) -> CGPoint? {
        view(under: location) === self ? convert(location, from: nil) : nil
    }

    /// The Mac's cursor for a CSS cursor name, or the I-beam for a name the Mac has no cursor for.
    private static func cursor(named name: String) -> NSCursor {
        switch name {
        case "default": .arrow
        case "pointer": .pointingHand
        case "context-menu": .contextualMenu
        case "crosshair": .crosshair
        case "vertical-text": .iBeamCursorForVerticalLayout
        case "alias": .dragLink
        case "copy": .dragCopy
        case "no-drop", "not-allowed": .operationNotAllowed
        case "grab": .openHand
        case "grabbing": .closedHand
        case "col-resize", "ew-resize": .columnResize
        case "row-resize", "ns-resize": .rowResize
        case "n-resize": .frameResize(position: .top, directions: .all)
        case "e-resize": .frameResize(position: .right, directions: .all)
        case "s-resize": .frameResize(position: .bottom, directions: .all)
        case "w-resize": .frameResize(position: .left, directions: .all)
        case "ne-resize", "nesw-resize": .frameResize(position: .topRight, directions: .all)
        case "nw-resize", "nwse-resize": .frameResize(position: .topLeft, directions: .all)
        case "se-resize": .frameResize(position: .bottomRight, directions: .all)
        case "sw-resize": .frameResize(position: .bottomLeft, directions: .all)
        case "zoom-in": .zoomIn
        case "zoom-out": .zoomOut
        default: .iBeam
        }
    }

    // MARK: - Links

    /// Where the pointer rests on the terminal in the key window, like the hover the tracking area reports, or nil off
    /// it or over a view on top of it.
    private var pointerLocation: CGPoint? {
        guard let window, window.isKeyWindow else { return nil }
        return uncovered(window.mouseLocationOutsideOfEventStream)
    }

    /// ⌘ over a link engages the whole link and shows the pointing hand. A ⌘-click keeps its link engaged
    /// until the button comes up, pressed only while the pointer is over it, like a button. Beside a finished
    /// command, the command's bar shows.
    private func updatePointer(at point: CGPoint?, flags: NSEvent.ModifierFlags) {
        let pixel = point.map(metalView.pixel)
        metalView.updateViewport { $0.engageLink(at: pixel, linkModifier: flags.contains(.command)) }
        hover(at: point)
    }

    /// Pressing ⌘ engages the link under a resting pointer, even while another view has focus.
    private func watchModifiers(_ watching: Bool) {
        if watching, modifierMonitor == nil {
            modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updatePointer(at: self.pointerLocation, flags: event.modifierFlags)
                }
                return event
            }
        } else if !watching, let monitor = modifierMonitor {
            NSEvent.removeMonitor(monitor)
            modifierMonitor = nil
        }
    }

    /// A web link opens. Any other link shows its menu below the link at the pointer, titled with where it goes.
    private func activate(_ hit: (number: UInt32, link: Terminal.Link), at point: CGPoint) {
        guard !metalView.openWebLink(hit.link), let rect = metalView.linkRect(at: point) else { return }
        let menu = NSMenu()
        menu.addItem(.sectionHeader(title: hit.link.displayedDestination))
        addItems(for: hit.link, to: menu)
        // The link stays pressed under its menu, through output that moves it.
        metalView.updateViewport { $0.holdLink(hit.number) }
        menu.popUp(positioning: nil, at: CGPoint(x: point.x, y: rect.maxY), in: self)
        metalView.updateViewport { $0.releaseLink(hit.number) }
    }

    private func addItems(for link: Terminal.Link, to menu: NSMenu) {
        if let url = link.openableURL {
            let open = menu.addItem(withTitle: "Open Link", action: #selector(openLink(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = url
        }
        let copy = menu.addItem(withTitle: link.copyTitle, action: #selector(copyLink(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = link.copiedText
    }

    @objc private func openLink(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { metalView.openURL(url) }
    }

    @objc private func copyLink(_ item: NSMenuItem) {
        guard let text = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private struct LinkToolTipLayout: Equatable {
        let generation: UInt64?
        let offset: Int
        let cell: CGRect
    }

    /// Every visible link has a standard tooltip that names where it goes. Links move with every frame of
    /// streaming output, so the tooltip rects follow at most four times a second, and each tooltip reads
    /// the link under the pointer when it shows.
    private func installLinkToolTips(at time: TimeInterval) {
        let viewport = metalView.viewport
        let layout = LinkToolTipLayout(generation: viewport.source?.generation, offset: viewport.offset,
                                       cell: metalView.cellRect(.init(row: viewport.top, column: 0)))
        if let linkToolTips, linkToolTips.layout == layout || time - linkToolTips.installed < 0.25 { return }
        linkToolTips = (layout, time)
        removeAllToolTips()
        for run in metalView.visibleLinks().flatMap(\.runs) { addToolTip(metalView.rect(of: run), owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        guard uncovered(convert(point, to: nil)) != nil, let link = metalView.link(at: point)?.link else { return "" }
        return link.openableURL == nil ? link.displayedDestination : "\(link.displayedDestination)\n⌘-click to open"
    }

    // MARK: - History

    /// A wheel event or a trackpad gesture picks history or the program with its first travel, and a gesture's
    /// momentum keeps its pick. History goes to the scroll view, whose live scroll and clip view changes move the
    /// position. The program gets the travel as rows.
    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.mayBegin) { metalView.wakeCompositor() }
        cancelDisplacedClick()
        let scale = metalView.metrics?.scale ?? 1
        let unit = event.hasPreciseScrollingDeltas ? scale : CGFloat(metalView.viewport.rowHeight)
        let distance = Int((-event.scrollingDeltaY * unit).rounded())
        let wholeScroll = event.phase.isEmpty && event.momentumPhase.isEmpty
        let ends = wholeScroll || !event.phase.isDisjoint(with: [.ended, .cancelled])
            || !event.momentumPhase.isDisjoint(with: [.ended, .cancelled])
        if event.phase.contains(.began) { (heldBegan, gesturePassed) = (event, false) }
        if wholeScroll || heldBegan != nil {
            guard distance != 0 else {
                if ends { heldBegan = nil }
                return
            }
            let began = heldBegan
            heldBegan = nil
            metalView.updateViewport { $0.beginScroll(offering: event.modifierFlags.contains(.shift) ? nil : distance) }
            gesturePassed = metalView.viewport.passes && !wholeScroll
            if !metalView.viewport.passes {
                endScroll()
                if let began, began !== event { placedHistory().scrollWheel(with: began) }
            }
        } else if event.momentumPhase.contains(.began), gesturePassed {
            metalView.updateViewport { $0.beginPass() }
        }
        guard metalView.viewport.passes else { return placedHistory().scrollWheel(with: event) }
        let rows = metalView.updateViewport { $0.pass(distance) }
        metalView.wheel(rows, modifiers: Self.modifiers(event.modifierFlags), at: convert(event.locationInWindow, from: nil))
        if ends { endScroll() }
    }

    private func selectionDidChange() {
        NSAccessibility.post(element: self, notification: .selectedTextChanged)
    }

    func endScroll() {
        stopResting()
        metalView.updateViewport { $0.endScroll() }
    }

    @objc private func scrollToLatest() {
        window?.makeFirstResponder(self)
        let target = metalView.viewport.latest
        guard !metalView.reducesMotion else { return metalView.updateViewport { $0.scrollToLatest() } }
        metalView.updateViewport { $0.beginScroll() }
        rest(at: target)
    }

    /// The scroll view can post after the terminal leaves its window or the window closes, when a glide's timer ends
    /// it. By then the terminal may be gone, so its own window comes first.
    private var isInOpenWindow: Bool { window != nil && metalView.isInOpenWindow }

    @objc private func liveScrollBegan() {
        guard isInOpenWindow else { return }
        stopResting()
        metalView.updateViewport { $0.beginScroll() }
    }

    /// A live scroll that ends within half a row of the latest carries on there, then ends at the latest as Latest
    /// does, so output during the glide is in view.
    @objc private func liveScrollEnded() {
        guard isInOpenWindow else { return }
        let target = metalView.viewport.resting(at: metalView.viewport.position)
        guard target != metalView.viewport.position, !metalView.reducesMotion else {
            metalView.updateViewport { $0.scroll(to: target) }
            return endScroll()
        }
        rest(at: target)
    }

    /// Animates the clip view to `target`, whose changes move the position, then ends there, or at the latest when it
    /// was headed there. The animation belongs to the scroll in progress, and stops when that scroll ends.
    private func rest(at target: Int) {
        stopResting()
        let toLatest = target == metalView.viewport.latest
        restingTarget = target
        let history = placedHistory()
        let origin = NSPoint(x: 0, y: CGFloat(target) / (metalView.metrics?.scale ?? 1))
        let duration = 0.2
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            history.contentView.animator().setBoundsOrigin(origin)
        }
        // A run loop timer ends the rest, because the group's completion handler doesn't run for a clip view's
        // bounds in a window that isn't on screen.
        let timer = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isInOpenWindow, self.metalView.viewport.isScrolling else { return }
                self.restingTimer = nil
                history.contentView.setBoundsOrigin(origin)
                history.reflectScrolledClipView(history.contentView)
                self.metalView.updateViewport { toLatest ? $0.scrollToLatest() : $0.endScroll() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        restingTimer = timer
    }

    private func stopResting() {
        guard let restingTimer else { return }
        restingTimer.invalidate()
        self.restingTimer = nil
        guard let history else { return }
        // An animation to where the clip view already is replaces the one in flight.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            history.contentView.animator().setBoundsOrigin(history.contentView.bounds.origin)
        }
    }

    /// The document is as tall as the clip view plus the content above the screen's latest, so the clip view's
    /// origin is the position. The clip view follows the position, as when output drops the oldest history under
    /// a scroll, except while an animation carries it to where a scroll rests. No animation outlives its scroll.
    private func syncHistory() {
        let viewport = metalView.viewport
        if let history, let document = history.documentView {
            let scale = metalView.metrics?.scale ?? 1
            let visible = history.contentView.bounds.size
            let extent = CGSize(width: visible.width, height: visible.height + CGFloat(viewport.latest) / scale)
            syncingHistory = true
            defer { syncingHistory = false }
            if document.frame.size != extent { document.setFrameSize(extent) }
            history.verticalLineScroll = CGFloat(viewport.rowHeight) / scale
            if !viewport.isScrolling { stopResting() }
            if restingTimer == nil, Int((history.contentView.bounds.minY * scale).rounded()) != viewport.position {
                history.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(viewport.position) / scale))
                history.reflectScrolledClipView(history.contentView)
            }
        }
        if !viewport.isAtLatest, latest?.isHidden != false { (latest ?? addLatest()).apply(metalView.resolvedTheme) }
        latest?.isHidden = viewport.isAtLatest
    }

    /// Whether the window's title bar draws a background of its own over the content beneath it, as a full-size content
    /// window's does unless its title bar appears transparent. macOS takes that background away only while a scroll
    /// view's top meets the title bar, so without one a terminal's canvas shows gray beneath the toolbar.
    private var titleBarDrawsBackground: Bool {
        guard let window else { return false }
        return window.styleMask.isSuperset(of: [.titled, .fullSizeContentView]) && !window.titlebarAppearsTransparent
    }

    /// A shown terminal under a title bar that draws its background keeps its history scroll view in the window, from
    /// before the window's next frame shows.
    private func placeHistoryUnderTitleBar() {
        if !holdsHistoryLayout, titleBarDrawsBackground { placedHistory() }
    }

    /// Whether the history scroll view waits for a frame to show before it leaves the window, or before it joins a
    /// window whose title bar began drawing its background after the terminal joined it.
    var placesHistoryOnceShown: Bool {
        holdsHistoryLayout ? history?.superview != nil : history?.superview == nil && titleBarDrawsBackground
    }

    /// A frame of the terminal showed. The clear pixel that hides it takes its history scroll view out of the window
    /// while it holds its size, and the frame that hides it doesn't wait for that layout.
    func frameShown() {
        if holdsHistoryLayout { history?.removeFromSuperview() } else { placeHistoryUnderTitleBar() }
    }

    /// The history scroll view in the window, for a scroll that needs it.
    @discardableResult private func placedHistory() -> MacHistoryScrollView {
        guard let history else { return addHistory() }
        place(history)
        return history
    }

    /// Adds the history scroll view beneath the terminal's other controls and brings it to the position.
    @discardableResult private func addHistory() -> MacHistoryScrollView {
        let history = MacHistoryScrollView()
        history.frame = bounds
        history.autoresizingMask = [.width, .height]
        history.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(historyDidScroll),
                                               name: NSView.boundsDidChangeNotification, object: history.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollBegan),
                                               name: NSScrollView.willStartLiveScrollNotification, object: history)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded),
                                               name: NSScrollView.didEndLiveScrollNotification, object: history)
        place(history)
        self.history = history
        syncHistory()
        return history
    }

    /// Puts the history scroll view beneath the terminal's other controls at the terminal's size, or takes it out of
    /// the window while the terminal holds it. Its position stays with its clip view.
    private func place(_ history: MacHistoryScrollView) {
        if holdsHistoryLayout {
            history.removeFromSuperview()
        } else if history.superview == nil {
            history.frame = bounds
            addSubview(history, positioned: .below, relativeTo: nil)
        }
    }

    private func addLatest() -> MacLatestControl {
        let latest = MacLatestControl()
        (latest.target, latest.action) = (self, #selector(scrollToLatest))
        latest.isHidden = true
        addSubview(latest)
        self.latest = latest
        placeControls()
        return latest
    }

    /// Latest rests 16 pt in from the bottom trailing corner. Find's bar floats 8 pt below the top and 16 pt in from
    /// the trailing edge, and a terminal too narrow for it takes the width from its field, so the bar stays 16 pt in
    /// from the leading edge too. Both lay out by frame, so neither asks the terminal for room.
    private func placeControls() {
        if let latest {
            let size = latest.intrinsicContentSize
            latest.frame = latest.frame(forAlignmentRect: NSRect(x: bounds.maxX - 16 - size.width,
                                                                 y: bounds.maxY - 16 - size.height, width: size.width,
                                                                 height: size.height))
        }
        if let findBar {
            let size = findBar.idealSize
            let width = min(size.width, max(0, bounds.width - 32))
            findBar.frame = NSRect(x: bounds.maxX - 16 - width, y: 8, width: width, height: size.height)
        }
    }

    @objc private func historyDidScroll() {
        guard !syncingHistory, isInOpenWindow, let history else { return }
        let y = Int((history.contentView.bounds.minY * (metalView.metrics?.scale ?? 1)).rounded())
        if metalView.viewport.isScrolling {
            metalView.updateViewport { $0.scroll(to: y) }
        } else {
            metalView.updateViewport { $0.scroll(by: y - $0.position) }
        }
    }

    // MARK: - Accessibility

    // VoiceOver addresses UTF-16 ranges, and its lines are the rows on the canvas. The text is built on the first
    // accessibility query for a displayed generation, and is reused as the user navigates by line or character.
    private var accessible: (text: AccessibleText, string: NSString) {
        if let accessibilityText { return accessibilityText }
        let text = metalView.viewport.accessibleText()
        let built = (text, text.text as NSString)
        accessibilityText = built
        return built
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = []
        if metalView.inputAvailability == .displaced {
            actions.append(NSAccessibilityCustomAction(name: "Reconnect") { [weak metalView] in metalView?.reclaim() ?? false })
        }
        if !metalView.viewport.isAtLatest {
            actions.append(NSAccessibilityCustomAction(name: "Return to latest output") { [weak self] in
                guard let self else { return false }
                scrollToLatest()
                return true
            })
        }
        // The app's own items in the terminal's menu, which a pointer reaches with a right-click.
        for item in metalView.menuItems?() ?? [] {
            guard let action = item.action, item.isEnabled, !item.isSeparatorItem else { continue }
            actions.append(NSAccessibilityCustomAction(name: item.title) {
                NSApplication.shared.sendAction(action, to: item.target, from: item)
            })
        }
        return actions.isEmpty ? nil : actions
    }

    /// Each visible link is a child VoiceOver lists in its Links rotor, and pressing one acts like a ⌘-click.
    private var linkElements: [MacLinkElement] {
        if let accessibleLinks { return accessibleLinks }
        let elements = metalView.visibleLinks().map {
            MacLinkElement(input: self, link: $0.link, runs: $0.runs, text: metalView.linkText($0.runs))
        }
        accessibleLinks = elements
        return elements
    }

    fileprivate func activate(_ link: Terminal.Link, runs: [LinkRun]) -> Bool {
        guard let run = runs.first else { return false }
        let rect = metalView.rect(of: run)
        activate((run.number, link), at: CGPoint(x: rect.minX, y: rect.midY))
        return true
    }

    fileprivate func screenFrame(of runs: [LinkRun]) -> CGRect {
        guard let window, let rect = metalView.rect(of: runs) else { return .zero }
        return window.convertToScreen(convert(rect, to: nil))
    }

    override func accessibilityChildren() -> [Any]? { (super.accessibilityChildren() ?? []) + linkElements }

    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        [NSAccessibilityCustomRotor(rotorType: .link, itemSearchDelegate: self)]
    }

    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor search: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        let filter = search.filterString
        let links = linkElements.filter { filter.isEmpty || $0.text.localizedCaseInsensitiveContains(filter) }
        // Output can rebuild the elements between searches, and a link keeps its number while it's visible.
        let current = (search.currentItem?.targetElement as? MacLinkElement).flatMap { item in
            links.firstIndex { $0.number == item.number }
        }
        let next = switch search.searchDirection {
        case .previous: current.map { $0 - 1 } ?? links.count - 1
        default: current.map { $0 + 1 } ?? 0
        }
        guard links.indices.contains(next) else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: links[next])
        result.customLabel = links[next].text
        return result
    }

    override func accessibilityValue() -> Any? { accessible.string }
    override func accessibilityNumberOfCharacters() -> Int { accessible.string.length }
    override func accessibilityVisibleCharacterRange() -> NSRange { NSRange(location: 0, length: accessible.string.length) }
    override func accessibilitySelectedText() -> String? { metalView.spokenSelectedText ?? "" }
    override func accessibilitySelectedTextRange() -> NSRange {
        let text = accessible.text
        if let selection = metalView.viewport.selection { return NSRange(text.range(of: selection)) }
        if let readingCaret, let index = text.index(of: readingCaret) { return NSRange(location: index, length: 0) }
        guard let source = metalView.viewport.source else { return NSRange(location: 0, length: 0) }
        let cursor = Viewport.Cell(row: source.history.count + source.cursorRow, column: source.cursorColumn)
        return NSRange(location: text.range(of: cursor).lowerBound, length: 0)
    }

    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard let valid = bounded(range, to: accessible.string.length) else { return }
        let text = accessible.text
        readingCaret = valid.length == 0 ? text.caret(at: valid.location) : nil
        metalView.updateViewport { $0.selection = valid.length == 0 ? nil : text.selection(in: characters(valid)) }
        selectionDidChange()
    }

    override func accessibilityInsertionPointLineNumber() -> Int {
        accessibilityLine(for: accessibilitySelectedTextRange().location)
    }
    override func accessibilityLine(for index: Int) -> Int {
        let text = accessible.text
        return text.row(at: index) - text.rows.lowerBound
    }
    override func accessibilityRange(forLine line: Int) -> NSRange {
        let text = accessible.text
        return text.range(ofRow: text.rows.lowerBound + line).map { NSRange($0) }
            ?? NSRange(location: NSNotFound, length: 0)
    }
    override func accessibilityString(for range: NSRange) -> String? {
        bounded(range, to: accessible.string.length).map { accessible.string.substring(with: $0) }
    }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map(NSAttributedString.init(string:))
    }
    override func accessibilityRange(for index: Int) -> NSRange {
        guard index >= 0, index < accessible.string.length else { return NSRange(location: NSNotFound, length: 0) }
        return accessible.string.rangeOfComposedCharacterSequence(at: index)
    }
    override func accessibilityRange(for point: NSPoint) -> NSRange {
        guard let window else { return NSRange(location: NSNotFound, length: 0) }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        guard let cell = metalView.viewport.cell(at: metalView.pixel(local)) else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(accessible.text.range(of: cell))
    }
    override func accessibilityFrame(for range: NSRange) -> NSRect {
        guard let window, let valid = bounded(range, to: accessible.string.length),
              let rect = metalView.rect(of: accessible.text.selection(in: characters(valid))) else {
            return .zero
        }
        return window.convertToScreen(convert(rect, to: nil))
    }

}

/// A link as VoiceOver reads it: its text, the link role, and where it goes as the help.
private final class MacLinkElement: NSAccessibilityElement, NSAccessibilityElementProtocol {
    unowned let input: MacTerminalInput
    let link: Terminal.Link
    let runs: [LinkRun]
    let text: String

    init(input: MacTerminalInput, link: Terminal.Link, runs: [LinkRun], text: String) {
        self.input = input
        self.link = link
        self.runs = runs
        self.text = text
        super.init()
        setAccessibilityRole(.link)
        setAccessibilityLabel(text)
        setAccessibilityHelp(link.displayedDestination)
        setAccessibilityURL(link.openableURL)
        setAccessibilityParent(input)
    }

    var number: UInt32 { runs[0].number }

    override func accessibilityIdentifier() -> String { "link-\(number)" }
    override func accessibilityFrame() -> NSRect {
        let (input, runs) = (input, runs)
        return MainActor.assumeIsolated { input.screenFrame(of: runs) }
    }

    override func accessibilityPerformPress() -> Bool {
        let (input, link, runs) = (input, link, runs)
        return MainActor.assumeIsolated { input.activate(link, runs: runs) }
    }
}

private final class MacPreeditView: NSTextView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MacHistoryScrollView: NSScrollView {
    private final class ExtentView: NSView { override var isFlipped: Bool { true } }
    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = false
        scrollerStyle = .overlay
        verticalScroller?.controlSize = .small
        autohidesScrollers = true
        borderType = .noBorder
        verticalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        documentView = ExtentView()
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), let scroller = verticalScroller,
              hit === scroller || hit.isDescendant(of: scroller) else { return nil }
        return hit
    }
}

extension TerminalMetalView {
    /// The standard edit commands use the general pasteboard. A packaged benchmark can use its own.
    package func copySelection(to pasteboard: NSPasteboard) { macInput.copySelection(to: pasteboard) }
    package func paste(from pasteboard: NSPasteboard) { macInput.paste(from: pasteboard) }
}

private func bounded(_ range: NSRange, to length: Int) -> NSRange? {
    guard range.location >= 0, range.location <= length, range.length >= 0 else { return nil }
    return NSRange(location: range.location, length: min(length - range.location, range.length))
}

/// The UTF-16 offsets a bounded range covers.
private func characters(_ range: NSRange) -> Range<Int> { range.location..<NSMaxRange(range) }
#endif
