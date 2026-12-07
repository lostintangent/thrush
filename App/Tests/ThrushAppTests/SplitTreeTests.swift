import AppKit
import Foundation
import Testing
import Thrush
@testable import ThrushApp

struct SplitTreeTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()
    let bounds = CGRect(x: 0, y: 0, width: 801, height: 600)

    @Test func splittingBesideASplitOnItsOwnAxisHalvesItsShare() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .horizontal)
        #expect(tree.root == .stack(.horizontal, [
            .init(node: .split(a), share: 0.5), .init(node: .split(b), share: 0.25), .init(node: .split(c), share: 0.25),
        ]))
        tree.insert(d, beside: a, on: .horizontal, after: false)
        #expect(tree.splits == [d, a, b, c])
    }

    @Test func splittingAcrossAStackNestsTheSplit() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        #expect(tree.root == .stack(.horizontal, [
            .init(node: .split(a), share: 0.5),
            .init(node: .stack(.vertical, [.init(node: .split(b), share: 0.5), .init(node: .split(c), share: 0.5)]),
                  share: 0.5),
        ]))
    }

    @Test func closingASplitSharesItsSpaceAndKeepsStacksAlternating() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        tree.insert(d, beside: c, on: .horizontal)
        // a | (b / (c | d)): closing b leaves c | d inside the row, which joins it.
        let removedB = tree.remove(b)
        #expect(removedB)
        #expect(tree.root == .stack(.horizontal, [
            .init(node: .split(a), share: 0.5), .init(node: .split(c), share: 0.25), .init(node: .split(d), share: 0.25),
        ]))
        let removedA = tree.remove(a)
        #expect(removedA)
        #expect(tree.root == .stack(.horizontal, [.init(node: .split(c), share: 0.5), .init(node: .split(d), share: 0.5)]))
        let removedC = tree.remove(c)
        #expect(removedC)
        #expect(tree.root == .split(d))
        let removedD = tree.remove(d)
        #expect(!removedD)
        #expect(tree.root == .split(d))
    }

    @Test func framesFallOnWholePointsAndFillTheBounds() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .horizontal)
        tree.insert(d, beside: c, on: .vertical)
        let frames = tree.frames(in: bounds, spacing: 1)
        #expect(frames.splits[a] == CGRect(x: 0, y: 0, width: 400, height: 600))
        #expect(frames.splits[b] == CGRect(x: 401, y: 0, width: 199, height: 600))
        #expect(frames.splits[c] == CGRect(x: 601, y: 0, width: 200, height: 300))
        #expect(frames.splits[d] == CGRect(x: 601, y: 300 + 1, width: 200, height: 299))
        #expect(frames.dividers == [
            .init(axis: .horizontal, next: b): CGRect(x: 400, y: 0, width: 1, height: 600),
            .init(axis: .horizontal, next: c): CGRect(x: 600, y: 0, width: 1, height: 600),
            .init(axis: .vertical, next: d): CGRect(x: 601, y: 300, width: 200, height: 1),
        ])
    }

    @Test func aDividerKeepsItsNameWhenSplitsOpenAndCloseAroundIt() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        let divider = SplitTree.Divider(axis: .horizontal, next: b)
        tree.insert(c, beside: a, on: .vertical)
        tree.insert(d, beside: b, on: .horizontal)
        #expect(tree.frames(in: bounds, spacing: 1).dividers[divider] != nil)
        tree.remove(c)
        #expect(tree.frames(in: bounds, spacing: 1).dividers[divider] != nil)
    }

    @Test func draggingADividerStopsAtTheLeastSizeOfEachSide() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        tree.insert(d, beside: c, on: .horizontal)
        let divider = SplitTree.Divider(axis: .horizontal, next: b)
        tree.move(divider, by: 100, in: bounds, spacing: 1, minimum: 50)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 500)
        // b's side holds c | d, so it needs two splits and a divider.
        tree.move(divider, by: 1000, in: bounds, spacing: 1, minimum: 50)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 699)
        tree.move(divider, by: -1000, in: bounds, spacing: 1, minimum: 50)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 50)
    }

    @Test func aDividerNearAnEvenDivisionHoldsThere() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        let divider = SplitTree.Divider(axis: .horizontal, next: b)
        tree.move(divider, by: 100, in: bounds, spacing: 1, minimum: 50)
        #expect(!tree.halves(divider))
        let start = tree
        tree.move(divider, by: -94, in: bounds, spacing: 1, minimum: 50, snap: 8)
        #expect(tree.halves(divider))
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 400)
        tree = start
        tree.move(divider, by: -94, in: bounds, spacing: 1, minimum: 50)
        #expect(!tree.halves(divider))
        tree.move(divider, by: -50, in: bounds, spacing: 1, minimum: 50, snap: 8)
        #expect(!tree.halves(divider))
    }

    @MainActor @Test func reopeningASplitBringsBackTheTreeItClosedFromUnlessTheTabChanged() {
        let splits = [a, b, c, d].map { id in
            Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
        }
        let tab = Tab(splits[0])
        tab.insert(splits[1], beside: a, on: .horizontal)
        tab.insert(splits[2], beside: b, on: .vertical)
        let tree = tab.tree
        #expect(tab.remove(a) === splits[0])
        #expect(tab.reopen(splits[0], from: tree))
        #expect(tab.tree == tree)
        #expect(tab.focus == a)

        // Once the tab changes, the split opens beside the one that took its space.
        _ = tab.remove(a)
        tab.insert(splits[3], beside: c, on: .horizontal)
        #expect(tab.reopen(splits[0], from: tree))
        #expect(tab.tree.root == .stack(.vertical, [
            .init(node: .stack(.horizontal, [.init(node: .split(a), share: 0.5), .init(node: .split(b), share: 0.5)]),
                  share: 0.5),
            .init(node: .stack(.horizontal, [.init(node: .split(c), share: 0.5), .init(node: .split(d), share: 0.5)]),
                  share: 0.5),
        ]))

        // With that one gone too, it has nowhere to go back to.
        _ = tab.remove(a)
        _ = tab.remove(b)
        #expect(!tab.reopen(splits[0], from: tree))
        #expect(tab.splits[a] == nil)
    }

    @Test func eveningAStackGivesEachPartTheSameShare() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .horizontal)
        tree.even(.init(axis: .horizontal, next: c))
        #expect(tree.root == .stack(.horizontal, [a, b, c].map { .init(node: .split($0), share: 1.0 / 3) }))
    }

    @Test func movingASplitClosesItWhereItWasAndOpensItOnTheTargetsEdge() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .horizontal)
        tree.move(a, onto: c, at: .up)
        #expect(tree.root == .stack(.horizontal, [
            .init(node: .split(b), share: 0.5),
            .init(node: .stack(.vertical, [.init(node: .split(a), share: 0.5), .init(node: .split(c), share: 0.5)]),
                  share: 0.5),
        ]))
        tree.move(a, onto: b, at: .left)
        #expect(tree.splits == [a, b, c])
        tree.move(a, onto: a, at: .right)
        #expect(tree.splits == [a, b, c])
    }

    @Test func aDropTakesTheEdgeWhoseThirdHoldsItAndNoneInTheMiddle() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        let frames = tree.frames(in: CGRect(x: 0, y: 0, width: 600, height: 300), spacing: 0)
        func edge(_ x: CGFloat, _ y: CGFloat) -> String? {
            frames.edge(at: CGPoint(x: x, y: y)).map { "\($0.split == a ? "a" : "b") \($0.edge.map { "\($0)" } ?? "middle")" }
        }
        #expect(edge(20, 150) == "a left")
        #expect(edge(280, 150) == "a right")
        #expect(edge(150, 150) == "a middle")
        #expect(edge(30, 20) == "a up")
        #expect(edge(450, 280) == "b down")
        #expect(edge(700, 10) == nil)
        #expect(SplitTree.half(of: frames.splits[b]!, toward: .right) == CGRect(x: 450, y: 0, width: 150, height: 300))
        #expect(SplitTree.half(of: frames.splits[b]!, toward: .down) == CGRect(x: 300, y: 150, width: 300, height: 150))
    }

    @MainActor @Test func aDropTakesAnEdgeOnlyWhereItRearrangesTheSplitsAndShrinksNoneBelowTheLeast() {
        let names = [a: "a", b: "b", c: "c", d: "d"]
        // a | b | c | d, each column 225 points wide.
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .horizontal)
        tree.insert(d, beside: c, on: .horizontal)
        tree.even(.init(axis: .horizontal, next: b))
        var bounds = CGRect(x: 0, y: 0, width: 903, height: 600)
        func edge(_ id: UUID, _ x: CGFloat, _ y: CGFloat) -> String? {
            SplitsView.edge(for: id, at: CGPoint(x: x, y: y), in: tree, bounds: bounds).map { "\(names[$0.split]!) \($0.edge)" }
        }
        #expect(edge(a, 100, 300) == nil)
        #expect(edge(a, 340, 300) == nil)
        // Either side of a and b's divider leaves them as they are.
        #expect(edge(b, 200, 300) == nil)
        #expect(edge(a, 240, 300) == nil)
        #expect(edge(a, 340, 120) == "b up")
        #expect(edge(a, 790, 570) == "d down")
        // Halving d would leave it and a 150 points wide.
        #expect(edge(a, 880, 300) == nil)

        // a / (b | c), where a is already shorter than four rows below the strip.
        tree = SplitTree(a)
        tree.insert(b, beside: a, on: .vertical)
        tree.insert(c, beside: b, on: .horizontal)
        bounds = CGRect(x: 0, y: 0, width: 901, height: 220)
        #expect(edge(c, 30, 165) == "b left")
        // Above b, c and b would each be a quarter of the height.
        #expect(edge(c, 225, 120) == nil)
    }

    @MainActor @Test func aClickFocusesTheSplitUnderItButNotFromTheStripOrADividersHandle() {
        // a | (b / c), with the divider between a and b at x 450 and the one between b and c at y 300.
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        let bounds = CGRect(x: 0, y: 0, width: 901, height: 601)
        func split(_ x: CGFloat, _ y: CGFloat) -> UUID? { SplitsView.split(at: CGPoint(x: x, y: y), in: tree, bounds: bounds) }
        #expect(split(200, 300) == a)
        #expect(split(700, 450) == c)
        #expect(split(200, 30) == nil)
        // The column's handle reaches 4 points to each side of its line, over both splits' edges.
        #expect(split(446, 150) == nil)
        #expect(split(451, 150) == nil)
        #expect(split(445, 150) == a)
        #expect(split(456, 150) == b)
        #expect(split(700, 304) == nil)
        #expect(split(700, 306) == c)
        // Where the row's divider ends at the column's, a 15 point square takes the click.
        #expect(split(444, 296) == nil)
        #expect(split(444, 290) == a)
    }

    @Test func dividersMeetWhereOneEndsAtAnotherAndFourSplitsMeetAtOneCorner() {
        // a | (b / c): the row's divider ends at the column's.
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        let bounds = CGRect(x: 0, y: 0, width: 901, height: 601)
        let column = SplitTree.Divider(axis: .horizontal, next: b), row = SplitTree.Divider(axis: .vertical, next: c)
        #expect(tree.frames(in: bounds, spacing: 1).corners == [.init(across: column, ending: [row]): CGPoint(x: 450.5, y: 300.5)])
        // (a | b) / (c | d): both columns' dividers end at the row's from either side, so one corner moves all three.
        tree = SplitTree(a)
        tree.insert(c, beside: a, on: .vertical)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(d, beside: c, on: .horizontal)
        let corners = tree.frames(in: bounds, spacing: 1).corners
        #expect(corners.count == 1)
        #expect(corners.values.first == CGPoint(x: 450.5, y: 300.5))
        #expect(Set(corners.keys.first?.dividers ?? []) == [
            .init(axis: .vertical, next: c), .init(axis: .horizontal, next: b), .init(axis: .horizontal, next: d),
        ])
    }

    @Test func aDragWhereDividersMeetMovesEachAlongItsOwnAxisAndHoldsEachOnItsOwn() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        let bounds = CGRect(x: 0, y: 0, width: 901, height: 601)
        let column = SplitTree.Divider(axis: .horizontal, next: b), row = SplitTree.Divider(axis: .vertical, next: c)
        func minimum(_ axis: SplitTree.Axis) -> CGFloat { axis == .horizontal ? 100 : 50 }
        tree.move([column, row], by: CGSize(width: 100, height: -100), in: bounds, spacing: 1, minimum: minimum)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 550)
        #expect(tree.frames(in: bounds, spacing: 1).splits[b]?.height == 200)
        // The column lands 4 points from halving and holds there, while the row lands 20 past and doesn't.
        let start = tree
        tree.move([column, row], by: CGSize(width: -96, height: 120), in: bounds, spacing: 1, minimum: minimum, snap: 8)
        #expect(tree.halves(column))
        #expect(!tree.halves(row))
        #expect(tree.frames(in: bounds, spacing: 1).splits[b]?.height == 320)
        tree = start
        tree.move([column, row], by: CGSize(width: -1000, height: -1000), in: bounds, spacing: 1, minimum: minimum)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.width == 100)
        #expect(tree.frames(in: bounds, spacing: 1).splits[b]?.height == 50)
    }

    @Test func theSplitsAlongTheTopKeepTheirFloorBelowWhatCoversThem() {
        var tree = SplitTree(a)
        tree.insert(c, beside: a, on: .vertical)
        tree.insert(b, beside: a, on: .horizontal)
        let row = SplitTree.Divider(axis: .vertical, next: c)
        tree.move(row, by: -1000, in: bounds, spacing: 1, minimum: 50, covered: 52)
        #expect(tree.frames(in: bounds, spacing: 1).splits[a]?.height == 102)
        #expect(tree.frames(in: bounds, spacing: 1).splits[b]?.height == 102)
        tree.move(row, by: 1000, in: bounds, spacing: 1, minimum: 50, covered: 52)
        #expect(tree.frames(in: bounds, spacing: 1).splits[c]?.height == 50)
    }

    @MainActor @Test func theFocusFollowsTheKeyboardIntoTheSelectedTabsSplits() async throws {
        func terminal(_ id: UUID) -> Split {
            Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
        }
        // The hidden tab's splits sit right where the selected tab's do.
        let tab = Tab(terminal(a)), hidden = Tab(terminal(c))
        tab.insert(terminal(b), beside: a, on: .horizontal)
        hidden.insert(terminal(d), beside: c, on: .horizontal)
        let window = Window(tabs: [tab, hidden])
        window.selection = tab.id
        let controller = WindowController(window: window)
        let nsWindow = try #require(controller.window)
        let content = try #require(nsWindow.contentView)
        func settles(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
            return condition()
        }
        let left = CGPoint(x: content.frame.width / 4, y: content.frame.height / 3)
        #expect(await settles { (nsWindow.firstResponder as? NSView).map { $0.convert($0.bounds, to: nil).minX } ?? 0 > left.x * 2 })
        var shown = content.hitTest(left)
        while let view = shown, !view.acceptsFirstResponder { shown = view.superview }
        let visible = try #require(shown)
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
        nsWindow.close()
    }

    @MainActor @Test func theSplitTakingAClosingSplitsSpaceTakesTheKeyboardAsTheyMove() async throws {
        func terminal(_ id: UUID) -> Split {
            Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
        }
        // The hidden tab's split sits right where the one left behind starts.
        let tab = Tab(terminal(a)), hidden = Tab(terminal(c))
        tab.insert(terminal(b), beside: a, on: .horizontal)
        let window = Window(tabs: [tab, hidden])
        window.selection = tab.id
        let controller = WindowController(window: window)
        let nsWindow = try #require(controller.window)
        let content = try #require(nsWindow.contentView)
        func settles(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
            return condition()
        }
        func keyboard(at x: CGFloat) -> NSView? {
            var view = content.hitTest(CGPoint(x: x, y: content.frame.height / 3))
            while let candidate = view, !candidate.acceptsFirstResponder { view = candidate.superview }
            return view
        }
        #expect(await settles { (nsWindow.firstResponder as? NSView).map { $0.convert($0.bounds, to: nil).minX } ?? 0 > 0 })
        let left = try #require(keyboard(at: content.frame.width / 4))
        let closing = try #require(keyboard(at: content.frame.width * 3 / 4))
        #expect(nsWindow.firstResponder === closing)

        _ = tab.remove(b)
        #expect(await settles { nsWindow.firstResponder === left })
        // The closing split's canvas stays until its neighbor has crossed it, unless motion is reduced.
        #expect(closing.window === nsWindow || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        nsWindow.close()
    }

    @Test func focusMovesToTheNearestSplitItOverlapsMost() {
        // a | (b / (c | d))
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        tree.insert(d, beside: c, on: .horizontal)
        #expect(tree.neighbor(of: a, toward: .right) == b)
        #expect(tree.neighbor(of: a, toward: .left) == nil)
        #expect(tree.neighbor(of: d, toward: .left) == c)
        #expect(tree.neighbor(of: c, toward: .left) == a)
        #expect(tree.neighbor(of: d, toward: .up) == b)
        #expect(tree.neighbor(of: b, toward: .down) == c)
    }
}
