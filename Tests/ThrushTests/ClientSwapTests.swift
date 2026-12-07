import SwiftUI
import Testing
import ThrushFixtures
@testable import Thrush

#if os(macOS)
/// An offscreen test window still represents the selected, visible tab.
@MainActor private final class SelectedTabWindow: NSWindow {
    override var occlusionState: OcclusionState { .visible }
}
#endif

@MainActor @Observable private final class SelectedClient {
    var client: TerminalClient
    init(_ client: TerminalClient) { self.client = client }
}

@MainActor private struct ClientTab: View {
    let selected: SelectedClient
    let confirmPaste: @MainActor (String) async -> Bool
    var body: some View { TerminalView(selected.client, confirmPaste: confirmPaste) }
}

@MainActor @Test func switchingClientsReusesTheMetalViewAndRoutesNewInput() async throws {
    func mountedCanvas(in view: PlatformView) -> CanvasView? {
        if let canvas = view as? CanvasView { return canvas }
        return view.subviews.lazy.compactMap { mountedCanvas(in: $0) }.first
    }

    let first = ControlledPTY(), second = ControlledPTY()
    let a = TerminalClient(pty: { _ in first })
    let b = TerminalClient(pty: { _ in second })
    let selected = SelectedClient(a)
    var answer: CheckedContinuation<Bool, Never>?
    let tab = ClientTab(selected: selected) { _ in
        let approved = await withCheckedContinuation { answer = $0 }
        answer = nil
        return approved
    }
    let rect = CGRect(x: 0, y: 0, width: 440, height: 300)
    #if os(macOS)
    _ = NSApplication.shared
    let host = NSHostingView(rootView: tab)
    host.sizingOptions = []
    let window = SelectedTabWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    let root = host
    #else
    let host = UIHostingController(rootView: tab)
    let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first.map(UIWindow.init(windowScene:))
        ?? UIWindow(frame: rect)
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    host.view.layoutIfNeeded()
    let root = host.view!
    #endif

    try await waitFor("The public view mounted.") { mountedCanvas(in: root) != nil }
    let canvas = try #require(mountedCanvas(in: root))
    #if os(iOS)
    // Unhosted UIKit tests have no owning scene to send an activation notification.
    if window.windowScene == nil { canvas.sceneLifecycleChanged(UIScene.didActivateNotification) }
    #endif
    let view = canvas.metalView
    let size = try #require(view.gridSize)
    await first.emit("history in A\r\nfirst shell" + String(repeating: "\r\n", count: size.rows - 1))
    try await waitFor("The first shell displayed.") {
        view.viewport.shownRows.first?.text == "first shell" && view.viewport.historyCount == 1
    }
    #if os(macOS)
    let input = try #require(view.subviews.compactMap { $0 as? MacTerminalInput }.first)
    let type = { (text: String) in input.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    #else
    let type = { (text: String) in view.phoneInput.insertText(text) }
    #endif
    type("a")
    try await waitFor("Input reached the first shell.") { await first.writes == [Data("a".utf8)] }
    view.selection = Selection(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 4)
    #expect(view.selectedText == "first")
    view.sendInput(.paste("for A\n"))
    try await waitFor("The paste question for A.") { answer != nil }

    selected.client = b
    await second.emit("second shell")
    try await waitFor("The same native view displayed the second shell.") {
        view.viewport.shownRows.first?.text == "second shell"
    }
    #expect(mountedCanvas(in: root) === canvas && canvas.metalView === view)
    #expect(view.selectedText == nil && view.viewport.historyCount == 0)
    // Output arriving on the old, still-owned PTY cannot change the selected tab.
    await first.emit("\u{1b}]2;hidden output\u{7} only in A")
    try await waitFor("The hidden shell received the late output.") { a.title == "hidden output" }
    answer?.resume(returning: true)
    try await waitFor("The app answered the old shell's paste question.") { answer == nil }
    type("b")
    try await waitFor("Input reached the second shell.") { await second.writes.contains(Data("b".utf8)) }
    let received = await second.writes.map { String(decoding: $0, as: UTF8.self) }
    #expect(received == ["b"])
    #expect(await first.writes == [Data("a".utf8)])
    #expect(view.viewport.shownRows.first?.text == "second shell")
    await a.close()
    await b.close()
}
