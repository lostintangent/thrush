#if os(iOS)
import ThrushCore
import UIKit

/// The scroll view supplies UIKit's pan velocity, deceleration, scroll indicator and VoiceOver
/// paging, and turns them into the terminal's viewport scrolls. Metal draws only the current rows, so a full
/// history needs no offscreen views. While a program takes scrolling, the extent is endless, so every swipe and
/// trackpad scroll reaches the viewport, which passes it to the program as rows at the screen's edge.
final class PhoneHistoryScrollView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate,
    UIContextMenuInteractionDelegate {
    unowned let metalView: TerminalMetalView
    private let scroll = UIScrollView()
    private let latest = UIButton(type: .system)
    // Latest stays inside the safe area while the rows run on under the home indicator.
    private lazy var latestBottom: NSLayoutConstraint = {
        let bottom = latest.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -8)
        bottom.priority = .defaultHigh
        return bottom
    }()
    private lazy var selectionControls = PhoneSelectionControls(scrollView: self)
    private var syncing = false
    private var lastTheme: TerminalTheme?
    private var reducedTransparency: Bool?
    private var pressAnchor: Selection?
    private var pointerAnchor: (row: Int, column: Int)?
    private var pointerButton = Terminal.Input.Pointer.Button.left
    private var remotePress = false
    private var displacedPointerClick = false
    private lazy var reclaimClick = UITapGestureRecognizer(target: self, action: #selector(tappedDisplacedPointer))
    private let doubleClick = UITapGestureRecognizer()
    private var lastPointerCell: (row: Int, column: Int)?
    /// Whether the extent is endless, so every gesture's travel reaches a program that takes scrolling. It
    /// changes only between scrolls, so mouse reporting turning on mid-swipe waits for the swipe's end.
    private var endless = false
    /// The native offset at the last `scrollViewDidScroll`, from which an endless scroll measures its travel.
    private var lastOffset: CGFloat = 0
    /// A native animation leads the position until it ends: Latest's, or the status bar tap's.
    private var animation: Animation?
    private enum Animation { case latest, top }
    /// Where a glide aimed at the latest ends, with the history's evicted rows when it was aimed, since output that
    /// drops the oldest history moves that place up.
    private var glideToLatest: (position: Int, evictedRows: Int)?
    private var programCell: (row: Int, column: Int)?
    private var programModifiers: Terminal.Input.Modifiers = []
    private var pageSentToProgram: (generation: UInt64, deadline: CFTimeInterval)?
    private let reading = PhoneAccessibleText()
    private var panStart: CGFloat = 0
    private weak var pressGesture: UILongPressGestureRecognizer?
    private weak var mouseGesture: TerminalPointerGesture?
    /// The link under a finger since it touched down, which stays pressed while the finger stays on it.
    private var touchedLink: UInt32?
    /// The link a ⌘-click pressed with a trackpad or mouse.
    private var clickedLink: UInt32?
    /// The link whose menu is up. A tapped link stays pressed until its menu starts to close, and a link a long
    /// press lifts into its context menu stays out of the grid until the menu has closed.
    private var menuLink: UInt32?
    /// The copy of a link lifted into its menu, which returns to the link's cells as the menu closes.
    private var liftedLink: (number: UInt32, preview: UITargetedPreview)?
    /// The link the Links rotor last moved to. A rotor result holds its element weakly.
    private var rotorLink: PhoneLinkElement?
    /// Where a tap on a link that doesn't open directly shows the link's menu. It sits behind the scroll
    /// view, so it never takes a touch.
    private lazy var linkMenuAnchor: LinkMenuAnchor = {
        let anchor = LinkMenuAnchor()
        anchor.showsMenuAsPrimaryAction = true
        anchor.isAccessibilityElement = false
        anchor.menuWillClose = { [weak self] in self?.releaseMenuLink() }
        insertSubview(anchor, belowSubview: scroll)
        return anchor
    }()
    /// UIKit's measure of the last pan as the finger lifted: seconds since 1970, the points the content moved
    /// under the finger, and the velocity in points per second that UIKit's deceleration glides on from.
    private(set) var lastRelease: (time: Double, travel: CGFloat, velocity: CGFloat)?

    init(metalView: TerminalMetalView) {
        self.metalView = metalView
        super.init(frame: metalView.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        clipsToBounds = true
        scroll.frame = bounds
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.allowsKeyboardScrolling = false
        scroll.automaticallyAdjustsScrollIndicatorInsets = false
        scroll.bounces = false
        scroll.isAccessibilityElement = false
        scroll.delegate = self
        // A primary-button drag selects. Trackpad and wheel scrolling reach UIScrollView
        // through scroll events, independently of indirect button touches.
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scroll.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
        addSubview(scroll)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        for recognizer in [tap, press] {
            recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                            NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            recognizer.delegate = self
            scroll.addGestureRecognizer(recognizer)
        }
        tap.require(toFail: press)
        pressGesture = press
        let touch = LinkTouchGesture(target: self, action: #selector(touchedLink(_:)))
        touch.allowedTouchTypes = tap.allowedTouchTypes
        scroll.addGestureRecognizer(touch)
        addInteraction(UIContextMenuInteraction(delegate: self))

        let mouse = TerminalPointerGesture(target: self, action: #selector(pointer(_:)))
        mouse.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        mouse.delegate = self
        mouseGesture = mouse
        scroll.addGestureRecognizer(mouse)
        // UIKit distinguishes a single trackpad click from multi-click word or line selection.
        doubleClick.numberOfTapsRequired = 2
        for click in [reclaimClick, doubleClick] {
            click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
            click.buttonMaskRequired = .primary
            click.cancelsTouchesInView = false
            click.delegate = self
            click.isEnabled = false
            scroll.addGestureRecognizer(click)
        }
        reclaimClick.require(toFail: doubleClick)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        scroll.addGestureRecognizer(hover)

        latest.accessibilityLabel = "Latest"
        latest.accessibilityHint = "Returns to the newest output."
        latest.accessibilityIdentifier = "terminal.latest"
        latest.addAction(UIAction { [weak self] _ in self?.scrollToLatest() }, for: .touchUpInside)
        latest.translatesAutoresizingMaskIntoConstraints = false
        latest.isHidden = true
        addSubview(latest)
        NSLayoutConstraint.activate([
            latest.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            latestBottom,
            latest.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            latest.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        isAccessibilityElement = false
        NotificationCenter.default.addObserver(self, selector: #selector(accessibilitySettingsChanged),
                                               name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enteredBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    /// Keeps Latest 8 pt above the keyboard, or above the home indicator where that's higher.
    func placeLatest(above keyboard: UILayoutGuide) {
        latest.bottomAnchor.constraint(lessThanOrEqualTo: keyboard.topAnchor, constant: -8).isActive = true
    }

    // When only the keyboard moves, UIKit lays out Latest's superview and not the canvas, inside the keyboard's
    // animation. So the canvas reads the new inset from here.
    override func layoutSubviews() {
        super.layoutSubviews()
        metalView.canvas?.layoutViewport()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        synchronize()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { endScroll() }
    }

    @objc private func enteredBackground() { endScroll() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let native = super.hitTest(point, with: event) else { return nil }
        if native === latest || native.isDescendant(of: latest) { return native }
        return selectionControls.hitTarget(at: point) ?? native
    }

    @objc private func accessibilitySettingsChanged() { synchronize() }

    func synchronize() {
        let displaced = metalView.onDisplacedTap != nil
        if reclaimClick.isEnabled != displaced {
            reclaimClick.isEnabled = displaced
            doubleClick.isEnabled = displaced
            displacedPointerClick = false
        }
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }

        let viewport = metalView.viewport
        if !viewport.isScrolling { endless = metalView.programTakesScrolling && viewport.isOnScreen }
        let inset = points(viewport.inset)
        if endless {
            // The program takes the scroll view's own pan and glide, so a flick there goes as far as one through history.
            let extent = CGSize(width: bounds.width, height: bounds.height + 2 * Self.endless)
            if scroll.contentSize != extent { scroll.contentSize = extent }
            if !viewport.isScrolling, isMoving || scroll.contentOffset.y != Self.endless { rest(at: Self.endless) }
        } else {
            // The largest offset is the latest, where the screen's last row sits just above the inset.
            let extent = CGSize(width: bounds.width, height: points(viewport.latest) + bounds.height)
            if scroll.contentSize != extent { scroll.contentSize = extent }
            let position = viewport.position
            let target = points(position)
            if !viewport.isScrolling {
                if isMoving || pixels(scroll.contentOffset.y) != position { rest(at: target) }
            } else if animation == nil, pixels(scroll.contentOffset.y) != position {
                // Output rose under the place during a drag or glide, so the native offset moves with it and the glide goes on.
                scroll.contentOffset.y = target
            }
        }
        scroll.showsVerticalScrollIndicator = !endless
        // Like Latest, the scroll indicator ends above the keyboard or the home indicator.
        let indicator = max(inset, safeAreaInsets.bottom)
        if scroll.verticalScrollIndicatorInsets.bottom != indicator { scroll.verticalScrollIndicatorInsets.bottom = indicator }
        latest.isHidden = viewport.isAtLatest
        if lastTheme != metalView.resolvedTheme || reducedTransparency != UIAccessibility.isReduceTransparencyEnabled {
            lastTheme = metalView.resolvedTheme
            reducedTransparency = UIAccessibility.isReduceTransparencyEnabled
            styleLatest()
        }
        let style: UIScrollView.IndicatorStyle = metalView.color(.background).isDark ? .white : .black
        if scroll.indicatorStyle != style { scroll.indicatorStyle = style }
        selectionControls.update()
        layoutLatest()
        reading.invalidate()
        if let page = pageSentToProgram, metalView.snapshot?.generation != page.generation {
            pageSentToProgram = nil
            if CACurrentMediaTime() < page.deadline { readPage(firstLine) }
        }
    }

    private func styleLatest() {
        let theme = metalView.resolvedTheme
        let reduced = UIAccessibility.isReduceTransparencyEnabled
        var config: UIButton.Configuration = reduced ? .filled() : .glass()
        config.cornerStyle = .capsule
        config.title = "Latest"
        config.image = UIImage(systemName: "arrow.down")
        config.imagePadding = 5
        config.preferredSymbolConfigurationForImage = .init(textStyle: .footnote, scale: .small)
        if reduced {
            config.baseBackgroundColor = UIColor(terminal: theme.opaqueBacking)
            config.baseForegroundColor = UIColor(terminal: theme.palette.foreground)
            config.background.strokeColor = UIColor(terminal: theme.palette[index: 8])
            config.background.strokeWidth = 1 / max(1, traitCollection.displayScale)
        } else {
            config.baseForegroundColor = .label
        }
        latest.overrideUserInterfaceStyle = theme == .dark ? .dark : theme == .light ? .light : .unspecified
        latest.configuration = config
    }

    func layoutLatest() {
        guard !latest.isHidden else { return }
        let protected = selectionControls.protectedRects
        let width = latest.bounds.width, height = latest.bounds.height
        let bottom = min(safeAreaLayoutGuide.layoutFrame.maxY, bounds.maxY - points(metalView.viewport.inset)) + latestBottom.constant
        let left = CGRect(x: 12, y: bottom - height, width: width, height: height)
        let right = left.offsetBy(dx: bounds.width - 24 - width, dy: 0)
        let trailing = effectiveUserInterfaceLayoutDirection == .leftToRight ? right : left
        let leading = trailing == right ? left : right
        guard protected.contains(where: { $0.intersects(trailing) }) else {
            latest.transform = .identity
            return
        }
        var candidates = [leading]
        // A wrapped selection can put one handle in each bottom corner. First try
        // the two edges just above them and then the gaps beside them in a short viewport.
        for target in protected.sorted(by: { $0.minY > $1.minY }) {
            let rise = target.minY - 4 - trailing.maxY
            if rise < 0 {
                candidates.append(trailing.offsetBy(dx: 0, dy: rise))
                candidates.append(leading.offsetBy(dx: 0, dy: rise))
            }
        }
        for target in protected {
            candidates.append(trailing.offsetBy(dx: target.minX - 4 - trailing.maxX, dy: 0))
            candidates.append(trailing.offsetBy(dx: target.maxX + 4 - trailing.minX, dy: 0))
        }
        let destination = candidates.first { frame in
            frame.minX >= left.minX && frame.maxX <= right.maxX && frame.minY >= bounds.minY &&
                !protected.contains { $0.intersects(frame) }
        } ?? trailing
        latest.transform = CGAffineTransform(translationX: destination.minX - trailing.minX,
                                             y: destination.minY - trailing.minY)
    }

    // MARK: - Scrolls

    private var scale: CGFloat { metalView.metrics?.scale ?? max(1, traitCollection.displayScale) }
    private func pixels(_ points: CGFloat) -> Int { Int((points * scale).rounded()) }
    private func points(_ pixels: Int) -> CGFloat { CGFloat(pixels) / scale }

    /// Whether the native offset is moving on its own or under a finger.
    private var isMoving: Bool { scroll.isDragging || scroll.isDecelerating || animation != nil }

    /// Sets the native offset outside a scroll, which also stops a glide or an animation. UIKit ends a glide it
    /// stops before this returns, so the glide's aim goes first.
    private func rest(at y: CGFloat) {
        animation = nil
        glideToLatest = nil
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    }

    /// Ends the scroll in progress, as when the view leaves its window, the app goes to the background or a
    /// turn begins, and stops the native motion with it.
    func endScroll() {
        if scroll.isTracking {
            scroll.panGestureRecognizer.isEnabled = false
            scroll.panGestureRecognizer.isEnabled = true
        }
        glideToLatest = nil
        if isMoving { rest(at: scroll.contentOffset.y) }
        metalView.updateViewport { $0.endScroll() }
        synchronize()
    }

    /// A pan begins a scroll in the direction of its first travel, or joins the glide it stopped. A program
    /// scrolls where the pan began, as a wheel would there.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if touchedLink != nil {
            touchedLink = nil
            metalView.engagedLink = nil
        }
        let pan = scrollView.panGestureRecognizer
        let flags = pan.modifierFlags
        programCell = metalView.cell(at: pan.location(in: metalView)) ?? programCell
        programModifiers = terminalModifiers(flags)
        panStart = scrollView.contentOffset.y
        animation = nil
        glideToLatest = nil
        let travel = pan.translation(in: self).y != 0 ? pan.translation(in: self).y : pan.velocity(in: self).y
        // A finger moving down shows older lines, toward the content's top.
        metalView.updateViewport {
            $0.beginScroll(toward: travel > 0 ? -1 : travel < 0 ? 1 : 0,
                           programTakesScrolling: endless && metalView.programTakesScrolling && !flags.contains(.shift))
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y
        let travel = pixels(offset) - pixels(lastOffset)
        lastOffset = offset
        // UIKit also moves the offset as the layout changes. Only a scroll in progress moves the position.
        guard !syncing, metalView.viewport.isScrolling else { return }
        guard endless else { return metalView.updateViewport { $0.scroll(to: pixels(offset)) } }
        if metalView.viewport.passes {
            let rows = metalView.updateViewport { $0.pass(travel) }
            if rows != 0, let cell = programCell {
                metalView.scrollProgram(rows: -rows, row: cell.row, column: cell.column, modifiers: programModifiers)
            }
        } else {
            let target = metalView.viewport.position + travel
            metalView.updateViewport { $0.scroll(to: target) }
            // A glide that reaches the range's edge stops there, so it can't swallow the next tap.
            if scrollView.isDecelerating, metalView.viewport.position != target { endScroll() }
        }
    }

    /// The glide aims where the scroll will rest: the latest within half a row of it, and otherwise no further
    /// than the range's edge.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        lastRelease = (Date.now.timeIntervalSince1970, scrollView.contentOffset.y - panStart, velocity.y * 1000)
        glideToLatest = nil
        let viewport = metalView.viewport
        guard viewport.isScrolling, !viewport.passes else { return }
        let target = targetContentOffset.pointee.y, offset = scrollView.contentOffset.y
        let projected = endless ? viewport.position + pixels(target) - pixels(offset) : pixels(target)
        let rest = viewport.resting(at: projected)
        if rest == viewport.latest { glideToLatest = (rest, viewport.source?.history.evictedRows ?? 0) }
        targetContentOffset.pointee.y = endless ? offset + points(rest - viewport.position) : points(rest)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { endScroll() }
    }

    /// A glide that gets within half a row of the latest it aimed at, or past it as output adds to the history, ends
    /// at the latest, so output that arrived during it is in view. A glide that a touch or the system stopped short
    /// ends where it stopped.
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        let viewport = metalView.viewport
        guard let aim = glideToLatest, viewport.isScrolling else { return endScroll() }
        let evicted = max(0, (viewport.source?.history.evictedRows ?? 0) - aim.evictedRows)
        let place = aim.position - evicted * viewport.rowHeight
        guard viewport.position >= place - viewport.rowHeight / 2 else { return endScroll() }
        glideToLatest = nil
        metalView.updateViewport { $0.scrollToLatest() }
        synchronize()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard let ended = animation else { return }
        animation = nil
        guard ended == .latest else { return endScroll() }
        // Output that arrived during the animation is in view.
        metalView.updateViewport { $0.scrollToLatest() }
        synchronize()
    }

    /// The status bar tap goes to the content's top, unless a program takes scrolling.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        guard !endless, scrollView.contentOffset.y > 0 else { return false }
        metalView.updateViewport { $0.beginScroll(toward: -1, programTakesScrolling: false) }
        glideToLatest = nil
        animation = .top
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        animation = nil
        endScroll()
    }

    /// UIKit ends dragging when a pan is cancelled, and this catches any pan that ends without a drag's end.
    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .cancelled || pan.state == .failed, !scroll.isDecelerating, animation == nil else { return }
        if metalView.viewport.isScrolling { endScroll() }
    }

    private func scrollToLatest() {
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .pageScrolled, argument: "Latest output") }
        // A glide that passes to the program ends first, so the way to the latest is a scroll of its own.
        if metalView.viewport.isScrolling { endScroll() }
        let viewport = metalView.viewport
        let target = viewport.latest
        // UIKit skips the end of an animation that's already at its target, so the view goes there directly.
        guard target != viewport.position, !metalView.reducesMotion else {
            metalView.updateViewport { $0.scrollToLatest() }
            return synchronize()
        }
        metalView.updateViewport { $0.beginScroll(toward: target - $0.position, programTakesScrolling: false) }
        animation = .latest
        let y = endless ? scroll.contentOffset.y + points(target - viewport.position) : points(target)
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: true)
    }

    func selectAccessibleLine(_ row: Int) {
        selectionControls.beginSelection()
        metalView.selectLine(row: row)
        UIAccessibility.post(notification: .layoutChanged,
                             argument: accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
                                 .first(where: { $0.accessibilityTraits.contains(.selected) }))
    }

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: metalView)
        let cell = metalView.cell(at: point)
        if let cell, !metalView.isPointerReporting, let range = metalView.selection, let width = metalView.snapshot?.size.columns,
           range.columns(in: cell.row, width: width)?.contains(cell.column) == true {
            selectionControls.beginSelection()
            selectionControls.showMenu()
            return
        }
        // A link is the reader's unless the program tracks taps, and it leaves the keyboard and selection as they are.
        if !metalView.isPointerReporting, let hit = metalView.link(at: point) { return activate(hit, at: point) }
        if gesture.modifierFlags.intersection([.shift, .alternate, .command, .control]).isEmpty,
           metalView.tapDisplacedGrid() { return }
        guard let cell else { return }
        selectionControls.dismissMenu()
        metalView.selection = nil
        _ = metalView.focusInput()
        if metalView.reportPointer(.press, button: .left, row: cell.row, column: cell.column) {
            _ = metalView.reportPointer(.release, button: .left, row: cell.row, column: cell.column)
        }
    }

    @objc private func longPressed(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: metalView)
        switch gesture.state {
        case .began:
            guard let cell = metalView.cell(at: point) else { return }
            selectionControls.beginSelection()
            metalView.selectWord(row: cell.row, column: cell.column)
            pressAnchor = metalView.selection
            UISelectionFeedbackGenerator(view: self).selectionChanged()
        case .changed:
            guard let range = pressAnchor, let cell = metalView.cell(at: point) else { return }
            let start = (range.anchorRow, range.anchorColumn)
            let end = (range.headRow, range.headColumn)
            if cell < start {
                metalView.selection = .init(anchorRow: end.0, anchorColumn: end.1, headRow: cell.row, headColumn: cell.column)
            } else if cell > end {
                metalView.selection = .init(anchorRow: start.0, anchorColumn: start.1, headRow: cell.row, headColumn: cell.column)
            } else {
                metalView.selection = range
            }
        case .ended:
            pressAnchor = nil
            selectionControls.showMenu()
        case .cancelled, .failed:
            pressAnchor = nil
        default: break
        }
    }

    @objc private func pointer(_ gesture: TerminalPointerGesture) {
        if clickLink(gesture) { return }
        if gesture.state == .began {
            displacedPointerClick = metalView.onDisplacedTap != nil && gesture.clicks == 1 && gesture.pressedButton == .left
                && gesture.flags.intersection([.shift, .alternate, .command, .control]).isEmpty
        } else if gesture.state == .changed || gesture.state == .cancelled {
            displacedPointerClick = false
        }
        let point = gesture.location(in: metalView)
        let cell = metalView.cell(at: point) ?? lastPointerCell
        guard let cell else { return }
        let flags = gesture.flags
        let modifiers = terminalModifiers(flags)
        switch gesture.state {
        case .began:
            pointerButton = gesture.pressedButton
            lastPointerCell = cell
            remotePress = !flags.contains(.shift) && metalView.reportPointer(.press, button: pointerButton,
                row: cell.row, column: cell.column, modifiers: modifiers)
            if remotePress { _ = metalView.focusInput(); return }
            if pointerButton == .right {
                if metalView.selection == nil {
                    selectionControls.beginSelection()
                    metalView.selectWord(row: cell.row, column: cell.column)
                }
                selectionControls.showMenu()
            } else if pointerButton == .left {
                selectionControls.beginSelection()
                if gesture.clicks >= 3 {
                    metalView.selectLine(row: cell.row)
                } else if gesture.clicks == 2 {
                    metalView.selectWord(row: cell.row, column: cell.column)
                } else {
                    let prior = metalView.selection
                    pointerAnchor = flags.contains(.shift) ? prior.map { ($0.anchorRow, $0.anchorColumn) } ?? cell : cell
                    metalView.selection = nil
                    if !displacedPointerClick { _ = metalView.focusInput() }
                    if flags.contains(.shift) { extendPointer(to: cell) }
                }
            }
        case .changed:
            guard lastPointerCell?.row != cell.row || lastPointerCell?.column != cell.column else { return }
            lastPointerCell = cell
            if remotePress {
                _ = metalView.reportPointer(.move, button: pointerButton, row: cell.row, column: cell.column, modifiers: modifiers)
            } else if pointerButton == .left {
                extendPointer(to: cell)
            }
        case .ended, .cancelled:
            if remotePress {
                _ = metalView.reportPointer(.release, button: pointerButton, row: cell.row, column: cell.column, modifiers: modifiers)
            }
            pointerAnchor = nil
            remotePress = false
            lastPointerCell = nil
        default: break
        }
    }

    @objc private func tappedDisplacedPointer(_ tap: UITapGestureRecognizer) {
        if displacedPointerClick, tap.modifierFlags.intersection([.shift, .alternate, .command, .control]).isEmpty {
            metalView.tapDisplacedGrid()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is TerminalPointerGesture && (gestureRecognizer === reclaimClick || gestureRecognizer === doubleClick)
    }

    private func extendPointer(to cell: (row: Int, column: Int)) {
        guard let anchor = pointerAnchor else { return }
        metalView.selection = .init(anchorRow: anchor.row, anchorColumn: anchor.column,
                                   headRow: cell.row, headColumn: cell.column)
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        if clickedLink == nil, touchedLink == nil, menuLink == nil {
            let hovering = gesture.state == .began || gesture.state == .changed
            let number = hovering && gesture.modifierFlags.contains(.command)
                ? metalView.link(at: gesture.location(in: metalView))?.number : nil
            metalView.engagedLink = number.map { .init(number: $0, pressed: false) }
        }
        guard gesture.state == .changed, !remotePress, metalView.isPointerReporting, !gesture.modifierFlags.contains(.shift),
              let cell = metalView.cell(at: gesture.location(in: metalView)) else { return }
        _ = metalView.reportPointer(.move, button: .none, row: cell.row, column: cell.column,
                                   modifiers: terminalModifiers(gesture.modifierFlags))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // A long press or a secondary click on a link shows the link's menu instead.
        let point = gestureRecognizer.location(in: metalView)
        if gestureRecognizer === pressGesture, metalView.link(at: point) != nil { return false }
        if gestureRecognizer === mouseGesture, mouseGesture?.pressedButton == .right, !metalView.isPointerReporting,
           metalView.link(at: point) != nil { return false }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// A touch that stops a glide only stops it, as in a native list, so it neither clicks nor selects.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer is UITapGestureRecognizer || gestureRecognizer is UILongPressGestureRecognizer,
              touch.type != .indirectPointer else { return true }
        return !scroll.isDecelerating
    }

    /// How far the scroll view reaches each way from where it rests while a program takes scrolling.
    private static let endless: CGFloat = 1_000_000

    private func terminalModifiers(_ flags: UIKeyModifierFlags) -> Terminal.Input.Modifiers {
        var result: Terminal.Input.Modifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.alternate) { result.insert(.alt) }
        if flags.contains(.control) { result.insert(.control) }
        return result
    }

    // MARK: - Links

    /// A web link opens. Any other link shows its menu beside the link first, since it can launch an app.
    /// The menu opens toward the side with more room. UIKit grows it over its anchor, so the anchor lies
    /// just past the link on that side.
    private func activate(_ hit: (number: UInt32, link: Terminal.Link), at point: CGPoint) {
        guard !metalView.openWebLink(hit.link), let cells = metalView.linkRect(at: point) else { return }
        let rect = convert(cells, from: metalView)
        let anchor = linkMenuAnchor
        anchor.opensUp = rect.minY - bounds.minY > bounds.maxY - rect.maxY
        anchor.frame = rect.offsetBy(dx: 0, dy: anchor.opensUp ? -rect.height : rect.height)
        anchor.menu = menu(for: hit.link, at: rect)
        // The link stays pressed under its menu, as it was under the finger.
        menuLink = hit.number
        metalView.engagedLink = .init(number: hit.number, pressed: true)
        // UIKit places the menu from the anchor's frame as of the last commit, so it opens a turn later,
        // if the terminal is still on screen. A menu that doesn't open lets the link go.
        DispatchQueue.main.async { [weak self] in
            if anchor.window != nil { anchor.performPrimaryAction() }
            if !anchor.isMenuUp { self?.releaseMenuLink() }
        }
    }

    /// Lets go of the link whose menu has closed, unless a finger has come down on it since.
    private func releaseMenuLink() {
        guard menuLink != nil else { return }
        menuLink = nil
        liftedLink = nil
        if touchedLink == nil { metalView.engagedLink = nil }
    }

    private func menu(for link: Terminal.Link, at rect: CGRect) -> UIMenu {
        var actions: [UIMenuElement] = []
        let url = link.openableURL
        if let url {
            let symbol = link.destination == .web ? "safari" : "arrow.up.forward.app"
            actions.append(UIAction(title: "Open Link", image: UIImage(systemName: symbol)) { [weak self] _ in
                self?.metalView.openURL(url)
            })
        }
        actions.append(UIAction(title: link.copyTitle, image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = link.copiedText
        })
        if let url, link.destination == .web {
            actions.append(UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                self?.share(url, from: rect)
            })
        }
        return UIMenu(title: link.displayedDestination, children: actions)
    }

    private func share(_ url: URL, from rect: CGRect) {
        var presenter = sequence(first: self as UIResponder, next: \.next).lazy.compactMap { $0 as? UIViewController }.first
        while let presented = presenter?.presentedViewController { presenter = presented }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = self
        sheet.popoverPresentationController?.sourceRect = rect
        presenter?.present(sheet, animated: true)
    }

    /// A finger on a link presses it until the finger lifts, slides off or starts a scroll. While a program
    /// tracks taps, the tap is the program's and only a long press reaches the link.
    @objc private func touchedLink(_ gesture: UIGestureRecognizer) {
        let point = gesture.location(in: metalView)
        switch gesture.state {
        case .began:
            guard !metalView.isPointerReporting, !scroll.isDecelerating, let hit = metalView.link(at: point) else { return }
            touchedLink = hit.number
            metalView.engagedLink = .init(number: hit.number, pressed: true)
        case .changed:
            guard let number = touchedLink, menuLink == nil else { return }
            metalView.engagedLink = metalView.link(at: point)?.number == number ? .init(number: number, pressed: true) : nil
        default:
            // A touch that stopped a glide or an animation without dragging ends the scroll there.
            if metalView.viewport.isScrolling, !scroll.isDragging, !scroll.isDecelerating { endScroll() }
            guard touchedLink != nil else { return }
            touchedLink = nil
            if menuLink == nil { metalView.engagedLink = nil }
        }
    }

    /// With a trackpad or mouse, a ⌘-click opens a link on release over the same link, as on the Mac.
    private func clickLink(_ gesture: TerminalPointerGesture) -> Bool {
        let hit = metalView.link(at: gesture.location(in: metalView))
        if gesture.state == .began {
            guard gesture.pressedButton == .left, gesture.flags.contains(.command), let hit else { return false }
            clickedLink = hit.number
        }
        guard let number = clickedLink else { return false }
        switch gesture.state {
        case .began, .changed:
            metalView.engagedLink = .init(number: number, pressed: hit?.number == number)
        case .ended:
            clickedLink = nil
            metalView.engagedLink = hit.map { .init(number: $0.number, pressed: false) }
            if gesture.clicks == 1, let hit, hit.number == number { activate(hit, at: gesture.location(in: metalView)) }
        default:
            clickedLink = nil
            metalView.engagedLink = nil
        }
        return true
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        // A click the program or a selection already took doesn't also open the menu.
        if let mouse = mouseGesture, mouse.state == .began || mouse.state == .changed { return nil }
        let point = convert(location, to: metalView)
        guard let hit = metalView.link(at: point) else { return nil }
        let runs = metalView.linkRuns(of: hit.number)
        let cells = runs.map { metalView.rect(of: $0) }.first { $0.contains(point) } ?? .init(origin: point, size: .zero)
        let rect = convert(cells, from: metalView)
        return UIContextMenuConfiguration(identifier: NSNumber(value: hit.number), previewProvider: nil) { [weak self] _ in
            self?.menu(for: hit.link, at: rect)
        }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        guard let number = (configuration.identifier as? NSNumber)?.uint32Value else { return }
        menuLink = number
        metalView.engagedLink = .init(number: number, pressed: true, lifted: true)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        if let animator { animator.addCompletion { [weak self] in self?.releaseMenuLink() } } else { releaseMenuLink() }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard let number = (identifier as? NSNumber)?.uint32Value, let preview = linkPreview(number) else { return nil }
        liftedLink = (number, preview)
        return preview
    }

    /// The lifted copy goes back to the link's cells, which stay empty until the menu has closed. If output
    /// has reshaped the link or moved it out of view meanwhile, UIKit fades the copy instead.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        guard let lifted = liftedLink, lifted.number == (identifier as? NSNumber)?.uint32Value,
              let bounds = linkCells(lifted.number)?.bounds, bounds.size == lifted.preview.view.bounds.size else { return nil }
        return lifted.preview.retargetedPreview(with: UIPreviewTarget(container: metalView, center: CGPoint(x: bounds.midX, y: bounds.midY)))
    }

    /// The rect of each of a link's visible runs, and their union.
    private func linkCells(_ number: UInt32) -> (runs: [CGRect], bounds: CGRect)? {
        let rects = metalView.linkRuns(of: number).map { metalView.rect(of: $0) }
        guard let first = rects.first else { return nil }
        return (rects, rects.dropFirst().reduce(first) { $0.union($1) })
    }

    /// The link lifts from the grid as its own preview, row by row. The preview holds only the link's
    /// cells on the canvas color, so the platter's margin never shows part of a neighboring glyph. The
    /// grid leaves the link's cells empty while its menu is up, so where UIKit shrinks or moves a wide copy
    /// to fit beside the menu, the original doesn't show around it.
    private func linkPreview(_ number: UInt32) -> UITargetedPreview? {
        guard let found = linkCells(number) else { return nil }
        let (rects, bounds) = found
        let background = UIColor(terminal: metalView.color(.background))
        let preview = UIView(frame: CGRect(origin: .zero, size: bounds.size))
        preview.backgroundColor = background
        var lines: [NSValue] = []
        for rect in rects {
            let local = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            if let cells = metalView.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) {
                cells.frame = local
                preview.addSubview(cells)
            }
            lines.append(NSValue(cgRect: local))
        }
        let parameters = UIPreviewParameters(textLineRects: lines)
        parameters.backgroundColor = background
        return UITargetedPreview(view: preview, parameters: parameters,
                                 target: UIPreviewTarget(container: metalView, center: CGPoint(x: bounds.midX, y: bounds.midY)))
    }

    override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? {
        get {
            [UIAccessibilityCustomRotor(systemType: .link) { [weak self] search in
                MainActor.assumeIsolated { self?.link(after: search) }
            }]
        }
        set { super.accessibilityCustomRotors = newValue }
    }

    /// Links in the rotor read by their text, with the destination as their hint. Activating one does
    /// what a tap does.
    private func link(after search: UIAccessibilityCustomRotorSearchPredicate) -> UIAccessibilityCustomRotorItemResult? {
        let links = metalView.visibleLinks()
        // Output can rebuild the elements between searches, and a link keeps its number while it's visible.
        let current = (search.currentItem.targetElement as? PhoneLinkElement).flatMap { item in
            links.firstIndex { $0.number == item.number }
        }
        let next = search.searchDirection == .previous ? (current ?? links.count) - 1 : (current ?? -1) + 1
        guard links.indices.contains(next) else { return nil }
        let (number, link, runs) = links[next]
        let element = PhoneLinkElement(accessibilityContainer: self)
        element.number = number
        element.accessibilityLabel = metalView.linkText(runs)
        element.accessibilityHint = link.displayedDestination
        element.accessibilityTraits = .link
        element.accessibilityFrameInContainerSpace = convert(runs.dropFirst().reduce(metalView.rect(of: runs[0])) {
            $0.union(metalView.rect(of: $1))
        }, from: metalView)
        let point = CGPoint(x: metalView.rect(of: runs[0]).midX, y: metalView.rect(of: runs[0]).midY)
        element.activate = { [weak self] in self?.activate((number, link), at: point) }
        rotorLink = element
        return UIAccessibilityCustomRotorItemResult(targetElement: element, targetRange: nil)
    }

    override var accessibilityElements: [Any]? {
        get { reading.elements(in: self, latest: latest) }
        set { super.accessibilityElements = newValue }
    }

    /// A page is a whole scroll, toward older lines for VoiceOver's up. A program that takes scrolling gets it at
    /// the screen's edge, and VoiceOver reads the page once the program redraws.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard direction == .up || direction == .down, let size = metalView.snapshot?.size, let metrics = metalView.metrics else {
            return false
        }
        let page = max(1, size.rows - 1) * metrics.rowHeightPixels
        let before = metalView.viewport.position
        let takes = metalView.programTakesScrolling
        let rows = metalView.updateViewport { $0.scroll(by: direction == .up ? -page : page, programTakesScrolling: takes) }
        if rows != 0 {
            metalView.scrollProgram(rows: -rows, row: metalView.viewport.offset + size.rows / 2, column: size.columns / 2)
            pageSentToProgram = (metalView.snapshot?.generation ?? 0, CACurrentMediaTime() + 2)
            return true
        }
        guard metalView.viewport.position != before else { return false }
        synchronize()
        readPage(metalView.viewport.isAtLatest ? "Latest output" : firstLine)
        return true
    }

    /// The first line the canvas shows.
    private var firstLine: String? {
        guard let rows = metalView.snapshot?.rows else { return nil }
        let shown = metalView.viewport.firstRowOnCanvas
        return rows.indices.dropFirst(shown).first { !rows[$0].text.isEmpty }.map { metalView.spokenLineText(row: $0) }
    }

    private func readPage(_ text: String?) {
        UIAccessibility.post(notification: .pageScrolled, argument: text)
        if let text { metalView.onAccessibilityAnnouncement?(text) }
    }
}

private final class PhoneLinkElement: UIAccessibilityElement {
    var number: UInt32 = 0
    var activate: () -> Void = {}

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }
}

/// The control a link's menu opens from. UIKit grows the menu down from the control's top edge when the menu
/// attaches below its middle, and up from its bottom edge when it attaches above.
private final class LinkMenuAnchor: UIButton {
    var opensUp = false
    /// Whether the menu is up, from as it opens until it starts to close.
    private(set) var isMenuUp = false
    var menuWillClose: () -> Void = {}

    override func menuAttachmentPoint(for configuration: UIContextMenuConfiguration) -> CGPoint {
        CGPoint(x: super.menuAttachmentPoint(for: configuration).x, y: opensUp ? bounds.minY : bounds.maxY)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        isMenuUp = true
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        isMenuUp = false
        menuWillClose()
    }
}

/// Follows one finger from the moment it touches down, without delaying, claiming or preventing any
/// other gesture, so a link can show it's pressed before a tap, long press or scroll decides.
private final class LinkTouchGesture: UIGestureRecognizer {
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible, event.allTouches?.count == 1 { state = .began }
        else if state == .began || state == .changed { state = .cancelled }
        else { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .ended }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .cancelled }
}

private final class TerminalPointerGesture: UIGestureRecognizer {
    private(set) var pressedButton = Terminal.Input.Pointer.Button.left
    private(set) var flags: UIKeyModifierFlags = []
    private(set) var clicks = 1

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touches.count == 1, let touch = touches.first, touch.type == .indirectPointer else {
            state = .failed
            return
        }
        flags = event.modifierFlags
        clicks = touch.tapCount
        if event.buttonMask.contains(.secondary) { pressedButton = .right }
        else if event.buttonMask.contains(.button(3)) { pressedButton = .middle }
        else { pressedButton = .left }
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        flags = event.modifierFlags
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
}
#endif
