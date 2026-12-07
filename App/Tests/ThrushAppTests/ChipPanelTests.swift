import AppKit
import Testing
import Thrush
@testable import ThrushApp

/// The chip rides a panel of its own over every window, where the pointer holds it.
@MainActor struct ChipPanelTests {
    /// A torn off tab's chip starts as the lifted tab, keeps the point it was grabbed by, and opens a window whose
    /// first tab is where the chip is, so it never jumps.
    @Test func aTornOffTabKeepsItsGrabAndBecomesItsWindowsFirstTab() {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let tab = Tab(Split(id: id, content: .terminal(client)))
        let panel = ChipPanel.shared
        defer { panel.hide() }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1
                && abs(a.height - b.height) < 1
        }

        let lifted = CGRect(x: 300, y: 500, width: 166, height: 29)
        panel.pickUp(tab, split: nil, from: lifted, at: CGPoint(x: 320, y: 510))
        #expect(near(panel.chipFrame, lifted))
        panel.move(to: CGPoint(x: 420, y: 410), offWindows: true)
        #expect(near(panel.chipFrame, lifted.offsetBy(dx: 100, dy: -100)))

        let window = panel.windowFrame(CGSize(width: 800, height: 500))
        #expect(abs(window.minX + StripMotion.tabsX - panel.chipFrame.minX) < 1)
        #expect(abs(window.maxY - StripMotion.tabsY - panel.chipFrame.maxY) < 1)
        #expect(window.size == CGSize(width: 800, height: 500))
    }
}
