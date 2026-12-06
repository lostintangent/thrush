#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Synchronization
import Testing
import ThrushFixtures
import ThrushCore
@testable import Thrush

@MainActor private struct VisibilityHost: View {
    let session: TerminalSession
    let shown: Bool
    let selected: Bool
    var visible = true

    private var terminalView: some View {
        TerminalView(session, isActive: selected).environment(\.terminalProbe, .init(isVisible: visible))
    }

    var body: some View {
        if shown {
            terminalView
        } else {
            Color.clear
        }
    }
}

// A probe's visibility reaches the view on its own, so a harness can detach a view it doesn't own.
@MainActor @Test func viewAttachesOnlyWhilePresentedSelectedAndVisible() async throws {
    let opened = Mutex<[Terminal.Size]>([])
    let session = TerminalSession { measured in
        opened.withLock { $0.append(measured) }
        throw URLError(.cannotConnectToHost)
    }
    func attachments() -> [Terminal.Size] { opened.withLock { $0 } }
    let host = NSHostingView(rootView: VisibilityHost(session: session, shown: true, selected: false))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }

    func update(shown: Bool, selected: Bool, visible: Bool = true) {
        host.rootView = VisibilityHost(session: session, shown: shown, selected: selected, visible: visible)
        host.layoutSubtreeIfNeeded()
    }

    try await Task.sleep(for: .milliseconds(100))
    #expect(attachments().isEmpty)
    update(shown: true, selected: true)
    try await waitFor("the visibility transition") { !attachments().isEmpty && attachments()[0].columns > 1 }
    update(shown: true, selected: false)
    try await waitFor("the visibility transition") { await session.actor.status == .idle }
    let first = attachments()
    try await Task.sleep(for: .milliseconds(350))
    #expect(attachments() == first)
    update(shown: true, selected: true)
    try await waitFor("the visibility transition") { attachments().count > first.count }
    update(shown: true, selected: true, visible: false)
    try await waitFor("the visibility transition") { await session.actor.status == .idle }
    let hidden = attachments()
    try await Task.sleep(for: .milliseconds(350))
    #expect(attachments() == hidden)
    update(shown: true, selected: true)
    try await waitFor("the visibility transition") { attachments().count > hidden.count }
    update(shown: false, selected: true)
    try await waitFor("the visibility transition") { await session.actor.status == .idle }
    let removed = attachments()
    try await Task.sleep(for: .milliseconds(350))
    #expect(attachments() == removed)
}

/// A closed window counts as gone even when the app keeps it to show again, as a SwiftUI `Window` scene does. Showing
/// it again attaches the shell, whether it comes to the front without the keyboard or opens behind another window.
@MainActor @Test func aClosedWindowDetachesUntilItShowsAgain() async throws {
    let opened = Mutex(0)
    let session = TerminalSession { _ in
        opened.withLock { $0 += 1 }
        throw URLError(.cannotConnectToHost)
    }
    func attachments() -> Int { opened.withLock { $0 } }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 240),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: TerminalView(session))
    window.orderFront(nil)
    defer { window.close() }
    func closeAndCount() async throws -> Int {
        window.close()
        try await waitFor("the visibility transition") { await session.actor.status == .idle }
        let closed = attachments()
        try await Task.sleep(for: .milliseconds(350))
        #expect(attachments() == closed)
        return closed
    }

    try await waitFor("the visibility transition") { attachments() > 0 }
    var closed = try await closeAndCount()
    window.orderFront(nil)
    try await waitFor("the visibility transition") { attachments() > closed }
    #expect(!window.isKeyWindow)
    closed = try await closeAndCount()
    window.order(.below, relativeTo: 0)
    try await waitFor("the visibility transition") { attachments() > closed }
}
#endif

#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
#endif

@MainActor @Test func hiddenDrawingCoalescesOutputAndRetainsTheNativeReader() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 370))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var terminal = Terminal(size: .init(columns: 40, rows: 10))
    _ = terminal.write("Build running\r\n".utf8)
    view.display(terminal)
    let initial = try #require(view.viewport.source?.generation)
    let submissions = view.submissionCount
    view.setDrawingVisible(false)
    for line in 1...60 {
        _ = terminal.write("Completed step \(line)\r\n".utf8)
        view.display(terminal)
    }
    #expect(view.viewport.source?.generation == initial)
    #expect(view.submissionCount == submissions)
    view.setDrawingVisible(true)
    #expect(view.viewport.source?.generation == terminal.generation)
    #expect(view.viewport.shownRows.contains { $0.text == "Completed step 60" })
}
