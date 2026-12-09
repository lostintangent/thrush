import Accessibility
import Metal
import ThrushCore
import ThrushProtocol
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The Metal view inside a terminal view. It takes copies of the terminal and draws them at the viewport's
/// position. Its input, links and waiting spinner extend it in `TerminalMetalView+Interaction.swift`,
/// `TerminalMetalView+Links.swift` and `CursorSpinner.swift`.
@MainActor
package final class TerminalMetalView: PlatformView {
    // MARK: - Configuration

    /// Delivers user input in order. Its owner encodes it on the same terminal that receives output.
    var onInput: ((Terminal.Input) -> Void)?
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
    var onGridSizeChange: ((Terminal.Size) -> Void)?
    /// Reports a change to the effective theme. Apply its palette to the terminal for OSC color replies.
    var onThemeChange: ((TerminalTheme) -> Void)?
    /// Reports new grid metrics, from a font or a scale. Apply a cell's pixels to the terminal for XTWINOPS replies.
    var onMetricsChange: ((GridMetrics) -> Void)?
    /// Reports that the input gained or lost first responder. Read ``hasInputFocus`` for the result.
    var onInputFocusChange: (() -> Void)?
    /// Reports a change to the background the view draws, from the theme or the program.
    var onBackgroundChange: (() -> Void)?
    var onDisplacedTap: (() -> Void)? {
        didSet {
            #if os(macOS)
            macInput.cancelDisplacedClick()
            #else
            historyScrollView.displacedClick?.cancel()
            #endif
            if (oldValue == nil) != (onDisplacedTap == nil) { refreshInteraction() }
        }
    }
    /// A nil override follows the native appearance.
    var theme: TerminalTheme? { didSet { resolveTheme() } }
    /// The terminal font's family. A nil value, or a family that isn't installed, uses the system's monospaced font.
    package var fontFamily: String? {
        didSet { if oldValue != fontFamily { updateGeometry() } }
    }
    /// The terminal font size in points, from 6 through 96. A nil value uses 13, which follows Dynamic Type on iPhone.
    package var fontSize: CGFloat? {
        didSet {
            if let fontSize { precondition((6...96).contains(fontSize) && fontSize.isFinite) }
            updateGeometry()
        }
    }
    /// Blinking text holds steady and find's current match doesn't grow while this is true. It follows the system's
    /// Reduce Motion setting.
    var reducesMotion = false {
        didSet {
            guard oldValue != reducesMotion else { return }
            updateCursorSpinner()
            if showsBlinkingText { invalidateFrame() }
        }
    }
    /// Whether the background draws opaque whatever the theme's opacity, as it does under Reduce Transparency or
    /// Increase Contrast. The view follows those settings, and a test sets it so the machine's don't reach it.
    package var drawsOpaque = false { didSet { if drawsOpaque != oldValue { resolveTheme() } } }
    /// Whether the cursor blinks while the view takes typing. ``TerminalView`` turns it on unless the app turns it off.
    var blinksCursor = false {
        didSet { if blinksCursor != oldValue { invalidateFrame() } }
    }
    /// The cursor's shape until the program asks for its own. ``TerminalView`` sets the app's.
    var cursorShape = Terminal.CursorShape.block {
        didSet { if cursorShape != oldValue { invalidateFrame() } }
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

    /// The GPU the view draws with, or nil where there's none.
    package let device: (any MTLDevice)?

    /// Creates a terminal view using the system's default Metal device.
    package override convenience init(frame: CGRect) { self.init(frame: frame, device: Self.systemDevice) }
    /// The system's default device, which every view looks up once between them.
    private static let systemDevice = MTLCreateSystemDefaultDevice()
    /// Creates a terminal view for the specified Metal device.
    package init(frame: CGRect, device: (any MTLDevice)?) {
        self.device = device
        super.init(frame: frame)
        configure()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    #if os(macOS)
    package override func makeBackingLayer() -> CALayer { CAMetalLayer() }
    #else
    package override class var layerClass: AnyClass { CAMetalLayer.self }
    #endif

    /// The layer each frame presents into.
    package var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    private func configure() {
        #if os(macOS)
        wantsLayer = true
        // A resize shows the last frame until the next draws, so keep it at its own scale where the grid starts. The
        // layer shows only its bounds, since the drawable can be larger than the view.
        layerContentsPlacement = .topLeft
        metalLayer.masksToBounds = true
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(followDisplayOptions), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        #else
        // Keep the last drawable at its native scale while UIKit animates the new bounds.
        contentMode = .topLeft
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: TerminalMetalView, _: UITraitCollection) in
            view.resolveTheme()
        }
        registerForTraitChanges([UITraitDisplayScale.self, UITraitPreferredContentSizeCategory.self]) {
            (view: TerminalMetalView, _: UITraitCollection) in view.updateGeometry()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(trimMemory),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIAccessibility.reduceTransparencyStatusDidChangeNotification,
                     UIAccessibility.darkerSystemColorsStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(followDisplayOptions), name: name, object: nil)
        }
        #endif
        NotificationCenter.default.addObserver(
            self, selector: #selector(followCursorPreference),
            name: AccessibilitySettings.prefersNonBlinkingTextInsertionIndicatorDidChangeNotification, object: nil
        )
        followCursorPreference()
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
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
        prepareRenderer()
        followDisplayOptions()
        resolveTheme()
        applyClearColor()
    }

    @objc private func followDisplayOptions() {
        #if os(macOS)
        let workspace = NSWorkspace.shared
        reducesMotion = workspace.accessibilityDisplayShouldReduceMotion
        drawsOpaque = workspace.accessibilityDisplayShouldReduceTransparency
            || workspace.accessibilityDisplayShouldIncreaseContrast
        #else
        reducesMotion = UIAccessibility.isReduceMotionEnabled
        drawsOpaque = UIAccessibility.isReduceTransparencyEnabled || UIAccessibility.isDarkerSystemColorsEnabled
        #endif
    }

    @objc private func followCursorPreference() {
        prefersNonBlinkingCursor = AccessibilitySettings.prefersNonBlinkingTextInsertionIndicator
    }

    @objc private func trimMemory() {
        renderer?.discardResources()
        invalidateFrame()
    }

    // MARK: - Input, links and the waiting spinner

    // The state they keep, since an extension can't store properties.
    #if os(macOS)
    lazy var macInput = MacTerminalInput(metalView: self)
    /// The Option keys that are Meta, which ``TerminalView`` sets.
    package var optionAsMeta: TerminalView.OptionKeys = []
    /// The app's items for the terminal's menu, which ``TerminalView`` sets.
    package var menuItems: (@MainActor () -> [NSMenuItem])?
    #else
    var showsKeyRow: Bool {
        get { phoneInput.showsKeyRow }
        set { phoneInput.showsKeyRow = newValue }
    }
    lazy var phoneInput = PhoneTerminalInput(metalView: self)
    /// The canvas mounts it beside the terminal, so it stays put while the terminal lifts.
    lazy var historyScrollView = PhoneHistoryScrollView(metalView: self)
    lazy var findNavigator = PhoneFindNavigator(metalView: self)
    #endif
    var inputAvailability: InputAvailability = .live
    var cursorSpinner: CursorSpinner?

    // MARK: - Geometry and theme

    /// The measured size in cells, or `nil` until the view lays out nonempty bounds.
    package private(set) var gridSize: Terminal.Size?
    /// The theme the view currently draws, including any explicit override.
    package private(set) var resolvedTheme: TerminalTheme = .dark
    private(set) var metrics: GridMetrics?
    /// The family `metrics` measured, which the view draws and composes text in until it measures `fontFamily`.
    private(set) var measuredFamily: String?
    /// The colors the displayed program set over the theme.
    private var programColors = Terminal.ProgramColors()
    private var lastViewport = CGSize.zero
    /// What a frame's drawable clears to before it draws.
    package private(set) var clearColor = MTLClearColor()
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
    package override func layout() {
        super.layout()
        updateGeometry()
        drawAsItLaysOut()
    }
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
    /// The drawable takes the frame's size again once the window's live resize ends.
    package override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); sizeDrawable() }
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
        var next = theme ?? (isDark ? .dark : .light)
        if drawsOpaque { next.backgroundOpacity = 1 }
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

    /// How opaque the background draws, from the theme unless the program set the background.
    var backgroundOpacity: Float { resolvedTheme.backgroundOpacity(under: programColors) }

    /// A translucent background leaves the drawable clear but for the grid's cells, and the canvas behind it draws
    /// the background at its opacity, gaps a resize leaves included.
    private func applyClearColor() {
        let background = color(.background), opaque = backgroundOpacity == 1
        #if os(iOS)
        // UIKit sets the layer's opacity from the view's and its background color, so the layer's own comes after.
        isOpaque = opaque
        #endif
        metalLayer.isOpaque = opaque
        metalLayer.backgroundColor = opaque ? background.cgColor : nil
        let c = opaque ? background.vector : .zero
        clearColor = MTLClearColor(red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: Double(c.w))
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
        if metrics?.scale != scale || metrics?.pointSize != nextSize || measuredFamily != fontFamily {
            let measured = GlyphAtlas.metrics(scale: scale, fontFamily: fontFamily, pointSize: nextSize)
                ?? GridMetrics(scale: scale, fontFamily: fontFamily, pointSize: nextSize)
            metrics = measured
            measuredFamily = fontFamily
            renderer?.discardResources()
            needsGeometry = true
            onMetricsChange?(measured)
        }
        // The layer shows each pixel of the drawable at this scale. On the Mac a layer made while its window was on no
        // screen keeps a scale of 0, and its frames never show. On iPhone a view that draws nothing itself starts at 1.
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        if lastViewport != pixelSize {
            lastViewport = pixelSize
            sizeDrawable()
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

    /// The size in pixels the frame lays out at: the view's, and on iPhone, while a turn holds the grid, the rows the
    /// viewport draws around it.
    private var frameSize: CGSize {
        #if os(iOS)
        if let metrics, viewport.rowsAround > 0 {
            return CGSize(width: lastViewport.width,
                          height: lastViewport.height + CGFloat(2 * viewport.rowsAround * metrics.rowHeightPixels))
        }
        #endif
        return lastViewport
    }

    #if os(macOS)
    /// A window's live resize changes the view's size in every frame, so the drawable grows a step at a time.
    private static let drawableStep: CGFloat = 128
    private var changesSizeLive: Bool { window?.inLiveResize == true }
    #else
    /// A turn holds the view's size, and the drawable stays centered on the held rows, so it grows only as the rows
    /// around them do.
    private static let drawableStep: CGFloat = 1
    private var changesSizeLive: Bool { holdsGridGeometry }
    #endif

    /// Sizes the drawable for the frame, which lays out at the drawable's top left. While the view's size changes
    /// live, as a window's live resize does on the Mac and a turn does on iPhone, the drawable only grows, and then a
    /// step at a time, so most frames reuse the surfaces the layer keeps for it rather than making new ones for each
    /// size. It takes the frame's size again once the change ends.
    private func sizeDrawable() {
        guard lastViewport.width > 0, lastViewport.height > 0 else { return }
        let frame = frameSize, live = changesSizeLive, drawn = metalLayer.drawableSize
        func covering(_ drawn: CGFloat, _ needed: CGFloat) -> CGFloat {
            guard live else { return needed }
            return needed <= drawn ? drawn : (needed / Self.drawableStep).rounded(.up) * Self.drawableStep
        }
        let size = CGSize(width: covering(drawn.width, frame.width), height: covering(drawn.height, frame.height))
        #if os(iOS)
        // A turn keeps the drawable centered on the held rows and its leading edge where it was.
        let mode: UIView.ContentMode = viewport.rowsAround > 0 ? .left : .topLeft
        if contentMode != mode { contentMode = mode }
        #endif
        // The clear pixel keeps its own size until it has presented, as `releaseSurfacesOnceDrawn()` explains.
        guard drawn != size, clearPixel == nil else { return }
        metalLayer.drawableSize = size
        invalidateFrame()
    }

    private func publishGrid(_ measured: Terminal.Size) {
        // The grid the program will answer, within the bounds both ends of the protocol keep.
        let next = Terminal.Size.clamped(columns: measured.columns, rows: measured.rows)
        guard next != gridSize else { return }
        gridSize = next
        #if os(macOS)
        // The program answers a grid at once, so the frame for the new canvas waits for the answer to fill it.
        if onGridSizeChange != nil, let shown = viewport.source?.size { framePacer.awaitsAnswer = shown != next }
        #endif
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
        if selectionScroll == nil, viewport.scrollsSelection { startSelectionScroll() }
        let selects = selection != viewport.selection, engages = engaged != viewport.engagedLink
        #if os(iOS)
        // A lifted link's cells come back in the transaction that takes its copy away.
        if engages, engaged?.lifted == true { nextFramePresentsWithTransaction = true }
        if holdsGridGeometry { sizeDrawable() }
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

    /// Scrolls history at each refresh while a drag holds the selection past the rows' top or bottom, as
    /// ``Viewport/scrollSelection(at:)`` says, until it stops.
    private func startSelectionScroll() {
        let tick = Tick { [weak self] link in
            guard let self, self.updateViewport({ $0.scrollSelection(at: link.targetTimestamp) }) else {
                return self?.stopSelectionScroll() ?? link.invalidate()
            }
        }
        #if os(macOS)
        selectionScroll = displayLink(target: tick, selector: #selector(Tick.fire(_:)))
        #else
        selectionScroll = window?.windowScene?.displayLink(target: tick, selector: #selector(Tick.fire(_:)))
        #endif
        selectionScroll?.add(to: .main, forMode: .common)
    }

    private func stopSelectionScroll() {
        selectionScroll?.invalidate()
        selectionScroll = nil
    }

    /// Hands a pointer event to the viewport, and its report, or the arrows that walk the shell's cursor to a click, to
    /// the program.
    @discardableResult
    func pointer(_ event: (inout Viewport) -> Viewport.PointerOutcome) -> Viewport.PointerOutcome {
        let outcome = updateViewport(event)
        switch outcome {
        case .report(let pointer): onInput?(.pointer(pointer))
        case .arrows(let key, let count): press(key, count)
        default: break
        }
        return outcome
    }

    /// Presses an arrow `count` times, which walks the shell's cursor along its command line as typed arrows do.
    func press(_ key: Terminal.Input.Key, _ count: Int) {
        for _ in 0..<count { sendInput(.key(key)) }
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
    func setHistoryOffset(_ rows: Int) {
        updateViewport { $0.scroll(by: ($0.historyCount - rows) * $0.rowHeight - $0.position) }
    }

    // MARK: - Taking the terminal

    /// Follows the colors the displayed program set over the theme.
    private func showProgramColors() {
        let colors = viewport.source?.programColors ?? .init()
        guard colors != programColors else { return }
        let background = (color(.background), backgroundOpacity)
        programColors = colors
        if (color(.background), backgroundOpacity) != background { backgroundChanged() }
    }
    /// Starts inactive, since only a view in a window shows output.
    private var synchronizedOutput = SynchronizedOutputGate(active: false)
    private var finalFrameRevision: UInt64 = 0
    private var finalFrameWaiter: CheckedContinuation<Void, Never>?

    /// Displays the latest state of the terminal, preserving the viewport's selection and scroll position when possible.
    /// A client hands it the copy `Terminal.snapshot()` makes, so the view holds none of what only writing needs.
    func display(_ next: Terminal) { show(synchronizedOutput.submit(next, at: CACurrentMediaTime())) }

    /// Shows what synchronized output released, and has the pacer wake at the deadline of what it holds.
    private func show(_ released: Terminal?) {
        framePacer.deadline = synchronizedOutput.deadline
        if let released { accept(released) }
    }

    /// Shows the held synchronized output, once its deadline has passed at `time`.
    func releaseSynchronizedOutput(at time: Double) { show(synchronizedOutput.release(at: time)) }

    private func forgetSynchronizedOutput() {
        synchronizedOutput.reset()
        framePacer.deadline = nil
    }

    private func accept(_ next: Terminal, holdsForLift: Bool = true) {
        #if os(iOS)
        if waitingFrame == nil, viewport.source?.generation == next.generation { return }
        #else
        // A copy resized ahead counts its generations apart from the program's terminal, so the answer always
        // replaces it.
        if !viewport.isResizedAhead, viewport.source?.generation == next.generation { return }
        #endif
        guard applyToViewport(next, holdsForLift: holdsForLift) else { return }
        updateDisplayedFrame()
    }

    /// Install a replay, retained screen, or new shell without disturbing its native responder.
    func replaceDisplayedTerminal(_ next: Terminal, keepingPreviousShell: Bool = false) {
        forgetSynchronizedOutput()
        replace(next, keepingPreviousShell: keepingPreviousShell)
    }

    private func replace(_ next: Terminal, keepingPreviousShell: Bool, holdsForLift: Bool = true) {
        guard applyToViewport(next, replaces: true, keepingPreviousShell: keepingPreviousShell,
                              holdsForLift: holdsForLift) else { return }
        #if os(macOS)
        macInput.invalidateAccessibleText()
        #endif
        updateDisplayedFrame()
    }

    /// Applies `next` to `viewport`, or holds it until the turn or lift animation ends.
    private func applyToViewport(_ next: Terminal, replaces: Bool = false, keepingPreviousShell: Bool = false,
                                 holdsForLift: Bool = true) -> Bool {
        #if os(iOS)
        if holdsGridGeometry {
            if waitingFrame != nil || next.size != viewport.source?.size {
                holdFrame(next, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                if next.size == heldGrid {
                    heldGrid = nil
                    onHeldGridReady?()
                }
                return false
            }
        } else if holdsForLift, !viewport.isScrolling, isLiftAnimating {
            if waitingFrame != nil {
                holdFrame(next, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                return false
            }
            if viewport.lift > 0 {
                if viewport.showIfLiftHolds(next, replacing: replaces, keepingPreviousShell: keepingPreviousShell) {
                    return true
                }
                holdFrame(next, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
                armLiftHoldBackstop()
                return false
            }
        } else if waitingFrame != nil {
            holdFrame(next, replaces: replaces, keepingPreviousShell: keepingPreviousShell)
            releaseLiftHold(force: true)
            return false
        }
        #endif
        if replaces { viewport.replace(next, keepingPreviousShell: keepingPreviousShell) }
        else { viewport.display(next) }
        return true
    }

    /// Shows the viewport's new content.
    private func updateDisplayedFrame() {
        #if os(macOS)
        if viewport.source?.size == gridSize { framePacer.awaitsAnswer = false }
        #endif
        showProgramColors()
        #if os(iOS)
        if holdsGridGeometry { sizeDrawable() }
        showLift(withRows: true)
        #endif
        refreshInteraction()
        invalidateOutput()
    }

    #if os(macOS)
    /// A frame drawn before the program answers the canvas's grid shows the terminal resized ahead of the answer,
    /// rather than the old grid with a blank strip where the canvas grew or cut off where it shrank.
    private func resizeAheadOfAnswer() {
        guard onGridSizeChange != nil, let gridSize, let shown = viewport.source?.size, shown != gridSize else { return }
        viewport.resizeAhead(to: gridSize)
        refreshInteraction()
    }
    #endif

    /// Flush synchronized output and publish the final drawable before dismissing input. A view that draws nothing
    /// shows the final screen when it draws again.
    /// Simulator provides the GPU completion callback in place of a drawable presentation handler.
    func presentFinal(_ next: Terminal) async {
        forgetSynchronizedOutput()
        accept(next, holdsForLift: false)
        guard active, isInOpenWindow, device != nil else { return }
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
    func reset() {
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
            sizeDrawable()
            // The new bounds and the first frame drawn for them commit together.
            nextFramePresentsWithTransaction = true
            updateGeometry()
            if let waiting { show(waiting) }
        }
    }
    /// Called when a frame at the grid the hold waits for arrives. It waits until the hold ends.
    var onHeldGridReady: (() -> Void)?
    /// The grid the hold waits for a frame at, while the newest frame, waiting or shown, is at another.
    private var heldGrid: Terminal.Size?
    /// A frame the held picture can't show waits for the turn or lift animation to end, and a later frame takes
    /// its place. It remembers whether a frame it took the place of replaced the screen, as a replay does.
    private struct WaitingFrame {
        var screen: Terminal
        var replaces: Bool
        var keepingPreviousShell: Bool
    }
    private var waitingFrame: WaitingFrame?

    /// Publishes the grid that fits the canvas's destination viewport above the inset while the held frame stays on
    /// screen, in the turn's animation with the keyboard down and again when it ends. Returns whether the hold still
    /// waits for a frame at that grid. It doesn't once the newest frame, waiting or shown, is at it, as when a turn
    /// and its reverse coalesce into no resize at all.
    func publishHeldGrid(for viewport: CGSize) -> Bool {
        guard holdsGridGeometry, let metrics, self.viewport.source != nil, viewport.width > 0, viewport.height > 0 else {
            return false
        }
        let next = metrics.size(in: viewport, inset: canvasLayout?.inset ?? 0)
        publishGrid(next)
        // Measured after publishing, so a frame that answers at once counts.
        heldGrid = (waitingFrame?.screen ?? self.viewport.source)?.size != next ? next : nil
        return heldGrid != nil
    }

    private var liftReleaseTask: Task<Void, Never>?

    /// Whether Core Animation has an active transform animation moving the lift. While it runs, a frame that
    /// lowers the lift (such as a full-screen program's shorter page) would leave the additive curve pulling the
    /// shorter page down from the clip's top.
    private var isLiftAnimating: Bool {
        guard window != nil, active else { return false }
        return layer.animationKeys()?.contains(where: { $0.hasPrefix("transform") }) == true
    }

    private func holdFrame(_ next: Terminal, replaces: Bool, keepingPreviousShell: Bool) {
        let earlier = waitingFrame
        waitingFrame = WaitingFrame(screen: next, replaces: replaces || earlier?.replaces == true,
                                    keepingPreviousShell: keepingPreviousShell || earlier?.keepingPreviousShell == true)
    }

    private func clearLiftHold(keepingFrame: Bool = false) {
        liftReleaseTask?.cancel()
        liftReleaseTask = nil
        if !keepingFrame { waitingFrame = nil }
    }

    private func armLiftHoldBackstop() {
        guard liftReleaseTask == nil else { return }
        // A backstop matching the turn's frameWait, so a frame waiting on a lift animation is always released.
        liftReleaseTask = Task { [weak self] in
            do { try await Task.sleep(for: PhoneCanvasController.frameWait) } catch { return }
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
            replace(waiting.screen, keepingPreviousShell: waiting.keepingPreviousShell, holdsForLift: holdsForLift)
        } else {
            accept(waiting.screen, holdsForLift: holdsForLift)
        }
    }
    #endif

    // MARK: - Visibility and drawing

    #if os(macOS)
    package override var isOpaque: Bool { backgroundOpacity == 1 }
    #else
    /// Whether the next frame presents in the Core Animation transaction that changed the layout or took a
    /// lifted link's copy away, so the two show together.
    private var nextFramePresentsWithTransaction = false
    /// The last frame's commands. A frame that presents the other way waits for them, since the queue finishes
    /// frames in order.
    private var lastFrameCommands: MTLCommandBuffer?
    #endif
    private(set) var active = true
    private var dirty = true
    /// Whether the layer shows one of the view's frames, rather than nothing before the first or the clear pixel that
    /// took the place of the last.
    private var showsFrame = false
    /// Whether an inactive view draws the frame that shows it, as in a window AppKit hasn't reported uncovered.
    private var drawsFirstFrame = false
    /// Whether the hidden view gives up its drawable's surfaces, and while one is on its way, the commands that present
    /// a clear pixel in their place.
    private var releasesSurfaces = false
    private var clearPixel: (any MTLCommandBuffer)?
    /// The frames the GPU hasn't finished, counted down on the main actor. The view draws no more while three are.
    private(set) var inFlight = 0
    private var renderer: MetalRenderer? {
        // An image whose texture is ready draws in the next frame.
        didSet { renderer?.imageReady = { [weak self] in self?.invalidateFrame() } }
    }
    private var preparingDeviceID: UInt64?
    private var prepareTask: Task<Void, Never>?
    private lazy var framePacer = FramePacer(view: self)
    /// Ticks while a drag holds the selection past the rows' top or bottom.
    private var selectionScroll: CADisplayLink?
    private var showsBlinkingText = false
    var beforeOutputDraw: (() -> Void)?
    private var takingOutput = false
    package var onFrame: ((FrameMeasurement) -> Void)?
    /// Capture the native layout at submission and match the GPU result using submittedAt.
    package var onFrameSubmitted: ((Double, Terminal.Size?, CGRect) -> Void)?
    /// Command-buffer completion can precede or outlive the drawable's presentation callback.
    package var onFrameCompleted: (@MainActor (FrameMeasurement) -> Void)?
    private(set) var submissionCount = 0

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
            // change of occlusion, so whether the view shows and draws is checked again here.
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
            stopSelectionScroll()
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
    func setDrawingVisible(_ visible: Bool) {
        guard active != visible else { return }
        drawsFirstFrame = false
        active = visible
        updateCursorSpinner()
        show(synchronizedOutput.setActive(visible && isInOpenWindow, at: CACurrentMediaTime()))
        if visible {
            // A view that let go of its copy shows the newest output at once, as a new view does, rather than nothing
            // while a synchronized update finishes.
            if viewport.source == nil { show(synchronizedOutput.release(at: .infinity)) }
            releasesSurfaces = false
            #if os(macOS)
            if showsFrame { invalidateFrame() } else { needsLayout = true }
            #else
            if showsFrame { invalidateFrame() } else { drawAsItShows() }
            #endif
        } else {
            #if os(iOS)
            releaseLiftHold(force: true)
            #endif
            viewport.rows.stopBlinking()
            framePacer.stop()
        }
    }

    /// A hidden view lets go of its copies of the terminal, the one it shows and any it keeps for when it shows, so
    /// the program's writes don't keep old rows alive. Its host calls this only while newer output waits for the
    /// view to take as it shows.
    func releaseTerminal() {
        guard !active else { return }
        forgetSynchronizedOutput()
        viewport.release()
    }

    /// A hidden view gives up the surfaces its layer keeps for drawing, the one with its last frame included, and
    /// draws its first frame again in the transaction that shows it. Its host calls this as a person stops seeing the
    /// view, such as when its tab hides or its window orders out, but not as its window is covered or minimized, which
    /// shows its last frame as it comes back. The window server keeps the last frame of a window ordered out until it
    /// orders in again.
    /// It starts in the frame that hides the view.
    func releaseSurfaces() {
        guard !active else { return }
        drawsFirstFrame = false
        releasesSurfaces = true
        releaseSurfacesOnceDrawn()
    }

    /// Once no frame is on its way to replace it, a clear pixel takes the place of the last frame. It presents in the
    /// Core Animation transaction, since a pixel presented on its own never shows in a view that transaction hides,
    /// and the layer would keep its surfaces. Once the pixel has presented nothing uses the other surfaces, and the
    /// layer lets them go as its size changes back. Its commands complete before the screen gives back the last
    /// frame's surface, and a layer back at its size by then would keep that surface.
    private func releaseSurfacesOnceDrawn() {
        guard releasesSurfaces, showsFrame, inFlight == 0, let queue = renderer?.queue else { return }
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        guard let drawable = metalLayer.nextDrawable(), let buffer = queue.makeCommandBuffer() else {
            #if os(macOS)
            macInput.frameShown()
            #endif
            return sizeDrawable()
        }
        buffer.makeRenderCommandEncoder(descriptor: pass(into: drawable))?.endEncoding()
        let commands = ObjectIdentifier(buffer)
        let restore: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                #if os(macOS)
                self.macInput.frameShown()
                #endif
                guard let clearPixel = self.clearPixel, ObjectIdentifier(clearPixel) == commands else { return }
                self.clearPixel = nil
                self.sizeDrawable()
            }
        }
        #if targetEnvironment(simulator)
        // The Simulator SDK has no presented handler, so there the layer keeps the last frame's surface.
        buffer.addCompletedHandler { _ in restore() }
        #else
        drawable.addPresentedHandler { _ in restore() }
        #endif
        metalLayer.presentsWithTransaction = true
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
        metalLayer.presentsWithTransaction = false
        clearPixel = buffer
        showsFrame = false
    }

    /// A pass that clears `drawable` to the background, for a frame to draw over.
    private func pass(into drawable: any CAMetalDrawable) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = clearColor
        return pass
    }

    /// Draws the frame that shows a view whose layer shows none in the Core Animation transaction that shows it, since
    /// the layer would show nothing, or the clear pixel, until a frame that came later. On the Mac a view that shows
    /// draws it as it lays out, still in that transaction, so what the app changes in the same turn, such as which view
    /// takes the keyboard, shows in that one frame rather than in a second. A view that just joined its window can't
    /// lay the frame out any sooner.
    private func drawAsItShows() {
        #if os(macOS)
        metalLayer.presentsWithTransaction = true
        dirty = true
        draw()
        metalLayer.presentsWithTransaction = false
        if dirty { invalidateFrame() }
        #else
        nextFramePresentsWithTransaction = true
        invalidateFrame()
        #endif
    }

    #if os(macOS)
    private func drawAsItLaysOut() {
        if active || drawsFirstFrame, !showsFrame { drawAsItShows() }
    }

    /// Draws the frame that shows an inactive view whose layer shows none, and nothing after it until the view is
    /// active. Its host calls this for a view in the key window that AppKit hasn't reported uncovered yet, which it
    /// reports a few frames after the window shows. The frame shows the newest output, which an inactive view keeps
    /// aside, as it does what comes after it.
    func drawFirstFrame() {
        guard !active, !showsFrame else { return }
        show(synchronizedOutput.handOver(at: CACurrentMediaTime(), endingHold: viewport.source == nil))
        drawsFirstFrame = true
        releasesSurfaces = false
        drawAsItShows()
    }
    #endif

    private func prepareRenderer() {
        guard let device, preparingDeviceID != device.registryID else { return }
        prepareTask?.cancel()
        preparingDeviceID = device.registryID
        renderer = nil
        // A program another view built makes the renderer at once, so a new view draws as it shows.
        if let pipeline = ShaderPipelines.shared.finished(for: device) {
            do { renderer = try MetalRenderer(device: device, pipeline: pipeline) } catch {
                preparingDeviceID = nil
                NSLog("Thrush Metal setup failed: %@", String(describing: error))
            }
            return
        }
        prepareTask = Task { [weak self] in
            do {
                let pipeline = try await ShaderPipelines.shared.pipeline(for: device)
                guard let self, !Task.isCancelled, self.device?.registryID == device.registryID else { return }
                self.renderer = try MetalRenderer(device: device, pipeline: pipeline)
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

    /// Any other change draws through the pacer on the Mac, and on Core Animation's next display pass on iPhone,
    /// which can present it in the transaction that moved the view.
    func invalidateFrame() {
        dirty = true
        guard active, inFlight < 3, isInOpenWindow else { return }
        #if os(macOS)
        framePacer.frameChanged()
        #else
        // UIKit passes needsDisplay on only for a view that overrides `draw(_:)`, so the layer takes it.
        layer.setNeedsDisplay()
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
    /// the display pass does.
    func redraw() {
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
            framePacer.nextFrame = viewport.rows.nextFrame(after: now)
        }
    }

    /// Lights up the selection that was just copied, and lets it settle back.
    func glowCopy() {
        viewport.rows.copyGlow.start()
        invalidateFrame()
    }

    #if os(iOS)
    package override func display(_ layer: CALayer) { draw() }
    #endif

    /// The drawable the frame being drawn presents, while it draws.
    package private(set) var currentDrawable: (any CAMetalDrawable)?

    /// Submits the pending terminal frame when the pacer, or the display pass on iPhone, asks the view to draw.
    package func draw() {
        guard active || drawsFirstFrame, dirty, inFlight < 3, isInOpenWindow else { return }
        // A frame's cost runs from when the pacer scheduled it until its GPU work ends.
        let due = framePacer.due ?? CACurrentMediaTime()
        if let clearPixel {
            // The pixel presents as its commands complete, and the frame must replace it rather than come before it.
            clearPixel.waitUntilCompleted()
            self.clearPixel = nil
            sizeDrawable()
        }
        // The frame takes waiting output before it measures anything, so a held grid that the
        // output completes releases, and its layout presents with this frame.
        takingOutput = true
        beforeOutputDraw?()
        takingOutput = false
        updateGeometry()
        #if os(macOS)
        resizeAheadOfAnswer()
        #endif
        #if os(iOS)
        // Until the screen shows the lift, while the keyboard moves it or a frame that carried it is still on its
        // way, a frame presented on its own could reach the screen first and show its rows beside the old lift.
        let presentedLift = (layer.presentation() ?? layer).affineTransform().ty
        let withTransaction = nextFramePresentsWithTransaction || pendingLift != nil || presentedLift != transform.ty
        if metalLayer.presentsWithTransaction != withTransaction {
            // A frame still in flight would present the other way and could reach the screen after this one,
            // leaving its rows showing.
            lastFrameCommands?.waitUntilCompleted()
            metalLayer.presentsWithTransaction = withTransaction
        }
        #endif
        prepareRenderer()
        guard let renderer, let metrics, metalLayer.drawableSize != .zero else { return }
        guard viewport.source != nil || submissionCount > 0 else {
            // A view that has no screen yet and has drawn nothing leaves its layer empty, and the layer's background,
            // or the canvas's while it's translucent, shows what the cleared frame would. Its first frame comes with
            // the first screen its client hands it, so a new tab spends nothing on a drawable before then.
            dirty = false
            return
        }
        guard let drawable = metalLayer.nextDrawable() else {
            // Core Animation had no drawable to give. Nothing else may follow, so the pacer tries again.
            return framePacer.retry()
        }
        currentDrawable = drawable
        defer { currentDrawable = nil }
        // The viewport lists rows and glyphs by what the renderer kept, so it starts over when the renderer did.
        if renderer.startedOver { viewport.rows.reset() }
        let size = frameSize
        let viewportFrame = viewport.frame(width: Int(size.width), height: Int(size.height), theme: resolvedTheme,
                                           accent: viewport.landedCommand == nil ? nil : accent,
                                           marksLinks: Self.marksLinks,
                                           showsCursor: acceptsTerminalInput && cursorSpinner == nil,
                                           focused: drawsFocused, at: framePacer.frameTime,
                                           blinksCursor: blinksCursor && !prefersNonBlinkingCursor,
                                           cursorShape: cursorShape, reducesMotion: reducesMotion)
        do {
            let buffer = try renderer.encode(viewportFrame, keys: viewport.rows.key, metrics: metrics,
                                             fontFamily: measuredFamily, pass: pass(into: drawable)).buffer
            let submitted = CACurrentMediaTime()
            let finalRevision = finalFrameWaiter == nil ? nil : finalFrameRevision
            let report = onFrame
            let presented: ((FrameMeasurement) -> Void)? = report == nil && finalRevision == nil ? nil : { [weak self] frame in
                report?(frame)
                guard let self, let finalRevision, finalFrameRevision == finalRevision else { return }
                if frame.gpuCompleted { finishFinalFrame() } else { invalidateFrame() }
            }
            let timing = presented == nil && onFrameCompleted == nil ? nil : FrameTiming(
                .init(generation: viewport.source?.generation ?? 0, submittedAt: submitted),
                drawable: drawable, completed: onFrameCompleted, presented: presented)
            buffer.addCompletedHandler { [weak self] command in
                let completed = command.status == .completed
                let ready = command.gpuEndTime > 0 ? command.gpuEndTime : CACurrentMediaTime()
                Task { @MainActor in
                    timing?.complete(succeeded: completed)
                    guard let self else { return }
                    if completed { self.framePacer.record(cost: ready - due) }
                    self.inFlight -= 1
                    if self.dirty { self.invalidateFrame() }
                    self.releaseSurfacesOnceDrawn()
                }
            }
            dirty = false
            showsFrame = true
            drawsFirstFrame = false
            // An inactive view's frame wakes nothing after it, such as a blink.
            framePacer.drew(next: active ? viewportFrame?.nextFrame : nil, moves: active && viewportFrame?.moves == true)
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
                // The screen's cells, below the rows the viewport shows above them.
                let (size, top) = (viewport.source?.size, viewport.offset)
                let grid = CGRect(x: CGFloat(metrics.x(0)), y: CGFloat(metrics.y(top) - Float(viewport.part)),
                                  width: CGFloat(metrics.x(size?.columns ?? 0) - metrics.x(0)),
                                  height: CGFloat(metrics.y(top + (size?.rows ?? 0)) - metrics.y(top)))
                onFrameSubmitted(submitted, size, grid)
            }
            #if os(iOS)
            lastFrameCommands = buffer
            #endif
            #if os(macOS)
            if macInput.placesHistoryOnceShown {
                drawable.addPresentedHandler { [weak self] _ in Task { @MainActor in self?.macInput.frameShown() } }
            }
            #endif
            if metalLayer.presentsWithTransaction {
                buffer.commit()
                buffer.waitUntilScheduled()
                drawable.present()
            } else {
                buffer.present(drawable)
                buffer.commit()
            }
            showsBlinkingText = viewportFrame?.blinks ?? false
        } catch {
            renderer.discardResources()
            NSLog("Thrush Metal frame failed: %@", String(describing: error))
        }
    }
}
