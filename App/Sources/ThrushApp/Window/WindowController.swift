import AppKit
import SwiftUI

/// The AppKit window that shows one of the workspace's windows. It keeps the window's frame for the next launch,
/// tells the workspace when the window comes to the front or a person closes it, and moves the keyboard between
/// splits.
///
/// Each split marks its place with a ``Marker``. Focusing a split gives the keyboard straight to the split's own view,
/// its terminal or web page, wherever the splits around it are moving. The focus follows the keyboard back to the split
/// whose view is on top where the keyboard is, so a click, a drop, a shortcut and a reopen all leave the keyboard in the
/// split the tab focuses.
@MainActor package final class WindowController: NSWindowController, NSWindowDelegate {
    let model: Window
    /// Where the strip's tabs are and where they're going.
    package let strip: StripMotion
    /// The command palette over the window.
    package private(set) lazy var palette = Palette(controller: self)
    /// Where each tab's splits are and where they're going.
    private var motions: [UUID: SplitsMotion] = [:]
    /// When the app last took a key, click or scroll, in seconds of the system's uptime, which work that can wait keeps
    /// clear of.
    private(set) static var lastInput: TimeInterval = 0
    /// What a drag that started in the window holds, which Esc puts back instead of reaching the terminal. It stays
    /// until the drag ends, so the rest of a drag Esc ended does nothing.
    var move: Move?
    private var markers: [UUID: Weak] = [:]
    private var monitor: Any?
    private var pendingFocus: UUID?
    private var focusing: Task<Void, Never>?
    /// Keys typed while the keyboard is on its way to a split, which reach it once it takes the keyboard.
    private var heldKeys: [NSEvent] = []
    private var firstResponder: NSKeyValueObservation?

    private struct Weak { weak var view: NSView? }

    /// Where a tab's splits are and where they're going, made when its view first asks.
    package func motion(of tab: Tab) -> SplitsMotion {
        if let motion = motions[tab.id] { return motion }
        let motion = SplitsMotion()
        motions[tab.id] = motion
        return motion
    }

    /// Lets a tab's motion go once the tab has left the window, closed or moved to another, so a tab that comes back
    /// starts from where its splits are then.
    func release(motionOf tab: Tab) {
        if !model.tabs.contains(where: { $0 === tab }) { motions[tab.id] = nil }
    }

    /// The name the window's frame is saved under.
    static func frameName(_ id: UUID) -> String { "Window \(id)" }

    init(window model: Window, frame: CGRect? = nil) {
        self.model = model
        strip = StripMotion(window: model)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        // The strip draws the window's whole titlebar, and an empty toolbar seats the window buttons in its row.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "Strip")
        window.toolbarStyle = .unified
        window.isOpaque = false
        window.backgroundColor = .clear
        window.minSize = CGSize(width: 420, height: 200)
        super.init(window: window)
        // The window opens with the keyboard on its way to the selected tab's focus, whichever terminal mounts first.
        pendingFocus = model.selectedTab.focus
        firstResponder = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.followKeyboard(onClick: NSApp.currentEvent?.type == .leftMouseDown) }
        }
        let hosting = HostingView(rootView: WindowContent(window: model, controller: self))
        hosting.sceneBridgingOptions = [.title]
        hosting.sizingOptions = []
        window.contentView = ContentView(hosting, palette: PaletteHost(palette))
        window.delegate = self
        palette.attach(to: window.contentView)
        let name = Self.frameName(model.id)
        if let frame {
            window.setFrame(Self.onScreen(frame), display: false)
        } else if !window.setFrameUsingName(name) {
            place(window)
        }
        window.setFrameAutosaveName(name)
        let input: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching: input) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                Self.lastInput = event.timestamp
                guard let self, event.window === self.window, event.type == .keyDown else { return false }
                // 53 is Esc.
                if event.keyCode == 53, let move = self.move, !move.isDone {
                    move.cancel()
                    return true
                }
                return self.holds(event) || Self.increasesFontSize(event)
            }
            return handled ? nil : event
        }
    }

    /// Takes ⌘= as ⌘+, which shares its key, so the font grows without Shift as in Safari and Terminal.
    private static func increasesFontSize(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers == "=",
              let plus = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow,
                                          modifierFlags: event.modifierFlags.union(.shift), timestamp: event.timestamp,
                                          windowNumber: event.windowNumber, context: nil, characters: "+",
                                          charactersIgnoringModifiers: "+", isARepeat: event.isARepeat,
                                          keyCode: event.keyCode)
        else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: plus) == true
    }

    required init?(coder: NSCoder) { nil }

    /// Puts a new window a step down and across from the one in front, or in the middle of the screen.
    private func place(_ window: NSWindow) {
        guard let front = NSApp.mainWindow, front !== window else { return window.center() }
        window.setFrame(front.frame, display: false)
        window.setFrameTopLeftPoint(front.cascadeTopLeft(from: CGPoint(x: front.frame.minX, y: front.frame.maxY)))
    }

    /// Moves a frame inside the visible part of the screen its top leading corner is on.
    static func onScreen(_ frame: CGRect) -> CGRect {
        let corner = CGPoint(x: frame.minX, y: frame.maxY)
        guard let visible = (NSScreen.screens.first { $0.frame.contains(corner) } ?? NSScreen.main)?.visibleFrame
        else { return frame }
        var frame = frame
        frame.size = CGSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        frame.origin = CGPoint(x: min(max(frame.minX, visible.minX), visible.maxX - frame.width),
                               y: min(max(frame.minY, visible.minY), visible.maxY - frame.height))
        return frame
    }

    package func windowDidBecomeMain(_ notification: Notification) {
        Workspace.shared.front = model
    }

    // In full screen the strip takes the top of the screen, where the empty toolbar would draw its band over it.
    package func windowWillEnterFullScreen(_ notification: Notification) {
        window?.toolbar?.isVisible = false
    }

    package func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        window.toolbar?.isVisible = true
    }

    package func windowWillExitFullScreen(_ notification: Notification) {
        window?.toolbar?.isVisible = true
    }

    /// A click in another window closes the palette as a click outside it does, so a theme it previews doesn't outlast
    /// it, and closes New Tab's list and Settings.
    package func windowDidResignKey(_ notification: Notification) {
        palette.cancel()
        closeNewTabList(refocus: true)
        closeSettings(refocus: true)
    }

    package func windowWillClose(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        firstResponder = nil
        focusing?.cancel()
        heldKeys = []
        palette.cancel()
        palette.attach(to: nil)
        closeSettings(refocus: false)
        Workspace.shared.windowWillClose(model)
        // ⇧⌘T makes a new window under the same name, which only one window can hold at a time.
        window?.setFrameAutosaveName("")
        // The window's views hold its controller, so they go with it.
        window?.contentView = nil
    }

    // MARK: Focus

    /// Gives the keyboard to a split once its views are in the window, which SwiftUI places after this update, so the
    /// keyboard waits up to a second for them. A split that holds the keyboard already keeps it where it is, in its find
    /// field say. The keys typed on the way reach the split once it takes the keyboard, or nowhere.
    func focus(_ split: UUID) {
        if pendingFocus != split { heldKeys = [] }
        pendingFocus = split
        focusing?.cancel()
        focusing = Task { @MainActor in
            await Task.yield()
            let deadline = ContinuousClock.now + .seconds(1)
            while pendingFocus == split, !Task.isCancelled {
                if takeKeyboard(split) {
                    pendingFocus = nil
                    releaseKeys()
                    palette.prepare()
                } else if ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(16))
                } else {
                    pendingFocus = nil
                    heldKeys = []
                }
            }
        }
    }

    /// Gives the keyboard to a split's own view now, if it's in the window, and returns whether the split has it.
    @discardableResult func takeKeyboard(_ split: UUID) -> Bool {
        if hasKeyboard(split) { return true }
        guard let view = keyboardView(of: split) else { return false }
        return window?.makeFirstResponder(view) == true
    }

    /// The view that takes a split's keyboard, its terminal or web page: the largest view that takes the keyboard in
    /// the split's frame, of those nearest the split's marker. Each tab keeps its views in a container of its own, so a
    /// hidden tab's split in the same place never answers, and a closing split's view lies outside the frames of the
    /// splits taking its space until they've grown over it.
    private func keyboardView(of split: UUID) -> NSView? {
        guard let marker = markers[split]?.view, marker.window === window,
              let content = window?.contentView as? ContentView else { return nil }
        let frame = marker.convert(marker.bounds, to: nil).insetBy(dx: -1, dy: -1)
        func keyboards(in view: NSView) -> [NSView] {
            guard !view.isHidden else { return [] }
            let fits = view.acceptsFirstResponder && frame.contains(view.convert(view.bounds, to: nil))
            return (fits ? [view] : []) + view.subviews.flatMap(keyboards)
        }
        func area(_ view: NSView) -> CGFloat { view.bounds.width * view.bounds.height }
        var container = marker.superview
        while let view = container, view !== content, view !== content.hosting {
            if let largest = keyboards(in: view).max(by: { area($0) < area($1) }) { return largest }
            container = view.superview
        }
        return nil
    }

    /// Whether the keyboard is in a split, which a new terminal can take for itself as it lands.
    private func hasKeyboard(_ split: UUID) -> Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return self.split(holding: view) == split
    }

    /// Stops moving the keyboard to a split and drops the keys typed for it, as the location field opens to take the
    /// keyboard itself.
    func cancelFocus() {
        pendingFocus = nil
        focusing?.cancel()
        heldKeys = []
    }

    /// Closes New Tab's list, and gives the keyboard back to the focused split unless something else is taking it.
    func closeNewTabList(refocus: Bool) {
        guard strip.showsNewTabList else { return }
        strip.showsNewTabList = false
        guard refocus else { return }
        // The list's view lets the keyboard go now, while it fades out, rather than when it leaves the window.
        window?.makeFirstResponder(nil)
        focus(model.selectedTab.focus)
    }

    /// Opens Settings, with its first row selected for ⌘,, or closes it. It closes the palette and New Tab's list,
    /// which hang in the same place.
    func toggleSettings(selectingFirst: Bool) {
        guard !strip.showsSettings else { return closeSettings(refocus: true) }
        palette.cancel()
        closeNewTabList(refocus: false)
        if model.isLocating { model.isLocating = false }
        strip.settingsSelectsFirst = selectingFirst
        strip.showsSettings = true
    }

    /// Closes Settings, and gives the keyboard back to the focused split unless something else is taking it.
    func closeSettings(refocus: Bool) {
        guard strip.showsSettings else { return }
        strip.showsSettings = false
        guard refocus else { return }
        window?.makeFirstResponder(nil)
        focus(model.selectedTab.focus)
    }

    /// Holds a key typed while the keyboard is on its way to a split, so what someone types right after ⌘T, ⌘D or
    /// Return in the location field reaches the new split, which SwiftUI hasn't placed yet, rather than the window or
    /// the split they left. The palette's field takes the keys typed right after ⇧⌘P the same way. Shortcuts go on to
    /// the menus.
    private func holds(_ key: NSEvent) -> Bool {
        guard !key.modifierFlags.contains(.command) else { return false }
        if palette.isOpen, !palette.hasKeyboard {
            heldKeys.append(key)
            return true
        }
        guard let split = pendingFocus else { return false }
        if heldKeys.isEmpty, hasKeyboard(split) { return false }
        heldKeys.append(key)
        return true
    }

    func releaseKeys() {
        let keys = heldKeys
        heldKeys = []
        for key in keys { NSApp.sendEvent(key) }
    }

    /// Focuses the split that took the keyboard, unless the keyboard is in the palette, New Tab's list or Settings,
    /// which float over the splits. While the keyboard is on its way to another split, only a click takes it elsewhere,
    /// since AppKit hands it on by itself as views come and go.
    func followKeyboard(onClick: Bool) {
        guard !palette.isOpen, !strip.showsNewTabList, !strip.showsSettings,
              let view = window?.firstResponder as? NSView, let split = split(holding: view)
        else { return }
        if let pending = pendingFocus, pending != split {
            guard onClick else { return }
            cancelFocus()
        }
        let tab = model.selectedTab
        if tab.focus != split { tab.focus = split }
    }

    /// The selected tab's split a view lies in, once the view is on top at its middle. Hidden tabs keep their views
    /// in the window, right where the selected tab's might be, and the splits around a new one can be moving over it.
    private func split(holding view: NSView) -> UUID? {
        guard view.window === window else { return nil }
        let frame = view.convert(view.bounds, to: nil)
        guard let top = responder(at: middle(belowStrip: frame)),
              top === view || top.isDescendant(of: view) || view.isDescendant(of: top) else { return nil }
        let tab = model.selectedTab
        return ([tab.focus] + tab.tree.splits).first { split in
            guard let marker = markers[split]?.view, marker.window === window else { return false }
            return marker.convert(marker.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(frame)
        }
    }

    /// The view that takes the keyboard at a point in the window.
    private func responder(at point: CGPoint?) -> NSView? {
        guard let point, let content = window?.contentView as? ContentView else { return nil }
        var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        while let candidate = view, !candidate.acceptsFirstResponder { view = candidate.superview }
        return view === content || view === content.hosting ? nil : view
    }

    /// The middle of the part of a frame in the window below the strip, which the window's top holds.
    private func middle(belowStrip frame: CGRect) -> CGPoint? {
        guard let content = window?.contentView else { return nil }
        let top = min(frame.maxY, content.frame.maxY - StripMotion.height)
        return top > frame.minY ? CGPoint(x: frame.midX, y: (frame.minY + top) / 2) : nil
    }

    fileprivate func mark(_ split: UUID, with view: NSView) {
        markers = markers.filter { $0.value.view != nil }
        markers[split] = Weak(view: view)
        if pendingFocus == split { focus(split) }
    }

    /// The window's content, which holds its SwiftUI view and keeps the system from moving the window. The empty
    /// toolbar's band reaches 14 points below the strip, over the splits' handles and the terminals' top rows, and the
    /// window server moves the window from a press anywhere in it that no view claims. AppKit only counts a view that
    /// takes the keyboard and overrides `mouseDown(with:)`, and SwiftUI leaves the band unclaimed when a view spans the
    /// window's top. So this view claims the whole window and passes every press through, and only the strip's empty
    /// row moves the window, on its own. The palette floats over it all in a SwiftUI view of its own, so what it
    /// changes as someone types never lays out the window's splits.
    private final class ContentView: NSView {
        let hosting: HostingView
        let palette: PaletteHost

        init(_ hosting: HostingView, palette: PaletteHost) {
            self.hosting = hosting
            self.palette = palette
            super.init(frame: .zero)
            hosting.autoresizingMask = [.width, .height]
            addSubview(hosting)
            addSubview(palette)
        }

        required init?(coder: NSCoder) { nil }

        override func resizeSubviews(withOldSize oldSize: NSSize) {
            super.resizeSubviews(withOldSize: oldSize)
            palette.palette.fit()
        }

        /// Flipped like the SwiftUI view, so a point means the same in both.
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {}
        override func hitTest(_ point: NSPoint) -> NSView? {
            let view = super.hitTest(point)
            return view === self ? nil : view
        }
    }

    /// The window's SwiftUI view, which takes every press itself.
    private final class HostingView: NSHostingView<WindowContent> {
        /// VoiceOver finds the strip and the splits in the window itself, not in a nameless group that spans it.
        override func isAccessibilityElement() -> Bool { false }

        /// SwiftUI answers a hit test over a tab's splits with the window once there are two, so VoiceOver and the UI
        /// tests would find nothing there. The view a click reaches answers instead, or else the element whose frame
        /// holds the point, as a divider's middle does.
        override func accessibilityHitTest(_ point: NSPoint) -> Any? {
            let element = super.accessibilityHitTest(point)
            guard element as AnyObject === window, let window else { return element }
            let local = convert(window.convertPoint(fromScreen: point), from: nil)
            let view = subviews.reversed().lazy.compactMap { $0.hitTest(local) }.first
            if let found = view?.accessibilityHitTest(point), found as AnyObject !== window { return found }
            return accessibilityChildren()?.last {
                ($0 as? NSAccessibilityElementProtocol)?.accessibilityFrame().contains(point) == true
            } ?? element
        }

        /// The strip places its tabs for a new width before SwiftUI lays the window out for it, so a resize lays the
        /// strip out once.
        override func setFrameSize(_ size: NSSize) {
            rootView.controller.strip.sync(width: size.width)
            super.setFrameSize(size)
        }

        /// Keeps the terminals' grids right under the strip, whatever the toolbar keeps. In a window the empty toolbar
        /// seats the window buttons in the strip's 52 points and keeps from 38 to 66 points by the version of macOS, so
        /// the inset can be negative, and in full screen there's no toolbar.
        override func layout() {
            let top = StripMotion.height - (safeAreaInsets.top - additionalSafeAreaInsets.top)
            if additionalSafeAreaInsets.top != top { additionalSafeAreaInsets.top = top }
            super.layout()
        }
    }

    /// The palette's SwiftUI view over the window, which takes the pointer only while the palette is open.
    private final class PaletteHost: NSHostingView<PaletteView> {
        let palette: Palette

        init(_ palette: Palette) {
            self.palette = palette
            super.init(rootView: PaletteView(palette: palette))
            sizingOptions = []
            palette.host = self
        }

        required init(rootView: PaletteView) { fatalError() }
        required init?(coder: NSCoder) { nil }

        /// VoiceOver finds the open palette in the window itself, not in a nameless group that spans it.
        override func isAccessibilityElement() -> Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            palette.isOpen ? super.hitTest(point) : nil
        }
    }

    /// A view behind a split that marks where it is in the window.
    struct Marker: NSViewRepresentable {
        let controller: WindowController
        let split: UUID

        func makeNSView(context: Context) -> NSView { Probe(controller: controller, split: split) }
        func updateNSView(_ view: NSView, context: Context) {}

        private final class Probe: NSView {
            let controller: WindowController
            let split: UUID
            init(controller: WindowController, split: UUID) {
                self.controller = controller
                self.split = split
                super.init(frame: .zero)
            }
            required init?(coder: NSCoder) { nil }
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if window != nil { controller.mark(split, with: self) }
            }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
    }
}

