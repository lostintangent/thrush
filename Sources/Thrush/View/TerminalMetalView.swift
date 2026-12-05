import Accessibility
import MetalKit
import ThrushCore

/// The Metal view inside a terminal view. It takes the terminal's snapshots and draws them at the viewport's
/// position. Its input, links and waiting spinner extend it in `TerminalMetalView+Interaction.swift`,
/// `TerminalMetalView+Links.swift` and `CursorSpinner.swift`.
@MainActor
package final class TerminalMetalView: MTKView, MTKViewDelegate {
    // MARK: - Configuration

    /// Delivers user input in order. Its owner encodes it on the same terminal that receives output.
    package var onInput: ((Terminal.Input) -> Void)?
    /// Opens a link the reader chose. ``TerminalView`` passes SwiftUI's `openURL` action, so an app can
    /// send links to its own browser. Otherwise the system opens them.
    var openURL: @MainActor (URL) -> Void = { url in
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
    /// Reports a new row and column count after layout. Apply the size to the terminal and its PTY.
    package var onGridSizeChange: ((Terminal.Size) -> Void)?
    /// Reports a change to the effective theme. Apply its palette to the terminal for OSC color replies.
    var onThemeChange: ((TerminalTheme) -> Void)?
    /// Reports that the input gained or lost first responder. Read ``hasInputFocus`` for the result.
    var onInputFocusChange: (() -> Void)?
    /// Reports a change to the background the view draws, from the theme or the program.
    var onBackgroundChange: (() -> Void)?
    /// Observes everything the view asks VoiceOver to speak.
    var onAccessibilityAnnouncement: ((String) -> Void)?
    var onDisplacedTap: (() -> Void)? {
        didSet {
            #if os(macOS)
            macInput.cancelDisplacedClick()
            #endif
            if (oldValue == nil) != (onDisplacedTap == nil) { refreshInteraction() }
        }
    }
    /// A nil override follows the native appearance.
    package var theme: TerminalTheme? { didSet { resolveTheme() } }
    /// The terminal font size in points, from 6 through 96. A nil value uses 13, which follows Dynamic Type on iPhone.
    package var fontSize: CGFloat? {
        didSet {
            if let fontSize { precondition((6...96).contains(fontSize) && fontSize.isFinite) }
            updateGeometry()
        }
    }
    /// Blinking text holds steady while this is true. It follows the system's Reduce Motion setting.
    package var reducesMotion = false {
        didSet {
            guard oldValue != reducesMotion else { return }
            updateCursorSpinner()
            if showsBlinkingText { invalidateFrame() }
        }
    }
    /// Whether the cursor blinks while the view takes typing. ``TerminalView`` turns it on unless the app turns it off.
    package var blinksCursor = false {
        didSet { if blinksCursor != oldValue { invalidateFrame() } }
    }
    /// The cursor holds steady while this is true. It follows the system's Prefer Non-Blinking Cursor setting.
    package var prefersNonBlinkingCursor = false {
        didSet { if prefersNonBlinkingCursor != oldValue { invalidateFrame() } }
    }
    /// Whether the view draws as the one keystrokes reach. ``TerminalView`` sets it from the focus programs hear.
    /// An unfocused view outlines a block cursor and holds every cursor steady.
    package var drawsFocused = true {
        didSet { if drawsFocused != oldValue { invalidateFrame() } }
    }

    /// Creates a terminal view using the system's default Metal device.
    package convenience init(frame: CGRect) { self.init(frame: frame, device: MTLCreateSystemDefaultDevice()) }
    /// Creates a terminal view for the specified Metal device.
    package override init(frame: CGRect, device: (any MTLDevice)?) {
        super.init(frame: frame, device: device)
        configure()
    }
    /// Restores a terminal view from an archive, using the default Metal device if needed.
    package required init(coder: NSCoder) {
        super.init(coder: coder)
        if device == nil { device = MTLCreateSystemDefaultDevice() }
        configure()
    }

    private func configure() {
        isPaused = true
        colorPixelFormat = .bgra8Unorm
        #if os(macOS)
        // Every frame draws when the pacer calls `draw()`. MetalKit stops passing needsDisplay on to a window's
        // views once it closes, and a SwiftUI `Window` scene reopens the window it closed.
        enableSetNeedsDisplay = false
        wantsLayer = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(followReduceMotion), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        layer?.isOpaque = true
        #else
        enableSetNeedsDisplay = true
        isOpaque = true
        // Keep the last drawable at its native scale while UIKit animates the new bounds.
        contentMode = .topLeft
        autoResizeDrawable = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TerminalMetalView, _: UITraitCollection) in
            view.resolveTheme()
        }
        registerForTraitChanges([UITraitDisplayScale.self, UITraitPreferredContentSizeCategory.self]) {
            (view: TerminalMetalView, _: UITraitCollection) in view.updateGeometry()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(trimMemory),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(followReduceMotion),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        #endif
        followReduceMotion()
        NotificationCenter.default.addObserver(
            self, selector: #selector(followCursorPreference),
            name: AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification, object: nil
        )
        followCursorPreference()
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        #if os(macOS)
        macInput.frame = bounds
        macInput.autoresizingMask = [.width, .height]
        addSubview(macInput)
        #else
        // A canvas takes the history scroll view, so the lift never moves it. A terminal without one never lifts.
        historyScrollView.frame = bounds
        addSubview(historyScrollView)
        addSubview(phoneInput)
        #endif
        delegate = self
        prepareRenderer()
        resolveTheme()
        applyClearColor()
    }

    @objc private func followReduceMotion() {
        #if os(macOS)
        reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        reducesMotion = UIAccessibility.isReduceMotionEnabled
        #endif
    }

    @objc private func followCursorPreference() {
        prefersNonBlinkingCursor = AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
    }

    @objc private func trimMemory() {
        renderer?.discardResources()
        releaseDrawables()
        invalidateFrame()
    }

    // MARK: - Input, links and the waiting spinner

    // The state they keep, since an extension can't store properties.
    #if os(macOS)
    lazy var macInput = MacTerminalInput(metalView: self)
    #else
    package var showsKeyRow: Bool {
        get { phoneInput.showsKeyRow }
        set { phoneInput.showsKeyRow = newValue }
    }
    lazy var phoneInput = PhoneTerminalInput(metalView: self)
    /// The canvas mounts it beside the terminal, so it stays put while the terminal lifts.
    lazy var historyScrollView = PhoneHistoryScrollView(metalView: self)
    lazy var findNavigator = PhoneFindNavigator(metalView: self)
    #endif
    var inputAvailability: InputAvailability = .live
    /// The link the renderer draws engaged, while ⌘ is held over a link, one is pressed or a menu holds one.
    var engagedLink: Viewport.EngagedLink? { viewport.engagedLink }
    var cursorSpinner: CursorSpinner?

    // MARK: - Geometry and theme

    /// The measured size in cells, or `nil` until the view lays out nonempty bounds.
    package private(set) var gridSize: Terminal.Size?
    /// The theme the view currently draws, including any explicit override.
    package private(set) var resolvedTheme: TerminalTheme = .dark
    private(set) var metrics: GridMetrics?
    /// The colors the displayed program set over the theme.
    private(set) var programColors = Terminal.ProgramColors()
    private var lastViewport = CGSize.zero
    #if os(iOS)
    private var canvasLayout: (height: CGFloat, inset: CGFloat)?
    #else
    /// The view's window once it closes, until it shows again.
    private weak var closedWindow: NSWindow?
    private var windowVisibility: NSKeyValueObservation?
    /// Called when the view's window closes, or shows or hides while open.
    var onWindowOpenChange: (() -> Void)?
    #endif

    #if os(macOS)
    /// Updates the terminal grid to fit the view's bounds.
    package override func layout() { super.layout(); updateGeometry() }
    /// Recalculates cell geometry when the window's backing scale changes.
    package override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateGeometry() }
    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
    }
    /// Updates rendering and grid geometry when the view moves into or out of a window.
    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow()
        updateAttachment()
    }
    /// Resolves the terminal theme when AppKit changes the effective appearance.
    package override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); resolveTheme() }
    #else
    /// Updates the terminal grid to fit the view's bounds.
    package override func layoutSubviews() { super.layoutSubviews(); updateGeometry() }
    /// Updates rendering and grid geometry when the view moves into or out of a window.
    package override func didMoveToWindow() {
        super.didMoveToWindow()
        // A program can ask for the background as soon as the view shows, so adopt the window's appearance
        // now rather than at the next layout.
        if window != nil { updateTraitsIfNeeded() }
        updateAttachment()
    }
    #endif

    private func resolveTheme() {
        #if os(macOS)
        let isDark = effectiveAppearance.isDark
        #else
        let isDark = traitCollection.userInterfaceStyle == .dark
        #endif
        let next = theme ?? (isDark ? .dark : .light)
        guard next != resolvedTheme else { return }
        resolvedTheme = next
        onThemeChange?(next)
        // An active program background can stay the same while an overlapping Mac toolbar changes theme.
        backgroundChanged()
        refreshInteraction()
        invalidateFrame()
    }

    /// The color the view draws for a slot: the program's when it set one, otherwise the theme's.
    func color(_ slot: Terminal.ColorSlot) -> Terminal.RGB {
        programColors.resolve(slot, palette: resolvedTheme.palette, cursor: resolvedTheme.cursor)
    }

    private func backgroundChanged() {
        applyClearColor()
        onBackgroundChange?()
    }

    private func applyClearColor() {
        let background = color(.background)
        (layer as? CAMetalLayer)?.backgroundColor = background.cgColor
        let c = background.vector
        clearColor = MTLClearColor(red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: 1)
    }

    private func updateGeometry() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        #if os(macOS)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        #else
        guard !holdsGridGeometry else { return }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : contentScaleFactor
        #endif
        let pixelSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        #if os(macOS)
        let nextSize = fontSize ?? GridMetrics.defaultPointSize
        #else
        let nextSize = fontSize ?? GridMetrics.defaultPointSize(for: traitCollection.preferredContentSizeCategory)
        #endif
        var needsGeometry = false
        if metrics?.scale != scale || metrics?.pointSize != nextSize {
            metrics = GridMetrics(scale: scale, pointSize: nextSize)
            renderer?.discardResources()
            needsGeometry = true
        }
        if lastViewport != pixelSize {
            lastViewport = pixelSize
            if drawableSize != pixelSize { drawableSize = pixelSize }
            renderer?.discardGeometry()
            needsGeometry = true
        }
        guard let metrics else { return }
        #if os(macOS)
        publishGrid(metrics.size(in: bounds.size))
        updateViewport { $0.layout(height: Int(pixelSize.height), metrics: metrics, inset: 0) }
        #else
        layoutViewport()
        // The canvas clips the terminal at the padding, which follows the text size.
        if needsGeometry { canvas?.setNeedsLayout() }
        #endif
        if needsGeometry {
            refreshInteraction()
            invalidateFrame()
        }
    }

    private func publishGrid(_ next: Terminal.Size) {
        guard next != gridSize else { return }
        gridSize = next
        onGridSizeChange?(next)
    }

    #if os(iOS)
    /// The canvas's height and the inset that covers its bottom, in points. They arrive together from the canvas,
    /// its only caller, so the viewport never sees a height from one turn with an inset from another. While a turn
    /// holds the grid, the canvas is already at its new height and the terminal isn't yet.
    func layoutViewport(height: CGFloat, inset: CGFloat) {
        canvasLayout = (height, inset)
        layoutViewport()
        // The inset moves Latest and the history's extent even where the position stays.
        historyScrollView.synchronize()
    }

    /// Lays the viewport out with the canvas's last height and inset, then publishes the grid that fits above the
    /// inset, so the wait already places the old grid when the program answers. A turn publishes its own grid. A
    /// terminal outside a canvas has its own height and no inset.
    private func layoutViewport() {
        guard let metrics else { return }
        let (height, inset) = canvasLayout ?? (bounds.height, 0)
        updateViewport {
            $0.layout(height: Int((height * metrics.scale).rounded()), metrics: metrics,
                      inset: Int((inset * metrics.scale).rounded()))
        }
        if !holdsGridGeometry { publishGrid(metrics.size(in: CGSize(width: bounds.width, height: height), inset: inset)) }
    }
    #endif

    // MARK: - The viewport's position and lift

    /// The selected cells, counting rows from the first drawn row. Assign `nil` to clear the selection.
    package var selection: Selection? {
        get { viewport.selection?.shifted(by: -viewport.top) }
        set {
            let next = newValue?.shifted(by: viewport.top)
            updateViewport { $0.selection = next }
        }
    }
    #if os(iOS)
    package private(set) var viewport = Viewport(lifts: true)
    /// The terminal's move that waits for the frame drawing the rows it belongs to.
    private var pendingLift: CGFloat?
    /// On touch, nothing but its mark shows a link is there, since a tap opens it.
    private static let marksLinks = true
    #else
    package private(set) var viewport = Viewport()
    /// A pointer engages a link with ⌘ held, so links show nothing at rest.
    private static let marksLinks = false
    #endif
    /// The rows the drawing shows. Drawing and hit testing both take them with the viewport's part, so the cells
    /// under a touch are the ones drawn there.
    package var snapshot: Terminal.Snapshot? { viewport.shown }
    /// The link whose text is under `point`. Unlike ``cell(at:)``, the point must be inside a cell of
    /// the link, so the space beside a link and the margins around the grid aren't part of it.
    func link(at point: CGPoint) -> (number: UInt32, link: Terminal.Link)? { viewport.link(at: pixel(point)) }

    /// The runs of linked text on the canvas, as ``Viewport/linkRuns(of:)`` gives them.
    func linkRuns(of number: UInt32? = nil) -> [LinkRun] { viewport.linkRuns(of: number) }

    /// Where the spinner goes and the ink it takes, as ``Viewport/spinner(theme:)`` gives them.
    var spinner: (row: Int, column: Int, ink: Terminal.RGB) { viewport.spinner(theme: resolvedTheme) }

    /// Each link on the canvas once, as ``Viewport/visibleLinks()`` gives them.
    func visibleLinks() -> [(number: UInt32, link: Terminal.Link, runs: [LinkRun])] { viewport.visibleLinks() }

    /// The text a link shows across `runs`, as VoiceOver speaks it.
    func linkText(_ runs: [LinkRun]) -> String { viewport.linkText(runs) }

    /// Changes the viewport, then shows where the change leaves the position, the selection and the engaged link.
    /// The platforms also follow a scroll's start and end.
    @discardableResult
    func updateViewport<Result>(_ update: (inout Viewport) -> Result) -> Result {
        let shown = (viewport.offset, viewport.part, viewport.lift, viewport.isScrolling, viewport.height, viewport.position)
        let (selection, engaged) = (viewport.selection, viewport.engagedLink)
        let result = update(&viewport)
        let selects = selection != viewport.selection, engages = engaged != viewport.engagedLink
        #if os(iOS)
        // A lifted link's cells come back in the transaction that takes its copy away.
        if engages, engaged?.lifted == true { nextFramePresentsWithTransaction = true }
        if holdsGridGeometry { sizeHeldDrawable() }
        #endif
        guard shown != (viewport.offset, viewport.part, viewport.lift, viewport.isScrolling, viewport.height,
                        viewport.position) else {
            if selects { refreshInteraction() }
            if selects || engages { invalidateFrame() }
            return result
        }
        let rowsChanged = shown.0 != viewport.offset || shown.1 != viewport.part
        // Away from the screen's top, a new canvas height crosses other rows below the offset.
        let redraws = rowsChanged || viewport.offset > 0 && shown.4 != viewport.height
        #if os(iOS)
        showLift(withRows: rowsChanged)
        if !shown.3 && viewport.isScrolling { releaseLiftHold(force: true) }
        #endif
        refreshInteraction()
        if redraws || selects || engages { invalidateFrame() }
        return result
    }

    /// Hands a pointer event to the viewport, and its report to the program.
    @discardableResult
    func pointer(_ event: (inout Viewport) -> Viewport.PointerOutcome) -> Viewport.PointerOutcome {
        let outcome = updateViewport(event)
        if case .report(let pointer) = outcome { onInput?(.pointer(pointer)) }
        return outcome
    }

    #if os(iOS)
    /// Moves the terminal up by the lift. A move that comes with new rows waits for the frame that draws them and
    /// changes in the Core Animation transaction that presents it, so a scroll across the top of the rows at rest
    /// or the answer to a resize never shows one without the other. A move on its own, like the keyboard's,
    /// changes at once, inside any animation around it. While a move waits for its rows, a move on its own carries
    /// the rows on screen at once and the waiting move by as much.
    private func showLift(withRows rowsChanged: Bool) {
        let y = -CGFloat(viewport.lift) / (metrics?.scale ?? 1)
        guard window != nil, active else {
            pendingLift = nil
            if transform.ty != y { transform = CGAffineTransform(translationX: 0, y: y) }
            return
        }
        if rowsChanged {
            guard pendingLift != y else { return }
            pendingLift = transform.ty == y ? nil : y
            if pendingLift != nil { invalidateFrame() }
        } else if let pending = pendingLift {
            guard pending != y else { return }
            setLiftTransform(transform.ty + y - pending)
            pendingLift = y
        } else if transform.ty != y {
            setLiftTransform(y)
        }
    }

    /// Sets the lift transform in a nested transaction so its completion releases any held frame when the curve ends.
    private func setLiftTransform(_ y: CGFloat) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.releaseLiftHold() }
        }
        transform = CGAffineTransform(translationX: 0, y: y)
        CATransaction.commit()
    }
    #endif

    /// A whole scroll to `rows` rows above the screen's top, for tests that count rows.
    package func setHistoryOffset(_ rows: Int) {
        updateViewport { $0.scroll(by: ($0.historyCount - rows) * $0.rowHeight - $0.position) }
    }

    // MARK: - Taking snapshots

    /// Follows the colors the displayed program set over the theme.
    private func showProgramColors() {
        let colors = viewport.source?.programColors ?? .init()
        guard colors != programColors else { return }
        let background = color(.background)
        programColors = colors
        if color(.background) != background { backgroundChanged() }
    }
    /// When the first bytes the next frame draws arrived, like an ``Output``'s receipt. A submission clears it.
    private(set) var received: Double?
    /// Starts inactive, since only a view in a window shows output.
    private var synchronizedOutput = SynchronizedOutputGate(active: false)
    private var finalFrameRevision: UInt64 = 0
    private var finalFrameWaiter: CheckedContinuation<Void, Never>?

    /// Displays the latest state of the terminal, preserving the viewport's selection and scroll position when possible.
    package func display(_ terminal: Terminal, receivedAt: CFTimeInterval? = nil) {
        display(terminal.snapshot(), receivedAt: receivedAt)
    }

    package func display(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval? = nil) {
        show(synchronizedOutput.submit(next, receivedAt: receivedAt, at: CACurrentMediaTime()))
    }

    /// Shows what synchronized output released, and has the pacer wake at the deadline of what it holds.
    private func show(_ released: SynchronizedOutputGate.Output?) {
        framePacer.deadline = synchronizedOutput.deadline
        if let released { accept(released.snapshot, receivedAt: released.receivedAt) }
    }

    private func forgetSynchronizedOutput() {
        synchronizedOutput.reset()
        framePacer.deadline = nil
    }

    private func accept(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval?, holdsForLift: Bool = true) {
        #if os(iOS)
        if waitingFrame == nil, let last = snapshot, last.generation == next.generation { return }
        #else
        if let last = snapshot, last.generation == next.generation { return }
        #endif
        guard applyToViewport(next, receivedAt: receivedAt, holdsForLift: holdsForLift) else { return }
        updateDisplayedFrame(receivedAt: receivedAt)
    }

    /// Install a replay, retained screen, or new shell without disturbing its native responder.
    package func replaceDisplayedSnapshot(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval?,
                                          keepingPreviousShell: Bool = false) {
        forgetSynchronizedOutput()
        replace(next, receivedAt: receivedAt, keepingPreviousShell: keepingPreviousShell)
    }

    private func replace(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval?, keepingPreviousShell: Bool,
                         holdsForLift: Bool = true) {
        guard applyToViewport(next, receivedAt: receivedAt, replaces: true,
                              keepingPreviousShell: keepingPreviousShell, holdsForLift: holdsForLift) else { return }
        #if os(macOS)
        macInput.invalidateAccessibleText()
        #endif
        updateDisplayedFrame(receivedAt: receivedAt)
    }

    /// Applies `next` to `viewport`, or holds it until the turn or lift animation ends.
    private func applyToViewport(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval?,
                                 replaces: Bool = false, keepingPreviousShell: Bool = false,
                                 holdsForLift: Bool = true) -> Bool {
        #if os(iOS)
        if holdsGridGeometry {
            if waitingFrame != nil || next.size != snapshot?.size {
                holdFrame(next, receivedAt: receivedAt, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                if next.size == heldGrid {
                    heldGrid = nil
                    onHeldGridReady?()
                }
                return false
            }
        } else if holdsForLift, !viewport.isScrolling, isLiftAnimating {
            if waitingFrame != nil {
                holdFrame(next, receivedAt: receivedAt, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                return false
            }
            if viewport.lift > 0 {
                if viewport.showIfLiftHolds(next, replacing: replaces, keepingPreviousShell: keepingPreviousShell) {
                    return true
                }
                holdFrame(next, receivedAt: receivedAt, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                armLiftHoldBackstop()
                return false
            }
        } else if waitingFrame != nil {
            holdFrame(next, receivedAt: receivedAt, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
            releaseLiftHold(force: true)
            return false
        }
        #endif
        if replaces { viewport.replace(next, keepingPreviousShell: keepingPreviousShell) }
        else { viewport.display(next) }
        return true
    }

    /// Shows the viewport's new content, keeping the receipt of the earliest output not yet drawn.
    private func updateDisplayedFrame(receivedAt: CFTimeInterval?) {
        showProgramColors()
        #if os(iOS)
        if holdsGridGeometry { sizeHeldDrawable() }
        showLift(withRows: true)
        #endif
        refreshInteraction()
        received = received ?? receivedAt
        invalidateOutput()
    }

    /// Flush synchronized output and publish the final drawable before dismissing input.
    /// Simulator provides the GPU completion callback in place of a drawable presentation handler.
    func presentFinal(_ next: Terminal.Snapshot) async {
        forgetSynchronizedOutput()
        accept(next, receivedAt: nil, holdsForLift: false)
        guard isInOpenWindow, device != nil else { return }
        finishFinalFrame()
        await withCheckedContinuation { continuation in
            finalFrameWaiter = continuation
            invalidateFrame()
        }
    }

    func finishFinalFrame() {
        finalFrameRevision &+= 1
        finalFrameWaiter?.resume()
        finalFrameWaiter = nil
    }

    /// Clears the displayed screen, selection, scroll position and pending input before displaying a different terminal.
    package func reset() {
        finishFinalFrame()
        forgetSynchronizedOutput()
        #if os(macOS)
        macInput.invalidateAccessibleText()
        #else
        clearLiftHold()
        heldGrid = nil
        #endif
        // Through the update, so a lifted link's cells come back in their transaction.
        updateViewport { $0.reset() }
        showProgramColors()
        #if os(iOS)
        showLift(withRows: true)
        #endif
        cancelPendingInput()
        refreshInteraction()
        received = nil
        invalidateFrame()
    }

    #if os(iOS)
    // The canvas controller holds the grid through a turn, until the turn ends and the terminal has a frame at
    // the new grid.
    var holdsGridGeometry = false {
        didSet {
            guard oldValue != holdsGridGeometry else { return }
            if holdsGridGeometry {
                viewport.beginHold()
                clearLiftHold(keepingFrame: true)
                return
            }
            let waiting = waitingFrame
            clearLiftHold()
            heldGrid = nil
            viewport.endHold()
            sizeHeldDrawable()
            // The new bounds and the first frame drawn for them commit together.
            nextFramePresentsWithTransaction = true
            updateGeometry()
            if let waiting { show(waiting) }
        }
    }
    /// The drawable takes the rows the viewport draws around the held grid, and stays centered on the held rows and
    /// keeps its leading edge as a turn widens the view.
    private func sizeHeldDrawable() {
        guard let metrics else { return }
        let around = viewport.rowsAround
        let mode: UIView.ContentMode = around > 0 ? .left : .topLeft
        if contentMode != mode { contentMode = mode }
        let size = CGSize(width: lastViewport.width,
                          height: lastViewport.height + CGFloat(2 * around * metrics.rowHeightPixels))
        guard drawableSize != size else { return }
        drawableSize = size
        invalidateFrame()
    }
    /// Called when a frame at the grid the hold waits for arrives. It waits until the hold ends.
    var onHeldGridReady: (() -> Void)?
    /// The grid the hold waits for a frame at, while the newest frame, waiting or shown, is at another.
    private var heldGrid: Terminal.Size?
    /// A frame the held picture can't show waits for the turn or lift animation to end, and a later frame takes
    /// its place. It keeps the earlier output's receipt, and remembers whether a frame it took the place of
    /// replaced the screen, as a replay does.
    private struct WaitingFrame {
        var output: Output
        var replaces: Bool
        var keepingPreviousShell: Bool
    }
    private var waitingFrame: WaitingFrame?

    /// Publishes the grid that fits the canvas's destination viewport above the inset while the held frame stays on
    /// screen, in the turn's animation with the keyboard down and again when it ends. Returns whether the hold still
    /// waits for a frame at that grid. It doesn't once the newest frame, waiting or shown, is at it, as when a turn
    /// and its reverse coalesce into no resize at all.
    func publishHeldGrid(for viewport: CGSize) -> Bool {
        guard holdsGridGeometry, let metrics, snapshot != nil, viewport.width > 0, viewport.height > 0 else { return false }
        let next = metrics.size(in: viewport, inset: canvasLayout?.inset ?? 0)
        if next != gridSize {
            gridSize = next
            onGridSizeChange?(next)
        }
        // Measured after publishing, so a frame that answers at once counts.
        heldGrid = (waitingFrame?.output.screen ?? snapshot)?.size != next ? next : nil
        return heldGrid != nil
    }

    /// Backstop for a frame waiting on a lift animation, matching the turn's frameWait so the hold always ends.
    package var liftWait = PhoneCanvasController.frameWait
    private var liftReleaseTask: Task<Void, Never>?

    /// Whether Core Animation has an active transform animation moving the lift. While it runs, a frame that
    /// lowers the lift (such as a full-screen program's shorter page) would leave the additive curve pulling the
    /// shorter page down from the clip's top.
    private var isLiftAnimating: Bool {
        guard window != nil, active else { return false }
        return layer.animationKeys()?.contains(where: { $0.hasPrefix("transform") }) == true
    }

    private func holdFrame(_ next: Terminal.Snapshot, receivedAt: CFTimeInterval?,
                           replaces: Bool, keepingPreviousShell: Bool) {
        let earlier = waitingFrame
        waitingFrame = WaitingFrame(output: .init(screen: next, receipt: earlier?.output.receipt ?? receivedAt),
                                    replaces: replaces || earlier?.replaces == true,
                                    keepingPreviousShell: keepingPreviousShell || earlier?.keepingPreviousShell == true)
    }

    private func clearLiftHold(keepingFrame: Bool = false) {
        liftReleaseTask?.cancel()
        liftReleaseTask = nil
        if !keepingFrame { waitingFrame = nil }
    }

    private func armLiftHoldBackstop() {
        guard liftReleaseTask == nil else { return }
        let wait = liftWait
        liftReleaseTask = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            self?.releaseLiftHold(force: true)
        }
    }

    private func releaseLiftHold(force: Bool = false) {
        guard !holdsGridGeometry, force || !isLiftAnimating else { return }
        let waiting = waitingFrame
        clearLiftHold()
        guard let waiting else { return }
        if force {
            for key in layer.animationKeys() ?? [] where key.hasPrefix("transform") {
                layer.removeAnimation(forKey: key)
            }
        }
        show(waiting, holdsForLift: false)
    }

    private func show(_ waiting: WaitingFrame, holdsForLift: Bool = true) {
        if waiting.replaces {
            replace(waiting.output.screen, receivedAt: waiting.output.receipt,
                    keepingPreviousShell: waiting.keepingPreviousShell, holdsForLift: holdsForLift)
        } else {
            accept(waiting.output.screen, receivedAt: waiting.output.receipt, holdsForLift: holdsForLift)
        }
    }
    #endif

    // MARK: - Visibility and drawing

    #if os(macOS)
    package override var isOpaque: Bool { true }
    #else
    /// Whether the next frame presents in the Core Animation transaction that changed the layout or took a
    /// lifted link's copy away, so the two show together.
    private var nextFramePresentsWithTransaction = false
    /// The last frame's commands. A frame that presents the other way waits for them, since the queue finishes
    /// frames in order.
    private(set) var lastFrameCommands: MTLCommandBuffer?
    #endif
    private(set) var active = true
    private var dirty = true
    /// The frames the GPU hasn't finished, counted down on the main actor. The view draws no more while three are.
    private(set) var inFlight = 0
    private var renderer: MetalRenderer?
    private var preparingDeviceID: UInt64?
    private var prepareTask: Task<Void, Never>?
    private var firstContentStart = CACurrentMediaTime()
    private var firstCompilation: Double?
    private var hasSubmittedContent = false
    private(set) lazy var framePacer = FramePacer(
        view: self, draw: { [weak self] in self?.draw() }, redraw: { [weak self] in self?.redraw() },
        release: { [weak self] time in
            guard let self else { return }
            show(synchronizedOutput.release(at: time))
        })
    private var showsBlinkingText = false
    var beforeOutputDraw: (() -> Void)?
    private var takingOutput = false
    package var onFrame: ((FrameMeasurement) -> Void)?
    /// Capture the native layout at submission and match the GPU result using submittedAt.
    package var onFrameSubmitted: ((Double, Terminal.Size?, CGRect) -> Void)?
    /// Command-buffer completion can precede or outlive the drawable's presentation callback.
    package var onFrameCompleted: (@MainActor (FrameMeasurement) -> Void)?
    package private(set) var submissionCount = 0

    /// Whether the view is in a window that's open. On the Mac a window that closes counts as no window, even when the
    /// app keeps it to show again as a SwiftUI `Window` scene does, and showing it again counts as moving into a new
    /// one. Minimizing or hiding a window keeps it open.
    var isInOpenWindow: Bool {
        #if os(macOS)
        window != nil && window !== closedWindow
        #else
        window != nil
        #endif
    }

    #if os(macOS)
    private func observeWindow() {
        windowVisibility = nil
        guard let window else { return }
        if window.isVisible { closedWindow = nil }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose),
                                               name: NSWindow.willCloseNotification, object: window)
        windowVisibility = window.observe(\.isVisible) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.windowVisibilityChanged(window) }
        }
    }

    private func windowVisibilityChanged(_ window: NSWindow) {
        if window.isVisible, closedWindow != nil {
            windowOpenChanged(closed: nil)
        } else if isInOpenWindow {
            // An open window that hides and shows again, as SwiftUI's does while it reopens one, may report no
            // change of occlusion, so whether the view draws is checked again here.
            onWindowOpenChange?()
        }
    }

    @objc private func windowWillClose() { windowOpenChanged(closed: window) }

    private func windowOpenChanged(closed: NSWindow?) {
        guard closedWindow !== closed else { return }
        closedWindow = closed
        updateAttachment()
        onWindowOpenChange?()
    }
    #endif

    private func updateAttachment() {
        if !isInOpenWindow {
            finishFinalFrame()
            #if os(iOS)
            releaseLiftHold(force: true)
            #else
            macInput.leaveWindow()
            #endif
            viewport.rows.stopBlinking()
            framePacer.stop()
            // No end event reaches a view outside a window.
            if viewport.isScrolling { updateViewport { $0.endScroll() } }
        } else {
            framePacer.reattach()
            #if os(macOS)
            // AppKit can move the clip view while the window is closed, so it goes back to where the terminal is.
            macInput.refresh()
            #endif
        }
        show(synchronizedOutput.setActive(active && isInOpenWindow, at: CACurrentMediaTime()))
        updateGeometry()
        updateCursorSpinner()
        invalidateFrame()
    }

    /// A covered Mac window keeps its shell and composition. Only the latest generation
    /// reaches Metal when the surface becomes visible again.
    package func setDrawingVisible(_ visible: Bool) {
        guard active != visible else { return }
        active = visible
        updateCursorSpinner()
        show(synchronizedOutput.setActive(visible && isInOpenWindow, at: CACurrentMediaTime()))
        if visible {
            invalidateFrame()
        } else {
            #if os(iOS)
            releaseLiftHold(force: true)
            #endif
            viewport.rows.stopBlinking()
            framePacer.stop()
            releaseDrawables()
        }
    }

    private func prepareRenderer() {
        guard let device, preparingDeviceID != device.registryID else { return }
        prepareTask?.cancel()
        preparingDeviceID = device.registryID
        renderer = nil
        hasSubmittedContent = false
        firstContentStart = CACurrentMediaTime()
        prepareTask = Task { [weak self] in
            do {
                let program = try await ShaderPipelines.shared.pipeline(for: device)
                guard let self, !Task.isCancelled, self.device?.registryID == device.registryID else { return }
                self.renderer = try MetalRenderer(device: device, pipeline: program)
                self.firstCompilation = program.startedAt >= self.firstContentStart ? program.compileSeconds : nil
                self.invalidateFrame()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preparingDeviceID = nil
                NSLog("Thrush Metal setup failed: %@", String(describing: error))
            }
        }
    }

    /// Program output draws at the frame pacer's deadline, so a burst of writes shares one frame.
    /// Output taken by the frame being drawn needs no other.
    private func invalidateOutput() {
        dirty = true
        guard active, isInOpenWindow, !takingOutput else { return }
        framePacer.outputChanged()
    }

    /// Any other change draws through the pacer on the Mac, and on MetalKit's next display pass on iPhone, which
    /// can present it in the Core Animation transaction that moved the view.
    func invalidateFrame() {
        dirty = true
        guard active, inFlight < 3, isInOpenWindow else { return }
        #if os(macOS)
        framePacer.frameChanged()
        #else
        setNeedsDisplay()
        #endif
    }

    #if os(macOS)
    /// Presents an unchanged frame as fingers touch the trackpad, before a scroll moves anything. After about 200 ms
    /// without a frame, the compositor takes the next one late, and a frame that follows early in the next refresh
    /// replaces it before it shows. A scroll's first motion would then show a refresh late. This frame takes that
    /// late pickup instead, so the motion that follows shows on time.
    func wakeCompositor() {
        guard active, inFlight < 3, isInOpenWindow else { return }
        framePacer.wakeCompositor()
    }
    #endif

    /// Draws the refresh the display link ticked for, as a fade's next step, a frame that couldn't draw or a frame
    /// that wakes the compositor. On the Mac the tick draws it, which keeps the link at the fade's rate. On iPhone
    /// MetalKit's display pass does.
    private func redraw() {
        #if os(macOS)
        dirty = true
        draw()
        #else
        invalidateFrame()
        #endif
    }

    /// Shows a blinking cursor and starts its blink again, as a keystroke does.
    func restartCursorBlink() {
        guard active, isInOpenWindow else { return }
        let now = framePacer.frameTime
        if viewport.rows.restartCursorBlink(at: now) {
            invalidateFrame()
        } else if !framePacer.changing {
            // The next switch comes later, and a wake for the old one would draw an unchanged frame.
            framePacer.nextDraw = viewport.rows.nextDraw(after: now)
        }
    }

    /// Schedules a new frame when MetalKit changes the drawable size.
    package func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { invalidateFrame() }

    /// Submits the pending terminal frame when the pacer or MetalKit asks the view to draw.
    package func draw(in view: MTKView) {
        guard active, dirty, inFlight < 3, isInOpenWindow else { return }
        // A frame's cost runs from when the pacer scheduled it until its GPU work ends.
        let due = framePacer.due ?? CACurrentMediaTime()
        // The frame takes waiting output before it measures anything, so a held grid that the
        // output completes releases, and its layout presents with this frame.
        takingOutput = true
        beforeOutputDraw?()
        takingOutput = false
        updateGeometry()
        #if os(iOS)
        // Until the screen shows the lift, while the keyboard moves it or a frame that carried it is still on its
        // way, a frame presented on its own could reach the screen first and show its rows beside the old lift.
        let presentedLift = (layer.presentation() ?? layer).affineTransform().ty
        let withTransaction = nextFramePresentsWithTransaction || pendingLift != nil || presentedLift != transform.ty
        if presentsWithTransaction != withTransaction {
            // A frame still in flight would present the other way and could reach the screen after this one,
            // leaving its rows showing.
            lastFrameCommands?.waitUntilCompleted()
            presentsWithTransaction = withTransaction
        }
        #endif
        prepareRenderer()
        guard let renderer, let metrics, drawableSize.width > 0, drawableSize.height > 0 else { return }
        guard let pass = currentRenderPassDescriptor, let target = pass.colorAttachments[0].texture,
              let drawable = currentDrawable else {
            // Core Animation had no drawable to give. Nothing else may follow, so the pacer tries again.
            return framePacer.retry()
        }
        let started = CACurrentMediaTime()
        // The viewport lists rows and glyphs by what the renderer kept, so it starts over when the renderer did.
        if renderer.startedOver { viewport.rows.reset() }
        let drawing = viewport.draw(width: target.width, height: target.height, theme: resolvedTheme,
                                    marksLinks: Self.marksLinks, showsCursor: acceptsTerminalInput && cursorSpinner == nil,
                                    focused: drawsFocused, at: framePacer.frameTime,
                                    blinksCursor: blinksCursor && !prefersNonBlinkingCursor, reducesMotion: reducesMotion)
        do {
            let frame = try renderer.encode(drawing, keys: viewport.rows.key, metrics: metrics, pass: pass)
            let submitted = CACurrentMediaTime()
            let first = snapshot != nil && !hasSubmittedContent
            if first { hasSubmittedContent = true }
            let finalRevision = finalFrameWaiter == nil ? nil : finalFrameRevision
            let report = onFrame
            let presented: ((FrameMeasurement) -> Void)? = report == nil && finalRevision == nil ? nil : { [weak self] frame in
                report?(frame)
                guard let self, let finalRevision, finalFrameRevision == finalRevision else { return }
                if frame.gpuCompleted { finishFinalFrame() } else { invalidateFrame() }
            }
            let timing = presented == nil && onFrameCompleted == nil ? nil : FrameTiming(
                .init(generation: snapshot?.generation ?? 0, cpuPreparationSeconds: submitted - started,
                      shaderCompileSeconds: first ? firstCompilation : nil,
                      firstFrameSeconds: first ? submitted - firstContentStart : nil, receivedAt: received,
                      submittedAt: submitted, glyphUploads: frame.glyphUploads, rowsPrepared: frame.rowsPrepared),
                drawable: drawable, completed: onFrameCompleted, presented: presented)
            frame.buffer.addCompletedHandler { [weak self] command in
                let gpu = command.gpuEndTime - command.gpuStartTime
                let completed = command.status == .completed
                let ready = command.gpuEndTime > 0 ? command.gpuEndTime : CACurrentMediaTime()
                Task { @MainActor in
                    timing?.complete(gpuSeconds: gpu, succeeded: completed)
                    guard let self else { return }
                    if completed { self.framePacer.record(cost: ready - due) }
                    self.inFlight -= 1
                    if self.dirty { self.invalidateFrame() }
                }
            }
            dirty = false
            framePacer.drew(next: frame.nextDraw)
            received = nil
            inFlight += 1
            submissionCount += 1
            #if os(iOS)
            // A draw with no drawable leaves the transaction to the frame that presents.
            nextFramePresentsWithTransaction = false
            if let pendingLift {
                transform = CGAffineTransform(translationX: 0, y: pendingLift)
                self.pendingLift = nil
                // What marks cells from beside the terminal, like selection handles, moves in the same transaction.
                historyScrollView.synchronize()
            }
            #endif
            if let onFrameSubmitted {
                // The screen's cells, below the rows the drawing shows above them.
                let (size, top) = (snapshot?.size, viewport.offset)
                let grid = CGRect(x: CGFloat(metrics.x(0)), y: CGFloat(metrics.y(top) - Float(viewport.part)),
                                  width: CGFloat(metrics.x(size?.columns ?? 0) - metrics.x(0)),
                                  height: CGFloat(metrics.y(top + (size?.rows ?? 0)) - metrics.y(top)))
                onFrameSubmitted(submitted, size, grid)
            }
            #if os(iOS)
            lastFrameCommands = frame.buffer
            #endif
            if presentsWithTransaction {
                frame.buffer.commit()
                frame.buffer.waitUntilScheduled()
                drawable.present()
            } else {
                frame.buffer.present(drawable)
                frame.buffer.commit()
            }
            showsBlinkingText = frame.blinks
        } catch {
            renderer.discardResources()
            NSLog("Thrush Metal frame failed: %@", String(describing: error))
        }
    }
}
