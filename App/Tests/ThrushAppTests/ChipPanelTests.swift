import AppKit
import Testing
import Thrush
@testable import ThrushApp

/// The chip rides a panel of its own over every window, where the pointer holds it.
@MainActor struct ChipPanelTests {
    private let split: Split = {
        let id = UUID()
        return Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!,
                                                              id: id.uuidString)))
    }()

    /// A torn off tab's chip is the tab it was in the strip, however far it had lifted, keeps the point it was grabbed
    /// by, and opens a window whose first tab is where the chip is, so it never jumps, inside the screen's visible part.
    @Test func aTornOffTabKeepsItsGrabAndBecomesItsWindowsFirstTab() throws {
        let tab = Tab(split)
        let panel = ChipPanel.shared
        defer { panel.hide() }
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1
                && abs(a.height - b.height) < 1
        }

        // Near the top of the screen there's room for the window under the chip. A tab torn off fast is still lifting.
        let visible = try #require(NSScreen.main?.visibleFrame)
        let lifted = CGRect(x: visible.minX + 300, y: visible.maxY - 200, width: 166, height: 29)
        panel.pickUp(tab, from: lifted, scale: 1.02, at: CGPoint(x: lifted.minX + 20, y: lifted.minY + 10))
        #expect(near(panel.chipFrame, lifted))
        panel.move(to: CGPoint(x: lifted.minX + 120, y: lifted.minY + 60), offWindows: true)
        let chip = lifted.offsetBy(dx: 100, dy: 50)
        #expect(near(panel.chipFrame, chip))

        let window = panel.windowFrame(CGSize(width: 400, height: 300))
        #expect(abs(window.minX + StripMotion.tabsX - chip.minX) < 1)
        #expect(abs(window.maxY - StripMotion.tabsY - chip.maxY) < 1)
        #expect(window.size == CGSize(width: 400, height: 300))
        // Near the bottom the screen's edge moves the window up, as it would any window opening there.
        panel.move(to: CGPoint(x: lifted.minX + 20, y: visible.minY + 40), offWindows: true)
        #expect(visible.contains(panel.windowFrame(CGSize(width: 400, height: 300))))
    }

    /// A pick up while the last move's chip still settles does what that move would have as it ended, so nothing it
    /// left half done, such as a tab's place in its strip, stays that way.
    @Test func aPickUpFinishesTheMoveStillSettling() {
        let tab = Tab(split)
        let panel = ChipPanel.shared
        defer { panel.hide() }
        let lifted = CGRect(x: 300, y: 300, width: 166, height: 29)
        panel.pickUp(tab, from: lifted, scale: 1.04, at: CGPoint(x: 320, y: 310))
        var landed = false
        panel.settle(into: lifted.offsetBy(dx: 200, dy: 0), sliding: true) { landed = true }
        #expect(!landed)
        panel.pickUp(tab, split: split, at: CGPoint(x: 500, y: 500))
        #expect(landed)
        #expect(panel.isShown)
    }
}
