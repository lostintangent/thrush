import Foundation
import Testing
import Thrush
@testable import ThrushApp

@MainActor struct StripMotionTests {
    @Test func draggingATabPastItsNeighborsKeepsTheStripsWidth() {
        let tabs = (0..<3).map { _ in
            let id = UUID()
            let session = TerminalSession(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
            return Tab(Split(id: id, content: .terminal(session)))
        }
        let window = Window(tabs: tabs)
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
}
