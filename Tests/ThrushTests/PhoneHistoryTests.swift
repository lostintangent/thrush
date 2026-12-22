#if os(iOS)
import Testing
import ThrushFixtures
import ThrushCore
@testable import Thrush
import UIKit

/// Fresh bytes should preserve what a reader scrolled back to.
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

    view.setHistoryOffset(3)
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
    #expect(view.viewport.shown.last?.text == "Row 7")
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
        _ = view.phoneInput.perform(command.action, with: command)
    }
    try press(UIKeyCommand.inputPageUp)
    #expect(!view.viewport.isAtLatest)
    try press(UIKeyCommand.inputPageDown)
    #expect(view.viewport.isAtLatest && sent == 0)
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
    let cell = view.cellRect(.init(row: 2, column: 4))
    // A finger moving up, toward newer lines.
    history.scrollViewWillBeginDragging(PannedScrollView(CGPoint(x: cell.midX, y: cell.midY), travel: -cell.height))
    scroll.contentOffset.y += 2 * cell.height
    #expect(sent == rows)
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

/// A tap on a link opens it and leaves the keyboard and selection alone, a tap beside it raises the keyboard, and a
/// program that tracks taps still gets them.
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
        let cell = view.cellRect(.init(row: row, column: column))
        history.perform(#selector(PhoneHistoryScrollView.tapped(_:)), with: PointTap(CGPoint(x: cell.midX, y: cell.midY)))
    }

    view.selection = .init(anchor: .init(row: 1, column: 0), head: .init(row: 1, column: 2))
    tap(row: 0, column: 11)
    #expect(opened == [URL(string: "https://example.com/docs")!])
    #expect(!view.hasInputFocus && view.selection != nil && sent.isEmpty)
    tap(row: 0, column: 3)
    #expect(opened.count == 1 && view.hasInputFocus && view.selection == nil)

    _ = terminal.write("\u{1B}[?1000;1006h".utf8)
    view.display(terminal)
    tap(row: 0, column: 5)
    #expect(opened.count == 1 && sent == ["\u{1B}[<0;6;1M", "\u{1B}[<0;6;1m"])
}

/// A tap on the line typed at a prompt that marks its end raises the keyboard and walks the shell's cursor there, as a
/// tap in a text field places its caret.
@MainActor
@Test func phoneTapOnTheCommandLineWalksTheShellsCursor() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    view.layoutIfNeeded()
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write("$ \u{1B}]133;B\u{7}echo hi".utf8)
    view.display(terminal)
    var sent = ""
    view.onInput = { sent += String(decoding: terminal.encode($0), as: UTF8.self) }
    let history = try #require(view.subviews.compactMap { $0 as? PhoneHistoryScrollView }.first)
    let cell = view.cellRect(.init(row: 0, column: 3))
    history.perform(#selector(PhoneHistoryScrollView.tapped(_:)), with: PointTap(CGPoint(x: cell.midX, y: cell.midY)))
    #expect(view.hasInputFocus && sent == String(repeating: "\u{1B}[D", count: 6))
}

/// A tapped link that could launch an app shows an alert first and stays pressed under it. A link's menu lifts it alone.
@MainActor
@Test func phoneLinksExplainThemselvesInMenus() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
    // UIKit presents an alert or a menu only from a view a view controller holds.
    let window = testWindow(view.frame)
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
    func tapLog() {
        let cell = view.cellRect(.init(row: 2, column: 1))
        history.perform(#selector(PhoneHistoryScrollView.tapped(_:)), with: PointTap(CGPoint(x: cell.midX, y: cell.midY)))
    }

    // A file link shows an alert titled with its path, and stays pressed under it.
    tapLog()
    #expect(opened.isEmpty && view.viewport.engagedLink?.mark == .pressed)
    let alert = try #require(window.rootViewController?.presentedViewController as? UIAlertController)
    #expect(alert.title == "/tmp/run.log" && alert.preferredStyle == .alert)
    #expect(alert.actions.map(\.title) == ["Copy Path", "Cancel"])
    alert.dismiss(animated: false)

    let menus = try #require(history.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
    let beside = view.cellRect(.init(row: 0, column: 2))
    #expect(history.contextMenuInteraction(menus, configurationForMenuAtLocation: CGPoint(x: beside.midX, y: beside.midY)) == nil)
    let onDocs = view.cellRect(.init(row: 1, column: 1))
    let configuration = try #require(history.contextMenuInteraction(menus, configurationForMenuAtLocation: CGPoint(x: onDocs.midX, y: onDocs.midY)))

    // The link lifts alone, so the preview's margin can't show part of a neighboring glyph. Its cells stay
    // empty until the same copy has gone back to them.
    let lifted = try #require(history.contextMenuInteraction(menus, configuration: configuration,
                                                             highlightPreviewForItemWithIdentifier: configuration.identifier))
    let cells = view.cellRect(.init(row: 1, column: 0)).union(view.cellRect(.init(row: 0, column: 11)))
    #expect(lifted.view.bounds.size == cells.size && lifted.target.container === view)
    #expect(lifted.target.center == CGPoint(x: cells.midX, y: cells.midY))
    history.contextMenuInteraction(menus, willDisplayMenuFor: configuration, animator: nil)
    #expect(view.viewport.engagedLink?.mark == .lifted)
    let returning = try #require(history.contextMenuInteraction(menus, configuration: configuration,
                                                                dismissalPreviewForItemWithIdentifier: configuration.identifier))
    #expect(returning.view === lifted.view && returning.target.center == lifted.target.center)
    history.contextMenuInteraction(menus, willEndFor: configuration, animator: nil)
    #expect(view.viewport.engagedLink == nil)

    // A terminal that has left the screen has nothing to show an alert from, so its link stays at rest.
    view.removeFromSuperview()
    tapLog()
    #expect(view.viewport.engagedLink == nil)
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
    #expect(view.selection?.anchor.row == 0 && view.selectedText == "error")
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

    view.selection = Selection(anchor: .init(row: 1, column: 0), head: .init(row: 1, column: 4))
    #expect(offersFind() && answers(useSelection))
    view.useSelectionForFind(nil)
    #expect(view.findNavigator.interaction.searchText == "error" && view.viewport.matches.isEmpty)

    view.selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 1, column: 2))
    #expect(!offersFind() && !answers(useSelection))
}
#endif
