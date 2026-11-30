import SwiftUI
import ThrushCore

#if os(macOS)
import AppKit
typealias PlatformView = NSView
#else
import UIKit
typealias PlatformView = UIView
#endif

/// The terminal view's canvas. Its background reaches under every bar and safe area, while it keeps the
/// Metal view's grid inside the window's safe area. On iPhone the grid runs on into the home indicator's
/// strip, and the keyboard covers its bottom as an inset without changing its size.
@MainActor final class CanvasView: PlatformView {
    let terminal: TerminalMetalView
    var onVisibility: (() -> Void)?
    #if os(macOS)
    private weak var closingWindow: NSWindow?
    #else
    // Clips the terminal at the padding, inside the safe area at the sides and top, so rows that a scroll or the
    // lift moves past the padding are cut there.
    private let clip = UIView()
    private var clipTop: NSLayoutConstraint!
    private var gridConstraints: [NSLayoutConstraint] = []
    private var holdConstraints: [NSLayoutConstraint] = []
    private var held: (cursor: Int, rows: Int, history: Int, offset: Int)?
    /// Where the terminal rests: inside the safe area at the sides and top, and down to the canvas's bottom, so
    /// lines run on into the home indicator's strip. The keyboard covers its bottom and never changes it.
    var viewportSize: CGSize {
        let safe = safeAreaLayoutGuide.layoutFrame
        return CGSize(width: safe.width, height: max(0, bounds.maxY - safe.minY))
    }

    private var sceneState: UIScene.ActivationState?
    private var visibilityObservations: [NSKeyValueObservation] = []
    #endif

    #if os(iOS)
    /// The scheme that keeps a navigation bar over the canvas readable, or nil when none overlaps it.
    private(set) var barScheme: ColorScheme?
    /// The scheme that keeps the status bar readable over the canvas, or nil while the canvas doesn't run
    /// along the window's top edge, so whatever the host shows there keeps its own.
    private(set) var statusBarScheme: ColorScheme?
    var onBarSchemeChange: (() -> Void)?
    #else
    /// The title bar of the full-size window toolbar the canvas runs under, which takes the canvas's appearance
    /// while it's opposite the window's, as a navigation bar takes its scheme on iPhone.
    private weak var titlebar: NSView?
    /// Whether everything in the title bar over the canvas took the appearance the canvas last asked for.
    private var titlebarFollows: (dark: Bool, follows: Bool)?
    /// The pending check that the title bar followed, which tests await rather than guess when it runs.
    private(set) var titlebarCheck: Task<Void, Never>?
    /// The canvas that set each title bar's appearance, so a canvas leaving it clears only its own.
    private static let titlebarOwners = NSMapTable<NSView, CanvasView>.weakToWeakObjects()
    var titlebarAppearance: NSAppearance.Name? { window.flatMap(Self.titlebar(of:))?.appearance?.name }
    /// Keeps the title readable where the title bar can't follow the canvas, by stopping the canvas beneath it.
    private let toolbarCover = PlatformView()
    var toolbarCoverColor: CGColor? { toolbarCover.isHidden ? nil : toolbarCover.layer?.backgroundColor }
    #endif

    init(terminal: TerminalMetalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        toolbarCover.wantsLayer = true
        toolbarCover.isHidden = true
        addSubview(terminal)
        terminal.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
        ])
        addSubview(toolbarCover)
        toolbarCover.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            toolbarCover.topAnchor.constraint(equalTo: topAnchor),
            toolbarCover.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            toolbarCover.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            toolbarCover.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
        ])
        #else
        // The history scroll view, Latest and the selection handles belong to the canvas, so the lift never moves
        // what a finger drags. The terminal rises inside the clip.
        let history = terminal.historyScrollView
        addSubview(clip)
        clip.clipsToBounds = true
        clip.addSubview(terminal)
        addSubview(history)
        for view in [clip, terminal, history] { view.translatesAutoresizingMaskIntoConstraints = false }
        clipTop = clip.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor)
        gridConstraints = [
            terminal.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        NSLayoutConstraint.activate(gridConstraints + [
            clipTop,
            clip.bottomAnchor.constraint(equalTo: bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            terminal.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            history.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            history.bottomAnchor.constraint(equalTo: bottomAnchor),
            history.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            history.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
        // The guide ends at the canvas's bottom while the keyboard is down, so the inset is then zero.
        keyboardLayoutGuide.usesBottomSafeArea = false
        history.placeLatest(above: keyboardLayoutGuide)
        #endif
        terminal.onBackgroundChange = { [weak self] in self?.updateBacking() }

        let center = NotificationCenter.default
        #if os(macOS)
        let notifications = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                             NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                             NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                             NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification]
        #else
        let notifications = [UIScene.didActivateNotification, UIScene.willDeactivateNotification,
                             UIScene.willEnterForegroundNotification, UIScene.didEnterBackgroundNotification,
                             UIScene.didDisconnectNotification]
        #endif
        for name in notifications {
            center.addObserver(self, selector: #selector(lifecycleChanged(_:)), name: name, object: nil)
        }
        updateBacking()
    }

    required init?(coder: NSCoder) { nil }

    var isShellPresented: Bool {
        #if os(macOS)
        guard let window else { return false }
        return window !== closingWindow && !isHiddenOrHasHiddenAncestor
        #else
        guard let window else { return false }
        let state = sceneState ?? window.windowScene?.activationState
        guard state == .foregroundActive || state == .foregroundInactive else { return false }
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha == 0 { return false }
            ancestor = view.superview
        }
        return true
        #endif
    }

    var isDrawingVisible: Bool {
        guard isShellPresented, let window else { return false }
        #if os(macOS)
        return !NSApp.isHidden && window.isVisible && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
        #else
        return (sceneState ?? window.windowScene?.activationState) == .foregroundActive
        #endif
    }

    /// Whether keystrokes reach the terminal: its input is first responder in the key window of the
    /// active app on Mac, or in the active foreground scene on iPhone.
    var hasKeyboardFocus: Bool {
        guard isShellPresented, terminal.hasInputFocus, let window else { return false }
        #if os(macOS)
        return NSApp.isActive && window.isKeyWindow
        #else
        return (sceneState ?? window.windowScene?.activationState) == .foregroundActive
        #endif
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        closingWindow = nil
        onVisibility?()
        updateBar()
    }
    override func viewDidHide() { super.viewDidHide(); onVisibility?(); updateBar() }
    override func viewDidUnhide() { super.viewDidUnhide(); onVisibility?(); updateBar() }
    override func layout() { super.layout(); updateBar() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBar() }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        sceneState = nil
        observeVisibility()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        observeVisibility()
    }

    private func observeVisibility() {
        visibilityObservations.removeAll()
        if window != nil {
            // UIKit sends no didMoveToWindow when a mounted ancestor is hidden.
            var ancestor: UIView? = self
            while let view = ancestor {
                visibilityObservations.append(view.observe(\.isHidden) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.onVisibility?() }
                })
                visibilityObservations.append(view.observe(\.alpha) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.onVisibility?() }
                })
                ancestor = view.superview
            }
        }
        onVisibility?()
    }

    // Keeps the drawable at its native height while a turn changes the canvas around it, until the terminal
    // draws the new grid.
    func beginHold() {
        guard holdConstraints.isEmpty else { return }
        terminal.holdsGridGeometry = true
        let top = terminal.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor)
        holdConstraints = [terminal.heightAnchor.constraint(equalToConstant: terminal.bounds.height), top]
        if let snapshot = terminal.snapshot {
            let offset = terminal.historyOffset
            held = (snapshot.cursorRow - offset, snapshot.size.rows, snapshot.currentShellHistoryCount, offset)
        }
        NSLayoutConstraint.deactivate(gridConstraints)
        NSLayoutConstraint.activate(holdConstraints)
    }

    func endHold() {
        guard !holdConstraints.isEmpty else { return }
        NSLayoutConstraint.deactivate(holdConstraints)
        holdConstraints.removeAll()
        held = nil
        NSLayoutConstraint.activate(gridConstraints)
        layoutIfNeeded()
        terminal.holdsGridGeometry = false
    }

    override func layoutSubviews() {
        if let metrics = terminal.metrics { clipTop.constant = CGFloat(metrics.y(0)) / metrics.scale }
        super.layoutSubviews()
        layoutViewport()
        updateBar()
    }

    /// Gives the terminal the canvas's height, the keyboard's inset, which covers the canvas's bottom up to the
    /// keyboard's top, and the rows a turn lowers the held grid. Reading the guide never causes a layout.
    func layoutViewport() {
        let guide = keyboardLayoutGuide.layoutFrame
        let inset = max(0, bounds.maxY - guide.maxY + terminal.phoneInput.keyboardHeight(fromGuide: guide.height))
        terminal.layoutViewport(height: viewportSize.height, inset: inset, loweredRows: alignHeldGrid())
    }

    // A taller grid pulls history back above a cursor on the bottom row, as the program's resized grid will, so
    // the terminal draws those rows above the held grid and the prompt doesn't jump when the program answers.
    // A reader keeps the top row while enough rows remain below it. The viewport lowers the held grid with the
    // lift, so the keyboard covers the grid where it shows.
    private func alignHeldGrid() -> Int {
        guard let held, let metrics = terminal.metrics else { return 0 }
        let rows = metrics.size(in: viewportSize).rows
        let pulled = rows > held.rows && held.cursor == held.rows - 1 ? min(held.history, rows - held.rows) : 0
        let lowered = max(0, pulled - held.offset)
        terminal.heldRowsAround = max(terminal.heldRowsAround, lowered, rows - held.rows - lowered)
        return lowered
    }

    // During willDeactivate / willEnterForeground the scene can still report the old state.
    func sceneLifecycleChanged(_ name: Notification.Name) {
        switch name {
        case UIScene.didActivateNotification: sceneState = .foregroundActive
        case UIScene.willDeactivateNotification, UIScene.willEnterForegroundNotification: sceneState = .foregroundInactive
        case UIScene.didEnterBackgroundNotification: sceneState = .background
        case UIScene.didDisconnectNotification: sceneState = .unattached
        default: return
        }
        onVisibility?()
    }
    #endif

    @objc private func lifecycleChanged(_ notification: Notification) {
        #if os(macOS)
        if let affected = notification.object as? NSWindow {
            guard affected === window else { return }
            if notification.name == NSWindow.willCloseNotification { closingWindow = affected }
            if notification.name == NSWindow.didBecomeKeyNotification { closingWindow = nil }
        }
        onVisibility?()
        #else
        guard let scene = notification.object as? UIScene, scene === window?.windowScene else { return }
        sceneLifecycleChanged(notification.name)
        #endif
    }

    /// The area outside the grid follows the program. An overlapping Mac toolbar may need the app's theme.
    private func updateBacking() {
        let background = terminal.color(.background).cgColor
        #if os(macOS)
        layer?.backgroundColor = background
        #else
        backgroundColor = UIColor(cgColor: background)
        #endif
        updateBar()
    }

    /// A bar over the canvas takes the scheme of the background the canvas draws, so its title stays readable.
    private func updateBar() {
        let dark = terminal.color(.background).isDark
        #if os(macOS)
        updateTitlebar(dark: dark)
        #else
        let scheme: ColorScheme = dark ? .dark : .light
        let bar = safeAreaInsets.top > 0 ? scheme : nil
        let statusBar = spansWindowTop ? scheme : nil
        guard bar != barScheme || statusBar != statusBarScheme else { return }
        (barScheme, statusBarScheme) = (bar, statusBar)
        onBarSchemeChange?()
        #endif
    }

    #if os(iOS)
    /// Whether the canvas runs along the window's whole top edge, where the status bar draws.
    private var spansWindowTop: Bool {
        guard let window else { return false }
        let frame = convert(bounds, to: window)
        return frame.minY <= 0.5 && frame.minX <= 0.5 && frame.maxX >= window.bounds.maxX - 0.5
    }
    #endif

    #if os(macOS)
    private func updateTitlebar(dark: Bool) {
        let window = isShellPresented && safeAreaInsets.top > 0 ? self.window : nil
        let next = window.flatMap(Self.titlebar(of:))
        if titlebar !== next {
            if let titlebar { release(titlebar) }
            (titlebar, titlebarFollows) = (next, nil)
        }
        guard let window, dark != window.effectiveAppearance.isDark else {
            if let next { release(next) }
            titlebarFollows = nil
            toolbarCover.isHidden = true
            return
        }
        if titlebarFollows?.dark != dark { titlebarFollows = (dark, true) }
        if let next, titlebarFollows?.follows == true, canvasSpan(under: next) != nil {
            let name: NSAppearance.Name = dark ? .darkAqua : .aqua
            if next.appearance?.name != name { next.appearance = NSAppearance(named: name) }
            Self.titlebarOwners.setObject(self, forKey: next)
            toolbarCover.isHidden = true
            checkTitlebar()
        } else {
            if let next { release(next) }
            // The theme's background where it suits the window's title, or else the window's.
            let theme = terminal.resolvedTheme.palette.background
            var cover = theme.cgColor
            if theme.isDark == dark {
                window.effectiveAppearance.performAsCurrentDrawingAppearance { cover = NSColor.windowBackgroundColor.cgColor }
            }
            toolbarCover.layer?.backgroundColor = cover
            toolbarCover.isHidden = false
        }
    }

    /// Checks a moment later, once AppKit has settled the title bar, that the canvas's appearance landed only over
    /// the canvas. A split view's visible toolbar background keeps its items on the window's appearance, and some
    /// split views let a sidebar's buttons follow the bar, so then the canvas stops beneath the bar instead.
    private func checkTitlebar() {
        guard titlebarCheck == nil else { return }
        titlebarCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self else { return }
            titlebarCheck = nil
            guard let titlebar, let window, Self.titlebarOwners.object(forKey: titlebar) === self,
                  let asked = titlebarFollows, let span = canvasSpan(under: titlebar) else { return }
            titlebar.layoutSubtreeIfNeeded()
            guard !Self.follows(titlebar, of: window, over: span, isDark: asked.dark) else { return }
            titlebarFollows?.follows = false
            updateBar()
        }
    }

    private func release(_ titlebar: NSView) {
        guard Self.titlebarOwners.object(forKey: titlebar) === self else { return }
        if titlebar.appearance != nil { titlebar.appearance = nil }
        Self.titlebarOwners.removeObject(forKey: titlebar)
    }

    /// The window span where the canvas shows through the title bar, beside any sidebar floating over the canvas,
    /// or nil when the canvas doesn't span the bar, so flipping it would also flip chrome over other content.
    private func canvasSpan(under titlebar: NSView) -> ClosedRange<CGFloat>? {
        let canvas = convert(bounds, to: nil), bar = titlebar.convert(titlebar.bounds, to: nil)
        guard canvas.minX <= bar.minX + 0.5, canvas.maxX >= bar.maxX - 0.5 else { return nil }
        let start = canvas.minX + safeAreaInsets.left
        return start...max(start, canvas.maxX - safeAreaInsets.right)
    }

    /// Whether everything in the bar over the canvas took its appearance, while the window buttons and toolbar items
    /// beside it, over a sidebar, kept the window's.
    private static func follows(_ titlebar: NSView, of window: NSWindow, over span: ClosedRange<CGFloat>, isDark dark: Bool) -> Bool {
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let beside = buttons.compactMap { window.standardWindowButton($0) as NSView? } + (window.toolbar?.items.compactMap(\.view) ?? [])
        return everything(in: titlebar, over: span, isDark: dark) && beside.allSatisfy { view in
            let frame = view.convert(view.bounds, to: nil)
            let over = frame.maxX > span.lowerBound && frame.minX < span.upperBound
            return over || view.isHiddenOrHasHiddenAncestor || view.effectiveAppearance.isDark == window.effectiveAppearance.isDark
        }
    }

    private static func everything(in view: NSView, over span: ClosedRange<CGFloat>, isDark dark: Bool) -> Bool {
        guard !view.isHidden else { return true }
        let frame = view.convert(view.bounds, to: nil)
        if span.contains(frame.minX), span.contains(frame.maxX), view.effectiveAppearance.isDark != dark { return false }
        return view.subviews.allSatisfy { everything(in: $0, over: span, isDark: dark) }
    }

    /// The window frame's child that holds the title, window buttons and toolbar: the one holding the close button,
    /// or else the one above the content layout rect.
    private static func titlebar(of window: NSWindow) -> NSView? {
        guard let frame = window.contentView?.superview else { return nil }
        var view = window.standardWindowButton(.closeButton) as NSView?
        while let child = view, let parent = child.superview, parent !== frame { view = parent }
        if let view, view.superview === frame { return view }
        let top = window.contentLayoutRect.maxY
        return frame.subviews.last { $0 !== window.contentView && $0.frame.minY >= top }
    }
    #endif

}

#if os(iOS)
extension TerminalMetalView {
    /// The canvas the terminal rests in, inside its clip.
    var canvas: CanvasView? { superview?.superview as? CanvasView }

    package var canvasGeometryInWindow: (frame: CGRect, safeArea: CGRect, firstCell: CGRect)? {
        guard let canvas, let window else { return nil }
        return (canvas.convert(canvas.bounds, to: window),
                canvas.convert(canvas.safeAreaLayoutGuide.layoutFrame, to: window),
                convert(cellRect(row: 0, column: 0), to: window))
    }
}
#endif
