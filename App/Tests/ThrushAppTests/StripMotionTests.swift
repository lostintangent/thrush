import Foundation
import Testing
import Thrush
@testable import ThrushApp

@MainActor struct StripMotionTests {
    @Test func draggingATabPastItsNeighborsKeepsTheStripsWidth() {
        let (window, tabs) = Self.window(tabs: 3)
        let strip = StripMotion()
        strip.sync(window, width: 900)
        let capsule = strip.capsuleFrame
        let start = strip.frame(of: strip.rows[2])
        strip.press(strip.rows[2], at: CGPoint(x: start.midX, y: start.midY))
        strip.drag(to: CGPoint(x: strip.frame(of: strip.rows[0]).midX, y: start.midY), in: window)
        #expect(window.tabs.map(\.id) == [tabs[2].id, tabs[0].id, tabs[1].id])
        #expect(strip.width == 900)
        #expect(strip.capsuleFrame == capsule)
    }

    @Test func aTabThatClosesMidDragLetsGoOfTheStrip() throws {
        let (window, tabs) = Self.window(tabs: 3)
        let strip = StripMotion()
        strip.sync(window, width: 900)
        let start = strip.frame(of: strip.rows[0])
        strip.press(strip.rows[0], at: CGPoint(x: start.midX, y: start.midY))
        strip.drag(to: CGPoint(x: start.midX + start.width / 3, y: start.midY), in: window)
        #expect(strip.held == tabs[0].id)

        _ = window.remove(tabs[0])
        strip.sync(window, width: 900)
        #expect(strip.held == nil)
        #expect(strip.lifted == nil)
        let last = strip.frame(of: try #require(strip.rows.first { $0.id == tabs[2].id }))
        strip.pointerMoved(to: CGPoint(x: last.midX, y: last.midY))
        #expect(strip.hover == tabs[2].id)
        #expect(!strip.endPress())
    }

    @Test func aScrollMovesTheTabsAsFarAsTheyGo() {
        let (window, tabs) = Self.window(tabs: 12)
        let strip = StripMotion()
        strip.sync(window, width: 700)
        let end = CGPoint(x: strip.capsuleFrame.maxX - StripMotion.inset - 1, y: strip.capsuleFrame.midY)
        let start = CGPoint(x: strip.capsuleFrame.minX + StripMotion.inset + 1, y: end.y)
        #expect(strip.row(at: start)?.id == tabs[0].id)
        strip.scroll(by: 10_000)
        #expect(strip.row(at: end)?.id == tabs[11].id)
        strip.scroll(by: -10_000)
        #expect(strip.row(at: start)?.id == tabs[0].id)
    }

    @Test func onlyAClickOnACloseButtonKeepsTheTabsTheirSize() throws {
        let (window, tabs) = Self.window(tabs: 6)
        let strip = StripMotion()
        strip.sync(window, width: 700)
        func width(_ tab: Tab) throws -> Double { try #require(strip.rows.first { $0.id == tab.id }).width.target }
        let start = try width(tabs[5])
        let frame = strip.frame(of: strip.rows[5])
        strip.pointerMoved(to: CGPoint(x: frame.midX, y: frame.midY))

        _ = window.remove(tabs[0])
        strip.sync(window, width: 700)
        let grown = try width(tabs[5])
        #expect(grown > start)

        strip.holdForClose()
        _ = window.remove(tabs[1])
        strip.sync(window, width: 700)
        #expect(try width(tabs[5]) == grown)
    }

    @Test func theLocationFieldHidesTheTabsItCovers() throws {
        let (window, tabs) = Self.window(tabs: 4)
        let strip = StripMotion()
        strip.sync(window, width: 900)
        let last = strip.frame(of: strip.rows[3]), before = strip.frame(of: strip.rows[2])
        strip.isLocating = true
        #expect(strip.row(at: CGPoint(x: last.minX + 1, y: last.midY)) == nil)
        #expect(strip.row(at: CGPoint(x: before.midX, y: before.midY))?.id == tabs[2].id)
        #expect(strip.isUnderField(strip.newTabFrame))
        strip.isLocating = false
        #expect(strip.row(at: CGPoint(x: last.minX + 1, y: last.midY))?.id == tabs[3].id)
    }

    @Test func choosingAnotherTabClosesTheLocationField() {
        let (window, tabs) = Self.window(tabs: 2)
        let strip = StripMotion()
        strip.sync(window, width: 900)
        strip.isLocating = true
        strip.sync(window, width: 900)
        #expect(strip.isLocating)
        window.selection = tabs[1].id
        strip.sync(window, width: 900)
        #expect(!strip.isLocating)
    }

    private static func window(tabs count: Int) -> (Window, [Tab]) {
        let tabs = (0..<count).map { _ in
            let id = UUID()
            let session = TerminalSession(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
            return Tab(Split(id: id, content: .terminal(session)))
        }
        return (Window(tabs: tabs), tabs)
    }
}
