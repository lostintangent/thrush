#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
import UIKit

@MainActor
@Test func phoneKeepsDrawablePixelsAtNativeSizeAcrossKeyboardOpenRotation() throws {
    let portrait = CGSize(width: 402, height: 467)
    let landscape = CGSize(width: 750, height: 178)
    let view = TerminalMetalView(frame: CGRect(origin: .zero, size: portrait))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    let cell = view.cellRect(row: 0, column: 0)
    for size in [landscape, portrait] {
        view.bounds.size = size
        view.layoutIfNeeded()
        #expect(view.contentMode == .topLeft)
        #expect(view.layer.contentsGravity != .resize)
        #expect(view.cellRect(row: 0, column: 0) == cell)
        let scale = view.traitCollection.displayScale
        #expect(view.drawableSize == CGSize(width: size.width * scale, height: size.height * scale))
    }
}

/// Read the same logical line through the accessible container and the edit selection.
@MainActor
@Test func phoneReadsAndSelectsSoftWrappedTextAtCellBoundaries() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    var terminal = Terminal(size: .init(columns: 8, rows: 5))
    _ = terminal.write("Build comp".utf8)
    _ = terminal.write("lete.\r\nA翼🐦Z".utf8)
    view.display(terminal)

    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let lines = try #require(history.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement })
    #expect(lines.map(\.accessibilityLabel) == ["Build complete.", "A翼🐦Z"])
    #expect(lines[0].accessibilityFrameInContainerSpace.height == view.cellRect(row: 0, column: 0).height * 2)
    history.selectAccessibleLine(1)
    #expect(view.selectedText == "Build complete.")
    let selected = try #require(history.accessibilityElements?.compactMap { $0 as? UIAccessibilityElement }
        .first(where: { $0.accessibilityTraits.contains(.selected) }))
    #expect(selected.accessibilityValue == view.selectedText)
    #expect(selected.accessibilityCustomActions?.map(\.name) == ["Copy", "Clear selection"])

    let handles = history.subviews.flatMap(\.subviews).filter { $0 is any UITextSelectionHandleView }
    #expect(handles.count == 2)
    #expect(handles.allSatisfy { !$0.frame.isEmpty && !$0.isHidden && $0.tintColor.cgColor.alpha > 0 })
}

/// Fresh bytes should preserve what a VoiceOver or touch reader scrolled back to.
@MainActor
@Test func phoneHistoryKeepsReaderAndOffersLatest() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    let latest = try #require(history.subviews.compactMap { $0 as? UIButton }.first)
    fit(view, rows: 3)
    var terminal = Terminal(size: .init(columns: 24, rows: 3))
    _ = terminal.write((1...6).map { "Row \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    #expect(latest.isHidden)
    // UIKit moves the native offset during layout too, and only a scroll moves the position.
    scroll.setContentOffset(.zero, animated: false)
    #expect(view.viewport.isAtLatest)
    #expect(latest.isHidden)

    #expect(history.accessibilityScroll(.up))
    #expect(!latest.isHidden)
    let readingOffset = scroll.contentOffset
    _ = terminal.write("\r\nRow 7".utf8)
    view.display(terminal)
    #expect(scroll.contentOffset == readingOffset)

    // A window outside a scene never animates its scroll views, so Latest goes straight there as with Reduce Motion.
    view.reducesMotion = true
    latest.sendActions(for: .touchUpInside)
    #expect(view.viewport.isAtLatest)
    #expect(latest.isHidden && !view.viewport.isScrolling)
    #expect(view.snapshot?.rows.last?.text == "Row 7")

    _ = terminal.write("\u{1b}[?1049h".utf8)
    view.display(terminal)
    // The page goes to the full-screen program, so history stays where it is.
    #expect(history.accessibilityScroll(.up))
    #expect(latest.isHidden)
}

/// A flick past the bottom glides to the latest and ends there, so output during the glide doesn't leave it short,
/// even when that output drops the oldest history and moves the glide's aim up with it. UIKit's glide can stop a
/// little short of its aim, or coast past it as output moves the bottom on.
@MainActor
@Test(arguments: [40, 1_010], [-0.25, 0, 1])
func phoneGlideToTheLatestStaysThroughOutput(lines: Int, rowsPastTheAim: CGFloat) throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    fit(view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...lines).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    let latest = try #require(history.subviews.compactMap { $0 as? UIButton }.first)
    // UIKit's pan and glide don't run in a test, so the test plays the scroll view's part.
    history.scrollViewWillBeginDragging(scroll)
    let row = view.cellRect(row: 0, column: 0).height
    scroll.contentOffset.y -= 3 * row
    var target = CGPoint(x: 0, y: scroll.contentSize.height)
    history.scrollViewWillEndDragging(scroll, withVelocity: CGPoint(x: 0, y: 3), targetContentOffset: &target)
    try #require(target.y == scroll.contentSize.height - scroll.bounds.height)
    let before = scroll.contentOffset.y
    _ = terminal.write("\r\nMore 1\r\nMore 2".utf8)
    view.display(terminal)
    // Output that drops the oldest history moves the native offset up, and the glide goes on the same distance.
    scroll.contentOffset.y = target.y + scroll.contentOffset.y - before + rowsPastTheAim * row
    try #require(!view.viewport.isAtLatest)
    history.scrollViewDidEndDecelerating(scroll)
    #expect(view.viewport.isAtLatest && latest.isHidden && !view.viewport.isScrolling)
    #expect(view.snapshot?.rows.last?.text == "More 2")
}

/// A glide aimed at the latest that a touch or the system stops short ends where it stopped.
@MainActor
@Test func phoneGlideStoppedShortOfTheLatestStaysThere() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    fit(view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...40).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    let latest = try #require(history.subviews.compactMap { $0 as? UIButton }.first)
    let row = view.cellRect(row: 0, column: 0).height
    history.scrollViewWillBeginDragging(scroll)
    scroll.contentOffset.y -= 20 * row
    var target = CGPoint(x: 0, y: scroll.contentSize.height)
    history.scrollViewWillEndDragging(scroll, withVelocity: CGPoint(x: 0, y: 3), targetContentOffset: &target)
    try #require(target.y == scroll.contentSize.height - scroll.bounds.height)
    scroll.contentOffset.y += 5 * row
    let place = view.viewport.position
    history.scrollViewDidEndDecelerating(scroll)
    #expect(view.viewport.position == place && !latest.isHidden && !view.viewport.isScrolling)
}

/// A hardware keyboard's Shift-Page Up and Shift-Page Down page through history, as on Mac, and send nothing.
@MainActor
@Test func phoneShiftPageKeysPageHistory() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    fit(view, rows: 4)
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write((1...10).map { "Line \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    var sent = 0
    view.onInput = { _ in sent += 1 }
    func press(_ key: String) throws {
        let command = try #require(view.phoneInput.keyCommands?.first { $0.input == key && $0.modifierFlags == .shift })
        _ = view.phoneInput.perform(try #require(command.action), with: command)
    }
    try press(UIKeyCommand.inputPageUp)
    #expect(!view.viewport.isAtLatest)
    try press(UIKeyCommand.inputPageDown)
    #expect(view.viewport.isAtLatest && sent == 0)
}

/// The selection can cross both lower corners while someone reads history with the keyboard open.
@MainActor
@Test func latestAndBothSelectionHandlesKeepSeparateTouchTargets() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 467))
    let window = UIWindow(frame: view.frame)
    window.addSubview(view)
    window.isHidden = false
    defer { window.isHidden = true }
    view.layoutIfNeeded()
    let size = try #require(view.gridSize)
    var terminal = Terminal(size: size)
    _ = terminal.write((1...(size.rows + 8)).map { "Compile unit \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    view.setHistoryOffset(2)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let latest = try #require(history.subviews.compactMap { $0 as? UIButton }.first)
    history.layoutIfNeeded()
    let trailing = latest.convert(latest.bounds, to: history)
    let leading = CGRect(x: 12, y: trailing.minY, width: trailing.width, height: trailing.height)
    let cell = try #require(view.cell(at: CGPoint(x: trailing.midX, y: trailing.midY)))
    history.selectAccessibleLine(cell.row)
    let targets = history.subviews.filter { $0.subviews.contains { $0 is any UITextSelectionHandleView } }
    #expect(targets.count == 2)
    func hit(_ point: CGPoint) -> UIView? { window.hitTest(history.convert(point, to: window), with: nil) }
    // The captured compile path ends after 37 cells on its second row. Also check
    // a selection ending directly at the button's original center.
    for (row, column) in [(cell.row + 1, 36), (cell.row, cell.column - 1)] {
        view.selection = .init(anchorRow: cell.row, anchorColumn: 0, headRow: row, headColumn: column)
        for corner in [trailing, leading] {
            #expect(targets.contains { !$0.isHidden && $0.frame.intersects(corner) })
        }
        let frame = latest.convert(latest.bounds, to: history)
        #expect(history.bounds.contains(frame))
        #expect(targets.allSatisfy { !$0.frame.intersects(frame) && hit($0.center) === $0 })
        let control = hit(CGPoint(x: frame.midX, y: frame.midY))
        #expect(control === latest || control?.isDescendant(of: latest) == true)
    }
    view.reducesMotion = true
    latest.sendActions(for: .touchUpInside)
    #expect(view.viewport.isAtLatest && latest.isHidden)
}

@MainActor
@Test func growingPhoneHistoryKeepsItsLiveOrScrolledPosition() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 402, height: 467))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let size = Terminal.Size(columns: 47, rows: 25)
    var terminal = Terminal(size: size)
    _ = terminal.write((1...8).map { "Old row \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    terminal.startNewShell(at: size)
    _ = terminal.write("new prompt\r\nfinal output\r\n".utf8)
    view.replaceDisplayedSnapshot(terminal.snapshot(), receivedAt: nil, keepingPreviousShell: true)

    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    let rowHeight = view.cellRect(row: 0, column: 0).height
    func resize(_ height: CGFloat, readingFromBottom offset: Int) {
        view.frame.size.height = height
        view.layoutIfNeeded()
        #expect(scroll.bounds.height == height)
        #expect(scroll.contentSize.height == height + CGFloat(view.historyCount) * rowHeight)
        #expect(scroll.contentOffset.y == CGFloat(view.historyCount - offset) * rowHeight)
    }
    resize(800, readingFromBottom: 0)
    resize(467, readingFromBottom: 0)
    view.setHistoryOffset(3)
    resize(800, readingFromBottom: 3)
}

/// A program that takes scrolling gets the scroll view's own pan and glide through an endless extent, so only a
/// person's swipe reaches it, and history comes back where the reader left it.
@MainActor
@Test func fullScreenProgramsTakeTheScrollViewsOwnPanAndGlide() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    fit(view, rows: 6)
    var terminal = Terminal(size: .init(columns: 24, rows: 6))
    _ = terminal.write((1...12).map { "Row \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    var sent: [String] = []
    view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let row = view.cellRect(row: 0, column: 0).height
    let reading = (scroll.contentSize, scroll.contentOffset)
    #expect(reading.1.y == CGFloat(view.historyCount) * row && scroll.showsVerticalScrollIndicator)

    _ = terminal.write("\u{1b}[?1049h".utf8)
    view.display(terminal)
    let rest = scroll.contentOffset.y
    #expect(rest >= 100_000 && scroll.contentSize.height - scroll.bounds.height - rest >= 100_000)
    #expect(!scroll.showsVerticalScrollIndicator)
    // UIKit's own moves, as when the layout changes, leave the program alone, and a resting scroll view
    // returns to the middle.
    scroll.contentOffset.y -= row * 3
    #expect(sent.isEmpty)
    history.synchronize()
    #expect(scroll.contentOffset.y == rest)

    _ = terminal.write("\u{1b}[?1049l".utf8)
    view.display(terminal)
    #expect(scroll.contentSize == reading.0 && scroll.contentOffset == reading.1)
    #expect(scroll.showsVerticalScrollIndicator)
}

/// A swipe in a full-screen program, or one that reports the mouse, begins through the scroll view's delegate and
/// reaches the program as a wheel's rows at the cell where the finger went down.
@MainActor
@Test(arguments: [("\u{1b}[?1049h", "\u{1b}[B\u{1b}[B"), ("\u{1b}[?1000h\u{1b}[?1006h", "\u{1b}[<65;5;3M\u{1b}[<65;5;3M")])
func swipesInProgramsThatTakeScrollingReachThem(modes: String, rows: String) throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    fit(view, rows: 6)
    var terminal = Terminal(size: .init(columns: 24, rows: 6))
    _ = terminal.write(modes.utf8)
    view.display(terminal)
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    var sent = ""
    view.onInput = { sent += String(decoding: terminal.encode($0), as: UTF8.self) }
    let cell = view.cellRect(row: 2, column: 4)
    // A finger moving up, toward newer lines.
    history.scrollViewWillBeginDragging(PannedScrollView(CGPoint(x: cell.midX, y: cell.midY), travel: -cell.height))
    scroll.contentOffset.y += 2 * cell.height
    #expect(sent == rows)
}

/// A program that starts taking scrolling while someone reads history leaves the history's extent and indicator
/// alone until the reader is back on the screen, and a keyboard taller than the pane never makes the extent shorter
/// than the pane.
@MainActor
@Test func historyKeepsItsExtentWhileSomeoneReadsIt() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let scroll = try #require(history.subviews.compactMap { $0 as? UIScrollView }.first)
    fit(view, rows: 6)
    var terminal = Terminal(size: .init(columns: 24, rows: 6))
    _ = terminal.write((1...12).map { "Row \($0)" }.joined(separator: "\r\n").utf8)
    view.display(terminal)
    view.setHistoryOffset(3)
    let reading = (scroll.contentSize, scroll.contentOffset)
    _ = terminal.write("\u{1b}[?1000h".utf8)
    view.display(terminal)
    #expect(scroll.contentSize == reading.0 && scroll.contentOffset == reading.1 && scroll.showsVerticalScrollIndicator)
    view.setHistoryOffset(0)
    #expect(!scroll.showsVerticalScrollIndicator)

    view.frame.size.height = 200
    view.layoutIfNeeded()
    view.display(Terminal(size: .init(columns: 24, rows: 6)))
    view.layoutViewport(height: 200, inset: 300)
    #expect(scroll.contentSize.height == scroll.bounds.height && scroll.contentInset.bottom == 0)
    #expect(scroll.contentOffset.y == 0)
}

/// VoiceOver's three-finger scroll pages a full-screen program and reads the page once the program redraws it.
@MainActor
@Test func voiceOverPagesFullScreenProgramsAndReadsTheirRedraw() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    view.layoutIfNeeded()
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    var terminal = Terminal(size: .init(columns: 24, rows: 6))
    _ = terminal.write("\u{1b}[?1049h\u{1b}[2;1Hpage one".utf8)
    view.display(terminal)
    var sent: [String] = []
    var read: [String] = []
    view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    view.onAccessibilityAnnouncement = { read.append($0) }

    #expect(history.accessibilityScroll(.down))
    #expect(sent == Array(repeating: "\u{1b}[B", count: 5))
    #expect(read.isEmpty)
    _ = terminal.write("\u{1b}[H\u{1b}[2Jpage two".utf8)
    view.display(terminal)
    #expect(read == ["page two"])

    sent = []
    _ = terminal.write("\u{1b}[?1000;1006h".utf8)
    view.display(terminal)
    #expect(history.accessibilityScroll(.up))
    #expect(sent == Array(repeating: "\u{1b}[<64;13;4M", count: 5))
    #expect(read == ["page two"] && view.viewport.isAtLatest)
}

/// A tap at one point, as UIKit hands it to the history's tap action.
private final class PointTap: UITapGestureRecognizer {
    let point: CGPoint
    init(_ point: CGPoint) {
        self.point = point
        super.init(target: nil, action: nil)
    }
    override func location(in view: UIView?) -> CGPoint { point }
}

/// A scroll view whose pan has a finger at one point that has moved, as UIKit hands it to the scroll view's delegate.
private final class PannedScrollView: UIScrollView {
    final class Pan: UIPanGestureRecognizer {
        let point: CGPoint
        let travel: CGFloat
        init(_ point: CGPoint, travel: CGFloat) {
            (self.point, self.travel) = (point, travel)
            super.init(target: nil, action: nil)
        }
        override func location(in view: UIView?) -> CGPoint { point }
        override func translation(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: travel) }
    }
    let pan: Pan
    init(_ point: CGPoint, travel: CGFloat) {
        pan = Pan(point, travel: travel)
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override var panGestureRecognizer: UIPanGestureRecognizer { pan }
}

/// A hover or a touch at one point, in one state, as UIKit hands it to the history's actions.
private final class PointGesture: UIHoverGestureRecognizer {
    let point: CGPoint
    let phase: UIGestureRecognizer.State
    init(_ point: CGPoint, _ phase: UIGestureRecognizer.State) {
        self.point = point
        self.phase = phase
        super.init(target: nil, action: nil)
    }
    override var state: UIGestureRecognizer.State {
        get { phase }
        set {}
    }
    override func location(in view: UIView?) -> CGPoint { point }
}

/// A tap on a link opens it and leaves the keyboard and selection alone, a finger on one keeps it pressed
/// wherever a pointer hovers, a tap beside it raises the keyboard, and a program that tracks taps still gets them.
@MainActor
@Test func phoneTapsOpenLinksOnlyOnTheirOwnCells() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    view.layoutIfNeeded()
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write("see \u{1B}]8;;https://example.com/docs\u{1B}\\the docs\u{1B}]8;;\u{1B}\\\r\nrun.log".utf8)
    view.display(terminal)
    var opened: [URL] = []
    var sent: [String] = []
    view.openURL = { opened.append($0) }
    view.onInput = { sent.append(String(decoding: terminal.encode($0), as: UTF8.self)) }
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    func tap(row: Int, column: Int) {
        let cell = view.cellRect(row: row, column: column)
        history.perform(#selector(PhoneHistoryScrollView.tapped(_:)), with: PointTap(CGPoint(x: cell.midX, y: cell.midY)))
    }

    view.selection = .init(anchorRow: 1, anchorColumn: 0, headRow: 1, headColumn: 2)
    tap(row: 0, column: 11)
    #expect(opened == [URL(string: "https://example.com/docs")!])
    #expect(!view.hasInputFocus && view.selection != nil && sent.isEmpty)
    tap(row: 0, column: 3)
    #expect(opened.count == 1 && view.hasInputFocus && view.selection == nil)

    func gesture(_ action: Selector, _ state: UIGestureRecognizer.State, row: Int, column: Int) {
        let cell = view.cellRect(row: row, column: column)
        history.perform(action, with: PointGesture(CGPoint(x: cell.midX, y: cell.midY), state))
    }
    let touched = #selector(PhoneHistoryScrollView.touchedLink(_:)), hovered = #selector(PhoneHistoryScrollView.hovered(_:))
    gesture(touched, .began, row: 0, column: 5)
    gesture(hovered, .changed, row: 1, column: 5)
    #expect(view.engagedLink?.mark == .pressed)
    gesture(hovered, .ended, row: 1, column: 5)
    #expect(view.engagedLink?.mark == .pressed)
    gesture(touched, .ended, row: 0, column: 5)
    #expect(view.engagedLink == nil && opened.count == 1)

    _ = terminal.write("\u{1B}[?1000;1006h".utf8)
    view.display(terminal)
    tap(row: 0, column: 5)
    #expect(opened.count == 1 && sent == ["\u{1B}[<0;6;1M", "\u{1B}[<0;6;1m"])
}

/// The Links rotor reads each visible link once in reading order, a wrapped link as one, and
/// activating one does what a tap does. A link that could launch an app shows an alert first, and stays
/// pressed under it.
@MainActor
@Test func phoneLinksReadInTheRotorAndExplainThemselvesInMenus() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    // UIKit presents an alert or a menu only from a view a view controller holds.
    let window = UIWindow(frame: view.frame)
    window.rootViewController = UIViewController()
    window.rootViewController?.view.addSubview(view)
    window.isHidden = false
    defer { window.isHidden = true }
    view.layoutIfNeeded()
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    _ = terminal.write("see \u{1B}]8;;https://example.com/docs\u{1B}\\the long docs\u{1B}]8;;\u{1B}\\\r\n".utf8)
    _ = terminal.write("\u{1B}]8;;file://devbox/tmp/run.log\u{1B}\\run.log\u{1B}]8;;\u{1B}\\".utf8)
    view.display(terminal)
    var opened: [URL] = []
    view.openURL = { opened.append($0) }
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let rotor = try #require(history.accessibilityCustomRotors?.first)
    #expect(rotor.systemRotorType == .link)
    func search(_ direction: UIAccessibilityCustomRotor.Direction, from item: NSObject?) -> UIAccessibilityElement? {
        let predicate = UIAccessibilityCustomRotorSearchPredicate()
        predicate.searchDirection = direction
        predicate.currentItem = UIAccessibilityCustomRotorItemResult(targetElement: item ?? history, targetRange: nil)
        return rotor.itemSearchBlock(predicate)?.targetElement as? UIAccessibilityElement
    }

    let docs = try #require(search(.next, from: nil))
    let log = try #require(search(.next, from: docs))
    #expect(search(.next, from: log) == nil)
    #expect(search(.previous, from: nil)?.accessibilityLabel == "run.log")
    #expect(search(.previous, from: log)?.accessibilityLabel == "the long docs")
    #expect(docs.accessibilityLabel == "the long docs" && docs.accessibilityHint == "https://example.com/docs")
    #expect(docs.accessibilityTraits == .link && log.accessibilityHint == "/tmp/run.log")
    #expect(docs.accessibilityFrameInContainerSpace == view.cellRect(row: 1, column: 0).union(view.cellRect(row: 0, column: 11)))
    #expect(docs.accessibilityActivate() && opened == [URL(string: "https://example.com/docs")!])

    // A file link shows an alert titled with its path, and stays pressed under it.
    #expect(log.accessibilityActivate() && opened.count == 1)
    #expect(view.engagedLink?.mark == .pressed)
    let alert = try #require(window.rootViewController?.presentedViewController as? UIAlertController)
    #expect(alert.title == "/tmp/run.log" && alert.preferredStyle == .alert)
    #expect(alert.actions.map(\.title) == ["Copy Path", "Cancel"])
    alert.dismiss(animated: false)

    let menus = try #require(history.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
    let beside = view.cellRect(row: 0, column: 2)
    #expect(history.contextMenuInteraction(menus, configurationForMenuAtLocation: CGPoint(x: beside.midX, y: beside.midY)) == nil)
    let onDocs = view.cellRect(row: 1, column: 1)
    let configuration = try #require(history.contextMenuInteraction(menus, configurationForMenuAtLocation: CGPoint(x: onDocs.midX, y: onDocs.midY)))

    // The link lifts alone, so the preview's margin can't show part of a neighboring glyph. Its cells stay
    // empty until the same copy has gone back to them.
    let lifted = try #require(history.contextMenuInteraction(menus, configuration: configuration,
                                                             highlightPreviewForItemWithIdentifier: configuration.identifier))
    let cells = docs.accessibilityFrameInContainerSpace
    #expect(lifted.view.bounds.size == cells.size && lifted.target.container === view)
    #expect(lifted.target.center == CGPoint(x: cells.midX, y: cells.midY))
    history.contextMenuInteraction(menus, willDisplayMenuFor: configuration, animator: nil)
    #expect(view.engagedLink?.mark == .lifted)
    let returning = try #require(history.contextMenuInteraction(menus, configuration: configuration,
                                                                dismissalPreviewForItemWithIdentifier: configuration.identifier))
    #expect(returning.view === lifted.view && returning.target.center == lifted.target.center)
    history.contextMenuInteraction(menus, willEndFor: configuration, animator: nil)
    #expect(view.engagedLink == nil)

    // A terminal that has left the screen has nothing to show an alert from, so its link stays at rest.
    view.removeFromSuperview()
    #expect(log.accessibilityActivate() && view.engagedLink == nil)
}

/// Each letter typed in the find navigator finds from the newest match without stepping, the navigator's up arrow
/// goes up to the next match, and output keeps the count right. Ending find selects the current match quietly and
/// gives the terminal back the keyboard the navigator's field had.
@MainActor
@Test func phoneFindNavigatorFindsAsThePersonTypesAndGoesUpTheScreen() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    window.makeKeyAndVisible()
    var terminal = Terminal(size: .init(columns: 12, rows: 4))
    // The first error is far up in history, out of the canvas.
    _ = terminal.write(("error one\r\n" + String(repeating: "ok\r\n", count: 60) + "error two").utf8)
    view.display(terminal)
    let navigator = view.findNavigator
    let session = try #require(navigator.findInteraction(navigator.interaction, sessionFor: view))
    navigator.present()
    for query in ["e", "er", "error"] {
        session.performSearch(query: query, options: nil)
        session.highlightNextResult(in: .forward)
    }
    #expect(session.resultCount == 2 && session.highlightedResultIndex == 0 && view.viewport.isAtLatest)
    session.highlightNextResult(in: .backward)
    #expect(session.highlightedResultIndex == 1 && !view.viewport.isAtLatest)
    // Presenting the navigator again enters the same query, which keeps the current match.
    session.performSearch(query: "error", options: nil)
    session.highlightNextResult(in: .forward)
    #expect(session.highlightedResultIndex == 1)
    _ = terminal.write("\r\nerror three".utf8)
    view.display(terminal)
    #expect(session.resultCount == 3 && session.highlightedResultIndex == 2)

    navigator.findInteraction(navigator.interaction, didEnd: session)
    #expect(view.selection?.anchorRow == 0 && view.selectedText == "error")
    #expect(view.viewport.matches.isEmpty && view.hasInputFocus)
    let handles = view.historyScrollView.subviews.flatMap(\.subviews).filter { $0 is any UITextSelectionHandleView }
    #expect(handles.allSatisfy { $0.superview?.isHidden != false })
}

/// The edit menu offers Find Selection for a selection on one line, and ⌘E makes it the query. A selection across
/// lines can't be a query.
@MainActor
@Test func phoneEditMenuAndUseSelectionFindTheSelection() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("Error\r\nerror\r\nERROR".utf8)
    view.display(terminal)
    let edit = try #require(view.historyScrollView.interactions.compactMap { $0 as? UIEditMenuInteraction }.first)
    func offersFind() -> Bool {
        let menu = edit.delegate?.editMenuInteraction?(edit, menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
                                                       suggestedActions: [])
        return menu?.children.contains { $0.title == "Find Selection" } == true
    }
    // The terminal answers find's actions from its input's responder chain.
    func answers(_ action: Selector) -> Bool { view.phoneInput.target(forAction: action, withSender: nil) as? UIView === view }
    let useSelection = #selector(UIResponderStandardEditActions.useSelectionForFind(_:))
    #expect(!offersFind() && !answers(useSelection))
    #expect(answers(#selector(UIResponderStandardEditActions.find(_:))))

    view.selectWord(row: 1, column: 1)
    #expect(offersFind() && answers(useSelection))
    view.useSelectionForFind(nil)
    #expect(view.findNavigator.interaction.searchText == "error" && view.viewport.matches.isEmpty)

    view.selection = Selection(anchorRow: 0, anchorColumn: 0, headRow: 1, headColumn: 2)
    #expect(!offersFind() && !answers(useSelection))
}
#endif
