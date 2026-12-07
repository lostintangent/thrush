import Foundation
import Testing
import Thrush
@testable import ThrushApp

@MainActor struct StripMotionTests {
    @Test func draggingATabPastItsNeighborsKeepsTheStripsWidth() {
        let (window, tabs) = Self.window(tabs: 3)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let capsule = strip.capsuleFrame
        let start = strip.frame(of: strip.slots[2])
        strip.press(strip.slots[2], at: CGPoint(x: start.midX, y: start.midY))
        strip.drag(to: CGPoint(x: strip.frame(of: strip.slots[0]).midX, y: start.midY))
        #expect(window.tabs.map(\.id) == [tabs[2].id, tabs[0].id, tabs[1].id])
        #expect(strip.width == 900)
        #expect(strip.capsuleFrame == capsule)
    }

    @Test func aTabThatClosesMidDragLetsGoOfTheStrip() throws {
        let (window, tabs) = Self.window(tabs: 3)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let start = strip.frame(of: strip.slots[0])
        strip.press(strip.slots[0], at: CGPoint(x: start.midX, y: start.midY))
        strip.drag(to: CGPoint(x: start.midX + start.width / 3, y: start.midY))
        #expect(strip.held == tabs[0].id)

        _ = window.remove(tabs[0])
        strip.sync(width: 900)
        #expect(strip.held == nil)
        #expect(strip.lifted == nil)
        let last = strip.frame(of: try #require(strip.slots.first { $0.id == tabs[2].id }))
        strip.pointerMoved(to: CGPoint(x: last.midX, y: last.midY))
        #expect(strip.hover == tabs[2].id)
        #expect(!strip.endPress())
    }

    @Test func aScrollMovesTheTabsAsFarAsTheyGo() {
        let (window, tabs) = Self.window(tabs: 12)
        let strip = StripMotion(window: window)
        strip.sync(width: 700)
        let end = CGPoint(x: strip.capsuleFrame.maxX - StripMotion.inset - 1, y: strip.capsuleFrame.midY)
        let start = CGPoint(x: strip.capsuleFrame.minX + StripMotion.inset + 1, y: end.y)
        #expect(strip.slot(at: start)?.id == tabs[0].id)
        strip.scroll(by: 10_000)
        #expect(strip.slot(at: end)?.id == tabs[11].id)
        strip.scroll(by: -10_000)
        #expect(strip.slot(at: start)?.id == tabs[0].id)
    }

    @Test func onlyAClickOnACloseButtonKeepsTheTabsTheirSize() throws {
        let (window, tabs) = Self.window(tabs: 6)
        let strip = StripMotion(window: window)
        strip.sync(width: 700)
        func width(_ tab: Tab) throws -> Double { try #require(strip.slots.first { $0.id == tab.id }).width.target }
        let start = try width(tabs[5])
        let frame = strip.frame(of: strip.slots[5])
        strip.pointerMoved(to: CGPoint(x: frame.midX, y: frame.midY))

        _ = window.remove(tabs[0])
        strip.sync(width: 700)
        let grown = try width(tabs[5])
        #expect(grown > start)

        strip.holdForClose()
        _ = window.remove(tabs[1])
        strip.sync(width: 700)
        #expect(try width(tabs[5]) == grown)
    }

    @Test func theTabsMakeRoomForTheLocationFieldInEveryFrame() throws {
        let (window, tabs) = Self.window(tabs: 4)
        window.selection = tabs[3].id
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let widths = strip.slots.map(\.width.target)

        func walk(_ step: String) {
            var frame = 0
            repeat {
                // The field sits at the trailing end, inside the row's spacing.
                let field = 900 - StripMotion.spacing - strip.field.value
                let capsule = StripMotion.capsuleX + strip.capsuleWidth
                #expect(strip.newTabX + StripMotion.newTabSize < field, "\(step) frame \(frame)")
                for slot in strip.slots {
                    let maxX = StripMotion.tabsX + slot.x.value - strip.scroll.value + slot.width.value
                    #expect(min(maxX, capsule) < field, "\(step) frame \(frame)")
                    if slot.id == window.selection {
                        #expect(maxX <= capsule - StripMotion.inset + 0.5, "\(step) frame \(frame)")
                    }
                }
                frame += 1
            } while strip.step(1.0 / 120)
        }

        window.isLocating = true
        strip.sync(width: 900)
        walk("open")
        #expect(strip.slots.map(\.width.value).allSatisfy { $0 < widths[0] })
        window.isLocating = false
        strip.sync(width: 900)
        walk("close")
        #expect(strip.slots.map(\.width.value) == widths)
        #expect(strip.field.value == 0)
    }

    /// The view mounts the field before the strip follows the window, so a field that opens from closed keeps the
    /// identity it mounted with and the keyboard it took. Only one reopened while the last is closing is a new field.
    @Test func onlyAFieldReopenedWhileClosingIsANewField() {
        let (window, _) = Self.window(tabs: 2)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let openings = strip.fieldOpenings
        window.isLocating = true
        strip.sync(width: 900)
        #expect(strip.fieldOpenings == openings)
        window.isLocating = false
        strip.sync(width: 900)
        _ = strip.step(1.0 / 120)
        window.isLocating = true
        strip.sync(width: 900)
        // With Reduce Motion the field is gone the moment it closes, so the next one opens from closed.
        #expect(strip.fieldOpenings == openings + (Motion.reducesMotion ? 0 : 1))
    }

    @Test func aNewTabShowsOneSelectedTabInEveryFrame() {
        let (window, _) = Self.window(tabs: 1)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        window.insert(Self.tab())
        strip.sync(width: 900)
        var frame = 0
        repeat {
            // A title shows once it's half in.
            let shown = strip.slots.filter { strip.looksSelected($0) && $0.width.value > 0 && $0.ink.value >= 0.5 }
            #expect(shown.count == 1, "frame \(frame)")
            frame += 1
        } while strip.step(1.0 / 120)
    }

    private static func tab() -> Tab {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        return Tab(Split(id: id, content: .terminal(client)))
    }

    private static func window(tabs count: Int) -> (Window, [Tab]) {
        let tabs = (0..<count).map { _ in tab() }
        return (Window(tabs: tabs), tabs)
    }
}
