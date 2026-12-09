import SwiftUI
import ThrushCore

#if os(macOS)
import AppKit
package typealias PlatformView = NSView
#else
import UIKit
package typealias PlatformView = UIView
#endif

/// The terminal view's canvas. Its background reaches under every bar and safe area, while it keeps the
/// Metal view's grid inside the window's safe area. On iPhone the grid runs on into the home indicator's
/// strip, and the keyboard covers its bottom as an inset, so the grid is the rows that fit above it.
@MainActor final class CanvasView: PlatformView {
    let metalView: TerminalMetalView
    var onVisibility: (() -> Void)?
    /// The background behind the grid and every bar, drawn opaque and shown at the background's opacity, so a
    /// change of opacity can fade.
    private let backing = PlatformView()
    /// The opacity the backing shows or fades to.
    private var opacity: CGFloat?
    /// Whether a change of opacity fades, while a theme changes in an animated transaction.
    private var fades = false
    /// A change of opacity fades over 0.15 s, eased in and out. It's Thrush's own rather than the transaction's
    /// animation, which SwiftUI would step on the main thread and no public API describes. So the render server runs
    /// it, and a busy main thread can't hold it partway.
    private static let fade = (duration: 0.15, curve: CAMediaTimingFunctionName.easeInEaseOut)
    #if os(iOS)
    // Clips the terminal at the padding, inside the safe area at the sides and top, so rows that a scroll or the
    // lift moves past the padding are cut there.
    private let clip = UIView()
    private var clipTop: NSLayoutConstraint!
    private var gridBottom: NSLayoutConstraint!
    private var heldHeight: NSLayoutConstraint!
    /// Where the terminal rests: inside the safe area at the sides and top, and down to the canvas's bottom, so
    /// lines run on into the home indicator's strip. The keyboard covers its bottom, and the grid is the rows that
    /// fit above it.
    var viewportSize: CGSize {
        let safe = safeAreaLayoutGuide.layoutFrame
        return CGSize(width: safe.width, height: max(0, bounds.maxY - safe.minY))
    }

    /// The scene of the last window the canvas joined, which it keeps hearing from outside a window, so a hidden
    /// view lets its client go as that scene enters the background.
    private weak var scene: UIWindowScene?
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
    /// The pending check that the title bar followed.
    private var titlebarCheck: Task<Void, Never>?
    /// The canvas that set each title bar's appearance, so a canvas leaving it clears only its own.
    private static let titlebarOwners = NSMapTable<NSView, CanvasView>.weakToWeakObjects()
    var titlebarAppearance: NSAppearance.Name? { window.flatMap(Self.titlebar(of:))?.appearance?.name }
    /// Keeps the title readable where the title bar can't follow the canvas, by stopping the canvas beneath it.
    private let toolbarCover = PlatformView()
    var toolbarCoverColor: CGColor? { toolbarCover.isHidden ? nil : toolbarCover.layer?.backgroundColor }
    /// The size the terminal keeps while it holds it, from its top-leading corner.
    private var heldSize: CGSize?
    /// Whether the terminal keeps its size, as a hidden view's does, so a window's resize lays out only the terminals
    /// a person sees. The hold starts once the terminal has a size. As it ends, the terminal takes the safe area at
    /// once, so the frame that shows it draws there. VoiceOver skips a held terminal, since SwiftUI hides a hidden
    /// view's elements from its own tree but not AppKit's.
    var holdsTerminalSize = false {
        didSet {
            metalView.macInput.holdsHistoryLayout = holdsTerminalSize
            metalView.macInput.setAccessibilityElement(!holdsTerminalSize)
            observeSafeArea()
            guard !holdsTerminalSize, heldSize != nil else { return }
            heldSize = nil
            metalView.frame = safeAreaRect
        }
    }
    /// Hears the safe area change, as when the canvas moves under a toolbar. AppKit lays out a view whose constraints
    /// use the safe area as it changes, but the canvas lays out by frames, which lets SwiftUI lay out its splits once a
    /// frame rather than twice. AppKit says the safe area may have changed once and then waits for a read, so the
    /// observer only lays the canvas out again, and the layout's read hears the next change. Reading it in the
    /// observer would hear every view that holds the canvas move in each frame of a window's resize. Only a canvas
    /// whose terminal takes the safe area hears it, and a canvas checks it once as its hold ends.
    private var safeArea: NSKeyValueObservation?
    #endif

    init(metalView: TerminalMetalView) {
        self.metalView = metalView
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        backing.wantsLayer = true
        toolbarCover.wantsLayer = true
        toolbarCover.isHidden = true
        addSubview(backing)
        addSubview(metalView)
        addSubview(toolbarCover)
        observeSafeArea()
        #else
        // The history scroll view, Latest and the selection handles belong to the canvas, so the lift never moves
        // what a finger drags. The terminal rises inside the clip.
        let history = metalView.historyScrollView
        addSubview(backing)
        addSubview(clip)
        clip.clipsToBounds = true
        clip.addSubview(metalView)
        addSubview(history)
        for view in [clip, metalView, history] { view.translatesAutoresizingMaskIntoConstraints = false }
        clipTop = clip.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor)
        gridBottom = metalView.bottomAnchor.constraint(equalTo: bottomAnchor)
        heldHeight = metalView.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            clipTop,
            gridBottom,
            metalView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            clip.bottomAnchor.constraint(equalTo: bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
            metalView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            history.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            history.bottomAnchor.constraint(equalTo: bottomAnchor),
            history.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            history.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
        // The guide ends at the canvas's bottom while the keyboard is down, so the inset is then zero.
        keyboardLayoutGuide.usesBottomSafeArea = false
        history.placeLatest(above: keyboardLayoutGuide)
        backing.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            backing.topAnchor.constraint(equalTo: topAnchor),
            backing.bottomAnchor.constraint(equalTo: bottomAnchor),
            backing.leadingAnchor.constraint(equalTo: leadingAnchor),
            backing.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        #endif
        metalView.onBackgroundChange = { [weak self] in self?.updateBacking() }
        #if os(macOS)
        metalView.onWindowOpenChange = { [weak self] in
            self?.onVisibility?()
            self?.updateBar()
        }
        #endif

        let center = NotificationCenter.default
        #if os(macOS)
        let notifications = [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                             NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                             NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
                             NSWindow.didResignKeyNotification]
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

    #if os(macOS)
    private func observeSafeArea() {
        guard holdsTerminalSize == (safeArea != nil) else { return }
        safeArea = holdsTerminalSize ? nil : observe(\.safeAreaInsets, options: .initial) { canvas, _ in
            MainActor.assumeIsolated { canvas.needsLayout = true }
        }
    }
    #endif

    /// Whether the app runs in the foreground, where a view keeps its client attached. A Mac app always does. On
    /// iPhone it's the scene of the last window the canvas joined, including an inactive one under Control Center.
    var isInForeground: Bool {
        #if os(macOS)
        return true
        #else
        let state = sceneActivation
        return state == .foregroundActive || state == .foregroundInactive
        #endif
    }

    /// Whether a person sees the terminal or can bring it back as it was. On the Mac a window ordered out is unseen, as
    /// a hidden tab is, while a minimized window, a hidden app's window and a covered one are only out of sight.
    var isShellPresented: Bool {
        #if os(macOS)
        guard metalView.isInOpenWindow, !isHiddenOrHasHiddenAncestor, let window else { return false }
        // AppKit makes a window key as it orders it in and reports it ordered out for a moment in between, so the key
        // window counts as ordered in.
        return window.isVisible || window.isKeyWindow || window.isMiniaturized || NSApp.isHidden && window.canHide
        #else
        guard window != nil, isInForeground else { return false }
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
        // A window that can't hide, such as a Spotlight-style panel, shows while the app is hidden.
        return (!NSApp.isHidden || !window.canHide) && window.isVisible && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
        #else
        return sceneActivation == .foregroundActive
        #endif
    }

    #if os(macOS)
    /// Whether the terminal shows in the key window while AppKit doesn't report the window uncovered, as before it
    /// does a few frames after the window shows.
    var isInUnreportedKeyWindow: Bool {
        guard isShellPresented, let window, window.isKeyWindow else { return false }
        return (!NSApp.isHidden || !window.canHide) && window.isVisible && !window.isMiniaturized
            && !window.occlusionState.contains(.visible)
    }
    #endif

    /// Whether keystrokes reach the terminal: its input is first responder in the key window of the
    /// active app on Mac, or of a panel that takes the keyboard without activating the app, as a
    /// Spotlight-style panel does, or in the active foreground scene on iPhone.
    var hasKeyboardFocus: Bool {
        guard isShellPresented, metalView.hasInputFocus, let window else { return false }
        #if os(macOS)
        return (NSApp.isActive || window.styleMask.contains(.nonactivatingPanel)) && window.isKeyWindow
        #else
        return sceneActivation == .foregroundActive
        #endif
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onVisibility?()
        updateBar()
    }
    override func viewDidHide() { super.viewDidHide(); onVisibility?(); updateBar() }
    override func viewDidUnhide() { super.viewDidUnhide(); onVisibility?(); updateBar() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBar() }

    /// Places the backing over the whole canvas, the terminal in the safe area, and the toolbar cover above it.
    override func layout() {
        super.layout()
        let safe = safeAreaRect
        if holdsTerminalSize, heldSize == nil, !metalView.frame.isEmpty { heldSize = metalView.frame.size }
        backing.frame = bounds
        let held = heldSize.map { CGRect(origin: CGPoint(x: safe.minX, y: safe.maxY - $0.height), size: $0) }
        metalView.frame = held ?? safe
        toolbarCover.frame = CGRect(x: safe.minX, y: safe.maxY, width: safe.width, height: bounds.maxY - safe.maxY)
        updateBar()
    }
    #else
    // During willDeactivate / willEnterForeground the scene can still report the old state.
    private var sceneActivation: UIScene.ActivationState? { sceneState ?? scene?.activationState }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let next = window?.windowScene, next !== scene {
            scene = next
            sceneState = nil
        }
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
        guard !heldHeight.isActive else { return }
        metalView.holdsGridGeometry = true
        heldHeight.constant = metalView.bounds.height
        gridBottom.isActive = false
        heldHeight.isActive = true
    }

    func endHold() {
        guard heldHeight.isActive else { return }
        heldHeight.isActive = false
        gridBottom.isActive = true
        layoutIfNeeded()
        metalView.holdsGridGeometry = false
    }

    override func layoutSubviews() {
        if let metrics = metalView.metrics { clipTop.constant = CGFloat(metrics.y(0)) / metrics.scale }
        super.layoutSubviews()
        layoutViewport()
        updateBar()
    }

    /// Gives the terminal the canvas's height and the keyboard's inset, which covers the canvas's bottom up to the
    /// keyboard's top. Reading the guide never causes a layout. While find is on, the guide can end short of the
    /// keyboard, so the inset also reaches the keyboard's frame.
    func layoutViewport() {
        let guide = keyboardLayoutGuide.layoutFrame
        let inset = max(0, bounds.maxY - guide.maxY + metalView.phoneInput.keyboardHeight(fromGuide: guide.height),
                        metalView.findNavigator.keyboardInset(in: self))
        metalView.layoutViewport(height: viewportSize.height, inset: inset)
    }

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
        if let affected = notification.object as? NSWindow, affected !== window { return }
        onVisibility?()
        #else
        guard let scene = notification.object as? UIScene, scene === self.scene else { return }
        sceneLifecycleChanged(notification.name)
        #endif
    }

    /// The area outside the grid follows the program. An overlapping Mac toolbar may need the app's theme. Behind a
    /// translucent background, the canvas draws the background for the whole grid, at the theme's opacity.
    private func updateBacking() {
        let background = metalView.color(.background).cgColor
        let next = CGFloat(metalView.backgroundOpacity)
        #if os(macOS)
        backing.layer?.backgroundColor = background
        #else
        backing.backgroundColor = UIColor(cgColor: background)
        #endif
        let layer: CALayer? = backing.layer
        if next != opacity, let layer {
            opacity = next
            // A fade starts from what the backing shows, so one that interrupts another never jumps, and a change
            // outside an animated transaction ends a fade where it stands.
            let shown = (layer.presentation() ?? layer).opacity
            layer.removeAnimation(forKey: "opacity")
            #if os(macOS)
            backing.alphaValue = next
            #else
            backing.alpha = next
            #endif
            if fades {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = shown
                fade.duration = Self.fade.duration
                fade.timingFunction = CAMediaTimingFunction(name: Self.fade.curve)
                layer.add(fade, forKey: "opacity")
            }
        }
        updateBar()
    }

    /// Changes the theme, fading a change of the background's opacity if `fades`, as a change in an animated
    /// transaction does. Nothing else the change moves animates. A fade runs between translucent opacities, since an
    /// opaque background draws in the drawable at once.
    func changeTheme(fading fades: Bool, _ change: () -> Void) {
        self.fades = fades
        defer { self.fades = false }
        change()
    }

    /// The background the canvas shows behind the grid, at the opacity it shows it, partway through a fade.
    var backingColor: CGColor? {
        let layer: CALayer? = backing.layer
        guard let layer, let color = layer.backgroundColor else { return nil }
        return color.copy(alpha: CGFloat((layer.presentation() ?? layer).opacity))
    }

    /// A bar over the canvas takes the scheme of the background the canvas draws, so its title stays readable.
    private func updateBar() {
        let dark = metalView.color(.background).isDark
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
        // A window ordered out keeps the title bar its canvas set, which orders in with it.
        let claims = metalView.isInOpenWindow && !isHiddenOrHasHiddenAncestor && safeAreaInsets.top > 0
        let window = claims ? self.window : nil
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
            let theme = metalView.resolvedTheme.palette.background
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
}
#endif
