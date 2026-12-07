import Foundation
import SwiftUI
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

    /// A pointer within a divider's reach lights it, one just past it lights nothing, and one on the square where
    /// dividers meet lights them all.
    @MainActor @Test func aPointerLightsTheDividersItCouldDrag() throws {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        let frames = tree.frames(in: bounds, spacing: 1)
        let column = try #require(frames.dividers.first { $0.key.axis == .horizontal })
        let row = try #require(frames.dividers.first { $0.key.axis == .vertical })
        let y = (row.value.maxY + bounds.maxY) / 2
        #expect(SplitsView.dividers(at: CGPoint(x: column.value.midX + 4, y: y), in: frames) == [column.key])
        #expect(SplitsView.dividers(at: CGPoint(x: column.value.midX + 6, y: y), in: frames).isEmpty)
        #expect(SplitsView.dividers(at: CGPoint(x: row.value.midX, y: row.value.midY - 4), in: frames) == [row.key])
        #expect(SplitsView.dividers(at: CGPoint(x: column.value.midX + 5, y: row.value.midY), in: frames)
            == [column.key, row.key])
    }

    /// A divider's end at the window's edge stops short, and one that meets another divider joins it.
    @Test func aDividerJoinsOnlyTheDividersItMeets() throws {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        let frames = tree.frames(in: bounds, spacing: 1)
        let column = try #require(frames.dividers.keys.first { $0.axis == .horizontal })
        let row = try #require(frames.dividers.keys.first { $0.axis == .vertical })
        #expect(frames.joins(column) == (false, false))
        #expect(frames.joins(row) == (true, false))
        tree.insert(d, beside: a, on: .vertical)
        let four = tree.frames(in: bounds, spacing: 1)
        #expect(four.dividers.keys.filter { $0.axis == .vertical }.allSatisfy { four.joins($0) != (false, false) })
    }

    /// Toward an end that stops short, the line and the glass under it fade out together into the canvas, with no
    /// step where the canvas starts to fill the point between canvases.
    @MainActor @Test func aDividersEndFadesWithTheGlassUnderIt() throws {
        let length: CGFloat = 100, joins = (start: true, end: false)
        let view = ZStack {
            // The window's glass, the canvas that fills the point between canvases, and the hairline over them.
            Color(white: 0.1)
            Color(white: 0.6)
                .mask(DividerHandle.strength(along: 0...length, of: length, isColumn: true, joins: joins, inverted: true))
            Color(white: 1, opacity: 0.5)
                .mask(DividerHandle.strength(along: 0...length, of: length, isColumn: true, joins: joins))
        }
        .frame(width: 1, height: length)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var pixels = [UInt8](repeating: 0, count: Int(length) * 4)
        let context = try #require(CGContext(data: &pixels, width: 1, height: Int(length), bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: length))
        let rows = (0..<Int(length)).map { Int(pixels[$0 * 4]) }
        // The line at full strength over the glass, and only canvas past the end.
        #expect(abs(rows[0] - rows[30]) <= 2)
        #expect(abs(rows[0] - rows[Int(length) - 1]) > 8)
        #expect(zip(rows, rows.dropFirst()).allSatisfy { abs($0 - $1) <= 4 }, "\(rows)")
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

    /// Another tab's splits land on an edge arranged as they were, in half the split's space, and a row of them
    /// dropped beside a split in a row joins that row.
    @Test func anotherTabsSplitsLandOnAnEdgeArrangedAsTheyWere() {
        var other = SplitTree(c)
        other.insert(d, beside: c, on: .horizontal)
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        var row = tree
        row.move(other, onto: b, at: .right)
        #expect(row.root == .stack(.horizontal, [
            .init(node: .split(a), share: 0.5), .init(node: .split(b), share: 0.25),
            .init(node: .split(c), share: 0.125), .init(node: .split(d), share: 0.125),
        ]))
        tree.move(other, onto: b, at: .down)
        #expect(tree.root == .stack(.horizontal, [
            .init(node: .split(a), share: 0.5),
            .init(node: .stack(.vertical, [.init(node: .split(b), share: 0.5), .init(node: other.root, share: 0.5)]),
                  share: 0.5),
        ]))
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
            SplitsView.edge(for: SplitTree(id), at: CGPoint(x: x, y: y), in: tree, bounds: bounds)
                .map { "\(names[$0.split]!) \($0.edge)" }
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
        // Another tab's split can take b's lower half, but its row of two would be two columns 112 points wide.
        let (e, f) = (UUID(), UUID())
        var row = SplitTree(e)
        row.insert(f, beside: e, on: .horizontal)
        #expect(SplitsView.edge(for: SplitTree(e), at: CGPoint(x: 340, y: 570), in: tree, bounds: bounds)?.split == b)
        #expect(SplitsView.edge(for: row, at: CGPoint(x: 340, y: 570), in: tree, bounds: bounds) == nil)

        // a / (b | c), where a is already shorter than four rows below the strip.
        tree = SplitTree(a)
        tree.insert(b, beside: a, on: .vertical)
        tree.insert(c, beside: b, on: .horizontal)
        bounds = CGRect(x: 0, y: 0, width: 901, height: 220)
        #expect(edge(c, 30, 165) == "b left")
        // Above b, c and b would each be a quarter of the height.
        #expect(edge(c, 225, 120) == nil)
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

    @Test func aTreeSavesAsItsStacksAndSplitsWithEachPartsShareBesideIt() throws {
        let tree = SplitTree(root: .stack(.horizontal, [
            .init(node: .split(a), share: 0.6),
            .init(node: .stack(.vertical, [.init(node: .split(b), share: 0.5), .init(node: .split(c), share: 0.5)]),
                  share: 0.4),
        ]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = try encoder.encode(tree)
        #expect(String(decoding: json, as: UTF8.self) == """
            {"horizontal":[{"share":0.6,"split":"\(a)"},\
            {"share":0.4,"vertical":[{"share":0.5,"split":"\(b)"},{"share":0.5,"split":"\(c)"}]}]}
            """)
        #expect(try JSONDecoder().decode(SplitTree.self, from: json) == tree)
    }

    @Test func anArrowMovesTheDividerOnTheSideItFacesOrElseTheFarOne() {
        // a | (b / (c | d))
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        tree.insert(d, beside: c, on: .horizontal)
        let column = SplitTree.Divider(axis: .horizontal, next: b), row = SplitTree.Divider(axis: .vertical, next: c)
        #expect(tree.divider(of: a, toward: .right) == column)
        #expect(tree.divider(of: a, toward: .left) == column)
        #expect(tree.divider(of: a, toward: .up) == nil)
        #expect(tree.divider(of: c, toward: .left) == column)
        #expect(tree.divider(of: c, toward: .right) == SplitTree.Divider(axis: .horizontal, next: d))
        #expect(tree.divider(of: d, toward: .right) == SplitTree.Divider(axis: .horizontal, next: d))
        #expect(tree.divider(of: d, toward: .up) == row)
        #expect(tree.divider(of: b, toward: .up) == row)
    }

    @MainActor @Test func aDividerReadsTheFirstSplitOnEachSide() {
        // a | (b / (c | d)), where the column's middle falls on the gap between b and c | d.
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        tree.insert(c, beside: b, on: .vertical)
        tree.insert(d, beside: c, on: .horizontal)
        let frames = tree.frames(in: bounds, spacing: SplitsView.spacing)
        let column = SplitTree.Divider(axis: .horizontal, next: b), row = SplitTree.Divider(axis: .vertical, next: c)
        #expect(frames.split(beside: column, toward: .left) == a)
        #expect(frames.split(beside: column, toward: .right) == b)
        #expect(frames.split(beside: row, toward: .up) == b)
        #expect(frames.split(beside: row, toward: .down) == c)
    }

    @MainActor @Test func aKeyboardStepMovesADividerOneColumnOfTheSplitUntilItsLeastSize() {
        var tree = SplitTree(a)
        tree.insert(b, beside: a, on: .horizontal)
        let divider = SplitTree.Divider(axis: .horizontal, next: b), cell = CGSize(width: 8, height: 17)
        func columns() -> Int? {
            tree.frames(in: bounds, spacing: SplitsView.spacing).splits[a]
                .map { SplitsView.cells(in: $0, on: .horizontal, cell: cell) }
        }
        func step(_ direction: SplitTree.Direction) -> CGFloat? {
            guard let distance = SplitsView.step(divider, toward: direction, resizing: a, cell: cell, in: tree,
                                                 bounds: bounds) else { return nil }
            tree.move(divider, by: distance, in: bounds, spacing: SplitsView.spacing,
                      minimum: SplitsView.minimum(on: .horizontal), covered: StripMotion.height)
            return distance
        }
        // a is 400 points wide, so its 47 columns fill it to the edge of a 48th.
        #expect(columns() == 47)
        #expect(step(.right) == 8)
        #expect(columns() == 48)
        #expect(step(.left) == -1)
        #expect(columns() == 47)
        #expect(step(.left) == -8)
        #expect(columns() == 46)
        tree.move(divider, by: -1000, in: bounds, spacing: SplitsView.spacing,
                  minimum: SplitsView.minimum(on: .horizontal), covered: StripMotion.height)
        #expect(step(.left) == nil)
        #expect(step(.right) != nil)
    }
}
