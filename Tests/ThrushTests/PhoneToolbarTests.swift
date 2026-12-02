#if os(iOS)
import SwiftUI
import Testing
@testable import Thrush
import UIKit

// The view extends under the bar by default, and an app's own `.ignoresSafeArea()` changes nothing.
@MainActor @Test(arguments: [false, true])
func navigationToolbarOverlaysTheCanvasButClearsRowOne(hostIgnoresSafeArea: Bool) async throws {
    let content = TerminalView(session())
    let window = mount(UIHostingController(rootView: NavigationStack {
        Group { if hostIgnoresSafeArea { content.ignoresSafeArea() } else { content } }
            .navigationTitle("Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close") {} } }
    }))
    defer { window.isHidden = true }
    let canvas = try await mounted(CanvasView.self, in: window)
    let bar = try await mounted(UINavigationBar.self, in: window)
    window.layoutIfNeeded()
    let frame = canvas.convert(canvas.bounds, to: window)
    let nav = bar.convert(bar.bounds, to: window)
    let grid = canvas.metalView.convert(canvas.metalView.bounds, to: window)
    let first = canvas.metalView.convert(canvas.metalView.cellRect(row: 0, column: 0), to: window)
    #expect(nav.height > 0 && grid.height > 0)
    #expect(abs(frame.minY - window.bounds.minY) < 1)
    #expect(abs(frame.width - window.bounds.width) < 1)
    #expect(grid.minY >= nav.maxY - 1, "grid \(grid), navigation bar \(nav), canvas \(frame)")
    #expect(first.minY >= nav.maxY - 1 && first.height > 0)
}

enum StatusBarHost: CaseIterable { case none, header, navigationBar }

// SwiftUI reads the view's status bar scheme, or asks the canvas's controller when the canvas starts inside
// the safe area. Either way the clock contrasts with the canvas beneath it, a host's header there keeps its
// own scheme, and a visible navigation bar answers for itself.
@MainActor @Test(arguments: StatusBarHost.allCases, [false, true])
func statusBarContrastsWithTheCanvasOnlyBeneathIt(host: StatusBarHost, dark: Bool) async throws {
    let content = TerminalView(session(), theme: dark ? .dark : .light)
    let root = switch host {
    case .none: AnyView(content)
    case .header: AnyView(VStack(spacing: 0) {
        Color.gray.ignoresSafeArea(edges: .top).frame(height: 120).toolbarColorScheme(.dark, for: .statusBar)
        content
    })
    case .navigationBar: AnyView(NavigationStack { content.navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline) })
    }
    let hosting = UIHostingController(rootView: root)
    let window = mount(hosting)
    defer { window.isHidden = true }
    _ = try await mounted(CanvasView.self, in: window)
    func answering() -> UIViewController {
        var controller: UIViewController = hosting
        while let child = controller.childForStatusBarStyle { controller = child }
        return controller
    }
    let expected: UIStatusBarStyle = switch host {
    case .none: dark ? .lightContent : .darkContent
    case .header: .lightContent
    case .navigationBar: .default
    }
    // The view publishes its scheme to SwiftUI on a turn after layout reports it.
    try await Task.sleep(for: .milliseconds(500))
    let end = ContinuousClock.now.advanced(by: .seconds(2))
    while answering().preferredStatusBarStyle != expected {
        try #require(ContinuousClock.now < end, "\(answering()) answers \(answering().preferredStatusBarStyle.rawValue).")
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
    }
    if host == .navigationBar { #expect(answering() is UINavigationController) }
}

@MainActor private func session() -> TerminalSession {
    TerminalSession { _ in URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:1/socket")!) }
}

@MainActor private func mount(_ host: UIViewController) -> UIWindow {
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        window = UIWindow(windowScene: scene)
    } else {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    }
    window.rootViewController = host
    window.makeKeyAndVisible()
    return window
}

@MainActor private func mounted<V: UIView>(_ type: V.Type, in window: UIWindow) async throws -> V {
    func descendant(in view: UIView) -> V? {
        if let match = view as? V { return match }
        for child in view.subviews {
            if let match = descendant(in: child) { return match }
        }
        return nil
    }
    let end = ContinuousClock.now.advanced(by: .seconds(5))
    while true {
        if let match = descendant(in: window) { return match }
        try #require(ContinuousClock.now < end, "\(V.self) must mount in the window.")
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
    }
}
#endif
