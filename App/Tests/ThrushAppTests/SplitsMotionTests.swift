import AppKit
import Testing
import Thrush
@testable import ThrushApp
@testable import ThrushAppBench

@MainActor @Suite(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
struct SplitsMotionTests {
    private let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 500), styleMask: .borderless,
                                  backing: .buffered, defer: true)

    @Test func aNewSplitsDividerUncoversItsTerminalAtItsFinalSize() throws {
        let first = Self.split()
        let tab = Tab(first)
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        let second = Self.split()
        tab.insert(second, beside: first.id, on: .horizontal)
        motion.follow(tab, in: bounds, animated: true)

        let final = tab.tree.frames(in: bounds, spacing: SplitsView.spacing)
        #expect(motion.canvases[1].frame.value == CGRect(x: bounds.maxX, y: 0, width: 0, height: bounds.height))
        repeat {
            let old = motion.canvases[0].frame.value, new = motion.canvases[1].frame.value
            let divider = try #require(motion.dividers.values.first).value
            #expect(new.minX >= old.maxX && new.minX <= old.maxX + SplitsView.spacing)
            #expect(abs(divider.maxX - new.minX) < 0.01)
            if new != final.splits[second.id] { #expect(motion.canvases[1].grid == final.splits[second.id]) }
        } while motion.step(1.0 / 120)
        #expect(motion.canvases.map(\.frame.value) == [final.splits[first.id], final.splits[second.id]])
        #expect(motion.canvases[1].grid == nil)
    }

    @Test func aClosingSplitsCanvasStaysUntilItsNeighborHasCrossedIt() {
        let first = Self.split(), second = Self.split()
        let tab = Tab(first)
        tab.insert(second, beside: first.id, on: .vertical)
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        _ = tab.remove(second.id)
        motion.follow(tab, in: bounds, animated: true)

        #expect(motion.canvases.map(\.id) == [first.id, second.id])
        #expect(motion.dividers.isEmpty)
        repeat {
            let neighbor = motion.canvases[0].frame.value
            if let closing = motion.canvases.first(where: \.isClosing) {
                let empty = motion.uncovered(closing)
                #expect(empty.minY >= neighbor.maxY && empty.minY <= neighbor.maxY + SplitsView.spacing)
                #expect(empty.maxY == bounds.maxY)
            } else {
                #expect(neighbor == bounds)
            }
        } while motion.step(1.0 / 120)
        #expect(motion.canvases.map(\.id) == [first.id])
    }

    @Test func aColumnGrowingAcrossTwoClosingSplitsLeavesNoGap() {
        let left = Self.split(), top = Self.split(), bottom = Self.split(), right = Self.split()
        let tab = Tab(left)
        tab.insert(top, beside: left.id, on: .horizontal)
        tab.insert(right, beside: top.id, on: .horizontal)
        tab.insert(bottom, beside: top.id, on: .vertical)
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        _ = tab.remove(top.id)
        motion.follow(tab, in: bounds, animated: true)
        _ = tab.remove(bottom.id)
        motion.follow(tab, in: bounds, animated: true)

        expectTiled(motion)
        #expect(motion.canvases.map(\.id) == [left.id, right.id])
    }

    @Test func closingAZoomedSplitShowsOnlyWhatItsNeighborHasntCrossed() {
        let first = Self.split(), second = Self.split()
        let tab = Tab(first)
        tab.insert(second, beside: first.id, on: .horizontal)
        tab.isMaximized = true
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        _ = tab.remove(second.id)
        motion.follow(tab, in: bounds, animated: true)

        expectTiled(motion)
        #expect(motion.canvases.map(\.id) == [first.id])
    }

    @Test(arguments: [false, true]) func aMovedSplitLandsAtItsFinalSizeAndLeavesAnEmptyCanvas(acrossColumns: Bool) throws {
        let left = Self.split(), top = Self.split(), bottom = Self.split()
        let tab = Tab(left)
        tab.insert(top, beside: left.id, on: .horizontal)
        tab.insert(bottom, beside: top.id, on: .vertical)
        // The split that moves is the taller, so the neighbor that takes its place slides through where it was.
        let stack = try #require(tab.tree.frames(in: bounds, spacing: SplitsView.spacing).dividers.keys.first {
            $0.axis == .vertical
        })
        tab.resize([stack], from: tab.tree, by: CGSize(width: 0, height: -150), in: bounds, spacing: SplitsView.spacing,
                   minimum: { _ in 0 }, covered: 0, snap: 0)
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        tab.move(bottom.id, onto: acrossColumns ? left.id : top.id, at: acrossColumns ? .down : .up)
        motion.follow(tab, in: bounds, animated: true)

        let final = tab.tree.frames(in: bounds, spacing: SplitsView.spacing).splits
        #expect(motion.canvases.count == 4)
        #expect(motion.canvases.first { $0.id == bottom.id }?.grid == final[bottom.id])
        expectTiled(motion)
        #expect(Set(motion.canvases.map(\.id)) == [left.id, top.id, bottom.id])
        #expect(motion.canvases.allSatisfy { $0.frame.value == final[$0.id] && $0.grid == nil })
    }

    @Test(arguments: [SplitTree.Direction.left, .right, .up, .down])
    func aSplitMovedAcrossTheAxisLeavesNoOverlap(edge: SplitTree.Direction) {
        let first = Self.split(), second = Self.split()
        let tab = Tab(first)
        tab.insert(second, beside: first.id, on: edge == .left || edge == .right ? .vertical : .horizontal)
        let motion = SplitsMotion()
        motion.attach(to: window.contentView)
        motion.follow(tab, in: bounds, animated: true)
        tab.move(second.id, onto: first.id, at: edge)
        motion.follow(tab, in: bounds, animated: true)

        expectTiled(motion)
        #expect(Set(motion.canvases.map(\.id)) == [first.id, second.id])
    }

    /// Plays the motion out, checking that on every frame the canvases, each where it shows, cover the tab with no gap
    /// wider than a divider and no overlap, and that every divider lies along a canvas's edge.
    private func expectTiled(_ motion: SplitsMotion) {
        repeat {
            let shown = motion.canvases.map { $0.isClosing ? motion.uncovered($0) : $0.frame.value }
            let cover = MotionCheck.cover(shown, in: bounds)
            #expect(cover.apart <= SplitsView.spacing && cover.overlap == 0)
            for (divider, rect) in motion.dividers {
                let line = rect.value
                #expect(motion.canvases.contains { canvas in
                    let frame = canvas.frame.value
                    return !canvas.isClosing && (divider.axis == .horizontal
                        ? abs(frame.maxX - line.minX) < 0.01 || abs(frame.minX - line.maxX) < 0.01
                        : abs(frame.maxY - line.minY) < 0.01 || abs(frame.minY - line.maxY) < 0.01)
                })
            }
        } while motion.step(1.0 / 120)
    }

    private static func split() -> Split {
        let id = UUID()
        return Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
    }
}
