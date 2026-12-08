import AppKit
import Carbon.HIToolbox
import SwiftUI
import Thrush

/// The quick terminal: one terminal a keystroke away from any app, on a sheet of the window's glass that hangs under
/// the menu bar of the screen you're typing on. Its hotkey, its menu bar item and the palette bring it and send it
/// away, and so do ⌘W and a click in another window. It takes the keyboard without bringing Thrush forward, so the app
/// in front stays in front and has the keyboard back when the sheet leaves.
@MainActor @Observable package final class QuickTerminal: NSObject, NSWindowDelegate {
    package static let shared = QuickTerminal()

    /// The defaults Settings keeps the hotkey and the menu bar item in.
    package nonisolated static let hotkeyKey = "quickTerminalHotkey"
    nonisolated static let menuBarItemKey = "showsMenuBarItem"
    /// The share of each screen's height the sheet takes there, by the screen's name.
    private static let sharesKey = "quickTerminalHeights"

    /// How far inside the screen's sides and under its menu bar the sheet hangs.
    static let inset = CGSize(width: 8, height: 6)
    /// The share of a screen's height the sheet takes until its bottom edge is dragged.
    static let share = 0.45
    /// The least height the bottom edge leaves, a few rows with the grid's padding.
    static let minimumHeight: CGFloat = 96

    @ObservationIgnored private let workspace = Workspace.shared
    @ObservationIgnored fileprivate private(set) var sheet: Sheet?
    /// The sheet's window, once a summon or a terminal kept from before has made it.
    package var window: NSWindow? { sheet }
    @ObservationIgnored private var item: NSStatusItem?
    @ObservationIgnored private var hotkey: Hotkey?
    /// Whether the sheet shows, or is on its way in, which the menus watch so their commands act on its terminal.
    private(set) var isShown = false
    /// Whether the sheet has slid away and shows nothing, so its terminal lets go of what it draws into.
    fileprivate private(set) var isAway = true
    /// Whether Settings is recording a new hotkey, while the old one types into it rather than calling the sheet.
    private(set) var isRecordingHotkey = false { didSet { applySettings() } }
    @ObservationIgnored private var recorder: Any?
    /// Where the sheet rests, and how far above that and how opaque it is on its way in and out.
    @ObservationIgnored private var rest = CGRect.zero
    @ObservationIgnored private var offset = SpringValue(0)
    @ObservationIgnored private var opacity = SpringValue(0)
    @ObservationIgnored private lazy var clock = FrameClock { [weak self] seconds in self?.step(seconds) ?? false }
    /// The sheet's height, and how far down the screens the pointer was, as a drag on its bottom edge began.
    @ObservationIgnored private var resizing: (height: CGFloat, pointer: CGFloat)?

    /// Puts the item in the menu bar and listens for the hotkey, as Settings say. Once the launch first leaves the main
    /// thread idle, the sheet's terminal starts and the sheet is made, so the first summon makes neither in its frames
    /// and its text is there the moment it comes.
    func start() {
        applySettings()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        // It runs once, last as the main thread goes to wait, after Core Animation commits the launch's frame.
        let idle = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                      .max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.prepare() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), idle, .defaultMode)
    }

    /// Starts the sheet's terminal and makes the sheet ahead of a summon, unless no hotkey or menu bar item can summon
    /// it and no terminal was kept from before.
    private func prepare() {
        guard sheet == nil, hotkey != nil || item != nil || workspace.quick != nil else { return }
        if workspace.quick?.hasEnded ?? true { startTerminal() }
        _ = makeSheet()
    }

    func toggle() {
        isShown ? dismiss() : summon()
    }

    /// Slides the sheet down under the menu bar of the screen you're typing on, with its terminal's text already there
    /// and the keyboard in it from the first frame. Its terminal starts in the home folder the first time.
    func summon() {
        if workspace.quick?.hasEnded ?? true { startTerminal() }
        let sheet = self.sheet ?? makeSheet()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        rest = Self.frame(on: screen.frame, visible: screen.visibleFrame, share: share(on: screen))
        let reducesMotion = Motion.reducesMotion
        if !sheet.isVisible {
            offset.jump(to: reducesMotion ? 0 : rest.height)
            opacity.jump(to: 0)
        }
        isShown = true
        isAway = false
        let spring = reducesMotion ? Motion.fade(0.15) : Motion.settle
        offset.move(to: 0, on: spring)
        opacity.move(to: 1, on: spring)
        sheet.setFrame(rest.offsetBy(dx: 0, dy: offset.value), display: false)
        sheet.alphaValue = opacity.value
        sheet.makeKeyAndOrderFront(nil)
        // A sheet summoned again on its way out is key already.
        workspace.quick?.isInFront = sheet.isKeyWindow
        clock.attach(to: sheet.contentView)
        clock.start()
    }

    /// Slides the sheet back up as it fades, and gives the keyboard back to the app that had it.
    func dismiss() {
        guard isShown else { return }
        isShown = false
        resizing = nil
        workspace.quick?.isInFront = false
        let reducesMotion = Motion.reducesMotion
        // Both take 0.2 s, without a bounce.
        let spring = Motion.fade(reducesMotion ? 0.15 : 0.2)
        offset.move(to: reducesMotion ? offset.value : rest.height, on: spring)
        opacity.move(to: 0, on: spring)
        clock.start()
    }

    private func step(_ seconds: Double) -> Bool {
        offset.step(seconds)
        opacity.step(seconds)
        guard let sheet else { return false }
        sheet.setFrameOrigin(CGPoint(x: rest.minX, y: rest.minY + offset.value))
        sheet.alphaValue = opacity.value
        let isMoving = offset.isMoving || opacity.isMoving
        if !isMoving, !isShown {
            // The window server keeps the last frame of a window ordered out, so the sheet's terminal lets its
            // surfaces go while the sheet shows nothing, and the sheet orders out a frame later.
            guard isAway else {
                isAway = true
                return true
            }
            sheet.orderOut(nil)
            if workspace.quick?.hasEnded == true { startTerminal() }
        }
        return isMoving
    }

    /// The sheet's terminal is in front of a person while the sheet has the keyboard, so its bells ring rather than
    /// notify.
    package func windowDidBecomeKey(_ notification: Notification) {
        workspace.quick?.isInFront = isShown
    }

    /// A click in another window, or another app coming forward, sends the sheet away.
    package func windowDidResignKey(_ notification: Notification) {
        // The paste sheet takes the keyboard from the sheet it asks on, which stays.
        guard sheet?.attachedSheet == nil else { return }
        workspace.quick?.isInFront = false
        dismiss()
    }

    /// The sheet leaves when its terminal's program ends, and a new terminal starts once it's away.
    fileprivate func ended(_ split: Split) {
        guard workspace.quick === split else { return }
        if isShown {
            dismiss()
        } else if sheet?.isVisible != true {
            startTerminal()
        }
    }

    /// Starts a terminal in the home folder in place of one whose program ended. The sheet's view attaches it while
    /// the sheet is away, so the next summon finds its prompt already there.
    private func startTerminal() {
        workspace.quick?.isClosed = true
        workspace.quick = workspace.terminal()
        workspace.save()
    }

    private func makeSheet() -> Sheet {
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            rest = Self.frame(on: screen.frame, visible: screen.visibleFrame, share: share(on: screen))
        }
        // It's made where it first shows, so its terminal measures its grid and attaches while it's away. A window
        // made with no size is on no screen, and its terminal's layer would keep a scale of 0 and show nothing.
        let sheet = Sheet(content: SheetContent(workspace: workspace), frame: rest)
        sheet.delegate = self
        sheet.contentView?.layoutSubtreeIfNeeded()
        self.sheet = sheet
        return sheet
    }

    // MARK: Where it hangs

    /// Where the sheet rests on a screen: inside its sides and under its menu bar, `share` of the screen's height tall,
    /// and never shorter than a few rows or longer than the screen leaves below the menu bar.
    static func frame(on screen: CGRect, visible: CGRect, share: Double) -> CGRect {
        let top = visible.maxY - inset.height
        let tallest = max(minimumHeight, top - visible.minY - inset.height)
        let height = min(max((screen.height * share).rounded(), minimumHeight), tallest)
        return CGRect(x: visible.minX + inset.width, y: top - height, width: visible.width - 2 * inset.width,
                      height: height)
    }

    /// Moves the sheet's bottom edge with the pointer, at `pointer` points down the screens, and keeps the height for
    /// the screen once the drag ends.
    fileprivate func resize(to pointer: CGFloat, ended: Bool) {
        guard let sheet, let screen = sheet.screen else { return }
        let start = resizing ?? (rest.height, pointer)
        resizing = ended ? nil : start
        rest = Self.frame(on: screen.frame, visible: screen.visibleFrame,
                          share: (start.height + pointer - start.pointer) / screen.frame.height)
        sheet.setFrame(rest.offsetBy(dx: 0, dy: offset.value), display: true)
        guard ended else { return }
        var shares = UserDefaults.standard.dictionary(forKey: Self.sharesKey) ?? [:]
        shares[screen.localizedName] = rest.height / screen.frame.height
        UserDefaults.standard.set(shares, forKey: Self.sharesKey)
    }

    private func share(on screen: NSScreen) -> Double {
        UserDefaults.standard.dictionary(forKey: Self.sharesKey)?[screen.localizedName] as? Double ?? Self.share
    }

    // MARK: Keys

    /// The menu commands the sheet answers itself, since the menu bar is the app in front's while it shows: Close, the
    /// zoom, and the edits the terminal takes. Find's keys reach the terminal on their own.
    fileprivate func performKeyEquivalent(_ event: NSEvent, in sheet: NSWindow) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let key = event.charactersIgnoringModifiers?.lowercased(),
              // ⌘+ is ⇧⌘= on most keyboards, and every other shortcut here is ⌘ alone.
              modifiers == .command || modifiers == [.command, .shift] && key == "+" else { return false }
        let edit: Selector? = switch key {
        case "c": #selector(NSText.copy(_:))
        case "v": #selector(NSText.paste(_:))
        case "a": #selector(NSResponder.selectAll(_:))
        default: nil
        }
        if let edit { return sheet.firstResponder?.tryToPerform(edit, with: nil) ?? false }
        switch key {
        case "w": dismiss()
        case "=", "+": zoom(by: 1)
        case "-": zoom(by: -1)
        case "0": zoom(by: nil)
        default: return false
        }
        return true
    }

    /// Zooms the terminal in or out by `step` points, or back to the Settings size without one.
    private func zoom(by step: Double?) {
        guard let split = workspace.quick else { return }
        let settings = TerminalSettings()
        split.zoom = step.map { settings.zoom(split.zoom, steppedBy: $0) } ?? 0
        workspace.save()
    }

    // MARK: Links

    /// Opens a web link the terminal printed in a web tab of the window used last, and brings Thrush forward, unless
    /// it goes to the default browser.
    fileprivate func open(_ url: URL) -> OpenURLAction.Result {
        let inBrowser = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        guard !inBrowser, ["http", "https"].contains(url.scheme?.lowercased()) else { return .systemAction }
        let window = workspace.front ?? workspace.windows.last
        NSApp.activate()
        workspace.open(Location(url), in: window)
        if let window { workspace.show(window) }
        return .handled
    }

    // MARK: Settings and the menu bar item

    /// Records the next key typed in `window` with a modifier as the hotkey. Esc stops recording, and Delete clears the
    /// hotkey. Every other key typed in the window goes to the recording until it stops.
    func recordHotkey(in window: NSWindow?) {
        guard let window, recorder == nil else { return }
        isRecordingHotkey = true
        recorder = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard event.window === window else { return event }
            MainActor.assumeIsolated { self?.record(event) }
            return nil
        }
    }

    func stopRecordingHotkey() {
        guard let recorder else { return }
        NSEvent.removeMonitor(recorder)
        self.recorder = nil
        isRecordingHotkey = false
    }

    private func record(_ key: NSEvent) {
        let defaults = UserDefaults.standard
        switch Int(key.keyCode) {
        case kVK_Escape: break
        case kVK_Delete, kVK_ForwardDelete: defaults.removeObject(forKey: Self.hotkeyKey)
        default:
            guard let hotkey = Hotkey(key) else { return NSSound.beep() }
            defaults.set(hotkey.rawValue, forKey: Self.hotkeyKey)
        }
        stopRecordingHotkey()
    }

    private func applySettings() {
        let defaults = UserDefaults.standard
        let hotkey = isRecordingHotkey ? nil : defaults.string(forKey: Self.hotkeyKey).flatMap(Hotkey.init(rawValue:))
        if hotkey != self.hotkey {
            self.hotkey = hotkey
            Hotkey.listen(for: hotkey) { [weak self] in self?.toggle() }
        }
        let showsItem = defaults.object(forKey: Self.menuBarItemKey) as? Bool ?? true
        if showsItem, item == nil {
            item = makeItem()
        } else if !showsItem, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    /// Thrush's mark in the menu bar. A click summons the sheet, and a Control-click or right-click offers Settings
    /// and Quit.
    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(named: "MenuBarItem") ?? NSImage(systemSymbolName: "apple.terminal",
                                                                 accessibilityDescription: nil)
            image?.isTemplate = true
            button.image = image
            button.setAccessibilityLabel("Quick Terminal")
            button.toolTip = "Quick Terminal"
            button.target = self
            button.action = #selector(click)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        return item
    }

    @objc private func click(_ button: NSStatusBarButton) {
        guard let event = NSApp.currentEvent, event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        else { return toggle() }
        let menu = NSMenu()
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Thrush", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        // The item shows a menu it holds in place of its action.
        item?.menu = menu
        button.performClick(nil)
        item?.menu = nil
    }

    /// Brings Thrush forward with Settings open, as the app menu's Settings does.
    @objc private func openSettings() {
        NSApp.activate()
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else { return }
        menu.performActionForItem(at: index)
    }
}

/// The sheet: a window with no title bar or buttons that takes the keyboard without bringing Thrush forward, on every
/// Space and over full-screen apps, below the menu bar. It's a window's frame, so it has a window's corners, rim and
/// shadow, and the window server clips the terminal to them.
private final class Sheet: NSPanel {
    init(content: SheetContent, frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(frame, display: false)
        title = "Quick Terminal"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        // It stays where it is when Thrush hides, since it shows over other apps.
        canHide = false
        isOpaque = false
        backgroundColor = .clear
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        let hosting = HostingView(rootView: content)
        hosting.sizingOptions = []
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The sheet slides in from under the menu bar, where AppKit would otherwise keep a window from going.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Close in the menu bar, while Thrush is in front, sends the sheet away.
    override func performClose(_ sender: Any?) {
        QuickTerminal.shared.dismiss()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        QuickTerminal.shared.performKeyEquivalent(event, in: self) || super.performKeyEquivalent(with: event)
    }

    /// The sheet's view, whose grid starts at its top. The hidden title bar keeps a safe area there, which it gives
    /// back.
    private final class HostingView: NSHostingView<SheetContent> {
        /// VoiceOver finds the terminal in the sheet itself, not in a nameless group that spans it.
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            let top = additionalSafeAreaInsets.top - safeAreaInsets.top
            if additionalSafeAreaInsets.top != top { additionalSafeAreaInsets.top = top }
            super.layout()
        }
    }
}

/// The sheet's terminal on the window's material, drawn as every terminal in the app is, over a bottom edge that
/// resizes the sheet.
private struct SheetContent: View {
    let workspace: Workspace
    private var settings = TerminalSettings()

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            WindowMaterial()
            if let split = workspace.quick, case .terminal(let client) = split.content {
                TerminalView(client, isActive: !QuickTerminal.shared.isAway, settings: settings, zoom: split.zoom) {
                    QuickTerminal.shared.sheet
                }
                    .id(split.id)
                    .environment(\.openURL, OpenURLAction { QuickTerminal.shared.open($0) })
                    .onChange(of: split.hasEnded, initial: true) { _, ended in
                        if ended { QuickTerminal.shared.ended(split) }
                    }
            }
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: 6)
                .contentShape(Rectangle())
                .pointerStyle(.frameResize(position: .bottom))
                // The sheet grows under the pointer as it drags, so the drag reads where each of its events
                // happened on the screens. A busy app can handle the press after the pointer has moved on, and the
                // edge would trail the pointer for the rest of the drag.
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in QuickTerminal.shared.resize(to: pointer, ended: false) }
                    .onEnded { _ in QuickTerminal.shared.resize(to: pointer, ended: true) })
        }
        .ignoresSafeArea()
    }

    /// How far down the screens the event the drag is handling happened.
    private var pointer: CGFloat {
        NSApp.currentEvent?.cgEvent?.location.y ?? (NSScreen.screens.first?.frame.maxY ?? 0) - NSEvent.mouseLocation.y
    }
}
