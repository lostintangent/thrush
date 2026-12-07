import AppKit
import Testing
import Thrush
@testable import ThrushApp

/// A window lays out only the tab that shows, and a hidden tab catches up as it shows.
@MainActor struct WindowContentTests {
    @Test func aHiddenTabKeepsItsSizeUntilItShows() async throws {
        let tab = Tab(terminal()), hidden = Tab(terminal())
        let window = Window(tabs: [tab, hidden])
        window.selection = tab.id
        let controller = WindowController(window: window)
        let nsWindow = try #require(controller.window)
        let size = try #require(nsWindow.contentView).frame.size
        let wider = CGSize(width: size.width + 200, height: size.height)
        // The hidden tab joins the window a turn after the selected one, at the selected one's size.
        #expect(await settles { controller.motion(of: hidden).size == size })

        nsWindow.setContentSize(wider)
        #expect(await settles { controller.motion(of: tab).size == wider })
        #expect(controller.motion(of: hidden).size == size)

        window.selection = hidden.id
        #expect(await settles { controller.motion(of: hidden).size == wider })
        nsWindow.close()
    }

    private func terminal() -> Split {
        let id = UUID()
        return Split(id: id, content: .terminal(TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)))
    }

    private func settles(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }
}
