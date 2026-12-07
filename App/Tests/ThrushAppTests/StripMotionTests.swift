import Foundation
import Observation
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

    @Test func aResizeRerunsOnlyTheTabsItMoves() {
        let (window, _) = Self.window(tabs: 3)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let moved = Flag()
        withObservationTracking {
            for slot in strip.slots { _ = (slot.x, slot.width) }
        } onChange: { moved.isSet = true }
        strip.sync(width: 880)
        #expect(!moved.isSet, "Tabs at their full width keep their places as the window narrows.")
        strip.sync(width: 500)
        #expect(moved.isSet, "Tabs narrow once the row has no room for them.")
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

    /// Tabs at their full width close up at once after a click on a close button, since the next slides under the
    /// pointer anyway, but the capsule keeps its end while the pointer is past them, so New Tab can't slide under it.
    @Test func tabsAtTheirFullWidthCloseUpUnlessThePointerIsPastThem() throws {
        let (window, tabs) = Self.window(tabs: 3)
        let strip = StripMotion(window: window)
        strip.sync(width: 1200)
        let first = strip.closeFrame(of: strip.slots[0])
        strip.pointerMoved(to: CGPoint(x: first.midX, y: first.midY))
        let end = strip.capsuleFrame.maxX
        strip.holdForClose()
        _ = window.remove(tabs[0])
        strip.sync(width: 1200)
        #expect(strip.capsuleFrame.maxX < end)
        #expect(strip.hover == tabs[1].id)

        let last = strip.closeFrame(of: try #require(strip.slots.first { $0.id == tabs[2].id }))
        let pointer = CGPoint(x: last.midX, y: last.midY)
        strip.pointerMoved(to: pointer)
        let held = strip.capsuleFrame.maxX
        _ = window.remove(tabs[2])
        strip.sync(width: 1200)
        #expect(strip.capsuleFrame.maxX == held)
        #expect(!strip.newTabFrame.contains(pointer))

        let back = strip.frame(of: try #require(strip.slots.first { $0.id == tabs[1].id }))
        strip.pointerMoved(to: CGPoint(x: back.midX, y: back.midY))
        #expect(strip.capsuleFrame.maxX < held)
    }

    /// ⌘1 through ⌘8 show those tabs and ⌘9 the last, so a tab shows the one that reaches it, while it's wide enough.
    @Test func eachTabShowsTheShortcutThatSelectsIt() {
        let (window, tabs) = Self.window(tabs: 11)
        tabs[0].isPinned = true
        let strip = StripMotion(window: window)
        strip.sync(width: 3000)
        #expect(strip.slots.map { strip.shortcut($0) } == [nil, 2, 3, 4, 5, 6, 7, 8, nil, nil, 9])

        strip.sync(width: 1200)
        #expect(strip.slots.allSatisfy { strip.shortcut($0) == nil })

        let (one, _) = Self.window(tabs: 1)
        let alone = StripMotion(window: one)
        alone.sync(width: 900)
        #expect(alone.shortcut(alone.slots[0]) == nil)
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

    /// Past 24 pt below the strip a tab leaves it, and the window shows what it showed before the press, or what
    /// would take the tab's place had it closed, or with its only tab nothing.
    @Test func aTabPulledOffTheStripLeavesItsWindowShowingWhatItShowedBefore() throws {
        func tear(_ index: Int, of count: Int, selected: Int) -> (Window, [Tab], StripMotion) {
            let (window, tabs) = Self.window(tabs: count)
            window.selection = tabs[selected].id
            let strip = StripMotion(window: window)
            strip.sync(width: 900)
            let start = strip.frame(of: strip.slots[index])
            strip.press(strip.slots[index], at: CGPoint(x: start.midX, y: start.midY))
            strip.drag(to: CGPoint(x: start.midX, y: StripMotion.height + StripMotion.tearDistance - 1))
            #expect(strip.torn == nil && window.selection == tabs[index].id)
            strip.drag(to: CGPoint(x: start.midX, y: StripMotion.height + StripMotion.tearDistance + 1))
            #expect(strip.torn == tabs[index].id)
            return (window, tabs, strip)
        }
        let (window, tabs, strip) = tear(2, of: 3, selected: 0)
        #expect(window.selection == tabs[0].id)
        #expect(try #require(strip.slots.last).width.target == 0)
        let shown = tear(1, of: 3, selected: 1)
        #expect(shown.0.selection == shown.1[2].id)
        let (only, onlyTabs, emptied) = tear(0, of: 1, selected: 0)
        #expect(only.selection == onlyTabs[0].id)
        // Its capsule closes all the way.
        while emptied.step(1.0 / 120) {}
        #expect(emptied.capsuleWidth == 0 && emptied.capsuleFrame.width == 0)

        // A cancel puts it back where it was, selected again.
        let frame = try #require(strip.putBack(at: nil))
        #expect(strip.torn == nil && window.selection == tabs[2].id && window.tabs.map(\.id) == tabs.map(\.id))
        #expect(frame == strip.frame(of: strip.slots[2]) && frame.width > 0)
    }

    /// A tab dragged along its strip past the window's side leaves the strip, so it can go straight across into the
    /// strip of a window beside it.
    @Test func aTabDraggedPastTheWindowsSideLeavesTheStrip() {
        let (window, tabs) = Self.window(tabs: 2)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let start = strip.frame(of: strip.slots[1])
        strip.press(strip.slots[1], at: CGPoint(x: start.midX, y: start.midY))
        strip.drag(to: CGPoint(x: 900 + StripMotion.tearDistance - 1, y: start.midY))
        #expect(strip.torn == nil && strip.held == tabs[1].id)
        strip.drag(to: CGPoint(x: 900 + StripMotion.tearDistance + 1, y: start.midY))
        #expect(strip.torn == tabs[1].id)
    }

    /// A strip opens a gap for a tab in hand where its middle is, and a tab dropped there lands in that gap at once.
    @Test func aTabDroppedInAStripLandsInTheGapOpenedForIt() throws {
        let (window, tabs) = Self.window(tabs: 2)
        let strip = StripMotion(window: window)
        strip.sync(width: 900)
        let tab = Self.tab()
        let between = strip.frame(of: strip.slots[0]).maxX
        strip.openGap(isPinned: false, at: between)
        strip.openGap(isPinned: false, at: between + 1)
        let gap = try #require(strip.gapFrame)
        #expect(strip.gap?.index == 1)
        #expect(gap.minX > strip.frame(of: strip.slots[0]).maxX && gap.maxX < strip.frame(of: strip.slots[1]).minX)

        Workspace(server: URL(string: "ws://127.0.0.1:9/")!,
                  file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
            .move(tab, from: Window(tabs: [tab]), to: window, at: 1)
        strip.sync(width: 900, landing: tab.id)
        let landed = try #require(strip.slots.first { $0.id == tab.id })
        #expect(window.tabs.map(\.id) == [tabs[0].id, tab.id, tabs[1].id] && window.selection == tab.id)
        #expect(strip.gap == nil && strip.frame(of: landed) == gap && landed.width.value == gap.width)
    }

    private static func tab() -> Tab {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        return Tab(Split(id: id, content: .terminal(client)))
    }

    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

    private static func window(tabs count: Int) -> (Window, [Tab]) {
        let tabs = (0..<count).map { _ in tab() }
        return (Window(tabs: tabs), tabs)
    }
}
