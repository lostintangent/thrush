import AppKit
import Testing
import Thrush
@testable import ThrushApp

/// The window gives the keyboard to the split its tab focuses, and the focus follows the keyboard back.
@MainActor struct FocusTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    @Test func theFocusFollowsTheKeyboardIntoTheSelectedTabsSplits() async throws {
        // The hidden tab's splits sit right where the selected tab's do.
        let tab = Tab(terminal(a)), hidden = Tab(terminal(c))
        tab.insert(terminal(b), beside: a, on: .horizontal)
        hidden.insert(terminal(d), beside: c, on: .horizontal)
        let window = Window(tabs: [tab, hidden])
        window.selection = tab.id
        let controller = WindowController(window: window)
        let nsWindow = try #require(controller.window)
        let content = try #require(nsWindow.contentView)
        let left = CGPoint(x: content.frame.width / 4, y: content.frame.height / 3)
        #expect(await settles { (nsWindow.firstResponder as? NSView).map { $0.convert($0.bounds, to: nil).minX } ?? 0 > left.x * 2 })
        let visible = try #require(keyboard(at: left, in: content))
        func keyboards(_ view: NSView) -> [NSView] {
            (view.acceptsFirstResponder && view.convert(view.bounds, to: nil).contains(left) ? [view] : [])
                + view.subviews.flatMap(keyboards)
        }
        func hiddenKeyboard() -> NSView? {
            keyboards(content).first { $0 !== visible && !$0.isDescendant(of: visible) && !visible.isDescendant(of: $0) }
        }
        // The hidden tab joins the window a turn after the selected one.
        #expect(await settles { hiddenKeyboard() != nil })
        let behind = try #require(hiddenKeyboard())

        nsWindow.makeFirstResponder(behind)
        #expect(tab.focus == b)
        nsWindow.makeFirstResponder(visible)
        #expect(tab.focus == a)
        #expect(hidden.focus == d)

        // On its way to a split, the keyboard goes elsewhere only with a click.
        tab.focus = b
        controller.focus(b)
        nsWindow.makeFirstResponder(visible)
        #expect(tab.focus == b)
        controller.followKeyboard(onClick: true)
        #expect(tab.focus == a)
        try await Task.sleep(for: .milliseconds(100))
        #expect(nsWindow.firstResponder === visible)
        nsWindow.close()
    }

    @Test func theSplitTakingAClosingSplitsSpaceTakesTheKeyboardAsTheyMove() async throws {
        // The hidden tab's split sits right where the one left behind starts.
        let tab = Tab(terminal(a)), hidden = Tab(terminal(c))
        tab.insert(terminal(b), beside: a, on: .horizontal)
        let window = Window(tabs: [tab, hidden])
        window.selection = tab.id
        let controller = WindowController(window: window)
        let nsWindow = try #require(controller.window)
        let content = try #require(nsWindow.contentView)
        func keyboard(at x: CGFloat) -> NSView? { self.keyboard(at: CGPoint(x: x, y: content.frame.height / 3), in: content) }
        #expect(await settles { (nsWindow.firstResponder as? NSView).map { $0.convert($0.bounds, to: nil).minX } ?? 0 > 0 })
        let left = try #require(keyboard(at: content.frame.width / 4))
        let closing = try #require(keyboard(at: content.frame.width * 3 / 4))
        #expect(nsWindow.firstResponder === closing)

        _ = tab.remove(b)
        #expect(await settles { nsWindow.firstResponder === left })
        // The closing split's canvas stays until its neighbor has crossed it, unless motion is reduced.
        #expect(closing.window === nsWindow || Motion.reducesMotion)
        nsWindow.close()
    }

    private func terminal(_ id: UUID) -> Split {
        Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
    }

    private func settles(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }

    /// The view on top at a point in the window that takes the keyboard.
    private func keyboard(at point: CGPoint, in content: NSView) -> NSView? {
        var view = content.hitTest(point)
        while let candidate = view, !candidate.acceptsFirstResponder { view = candidate.superview }
        return view
    }
}
