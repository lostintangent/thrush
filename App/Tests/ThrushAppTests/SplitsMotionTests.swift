import AppKit
import Testing
import Thrush
@testable import ThrushApp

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

    private static func split() -> Split {
        let id = UUID()
        return Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
    }
}
