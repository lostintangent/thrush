import SwiftUI
import Thrush

/// The sample's app, with the end-to-end tests' probe above its window.
/// Each window mounts the public view as an app would.
@main
struct E2EApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: E2EDelegate
    #else
    @UIApplicationDelegateAdaptor private var delegate: E2EDelegate
    #endif

    var body: some Scene {
        // On the Mac the terminal lives in a single window scene, as an app's terminal window often does. SwiftUI
        // keeps that window when it closes and shows the same one when it opens again.
        #if os(macOS)
        Window("Terminal", id: E2EWindow.id) { E2EWindow(host: .shared) }
            .defaultSize(width: 670, height: 470)
            .windowToolbarStyle(.unifiedCompact)
        #else
        WindowGroup { E2EWindow(host: .shared) }
        #endif
    }
}

struct E2EWindow: View {
    static let id = "terminal"
    @ObservedObject var host: E2EHost
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #else
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        content
            .environment(\.terminalProbe, host.probe)
            #if os(iOS)
            .preferredColorScheme(host.options.appearance.colorScheme)
            .onChange(of: scenePhase, initial: true) { _, phase in host.sceneChanged(to: phase) }
            .environment(\.openURL, OpenURLAction { [host] url in
                host.report(opened: url)
                // The system's answer tells a link it declined apart from a browser that never came forward.
                UIApplication.shared.open(url) { accepted in host.report(opened: url, accepted: accepted) }
                return .handled
            })
            #else
            .onAppear { [openWindow, host] in host.openWindow = { openWindow(id: Self.id) } }
            #endif
            .task { await host.attend() }
    }

    @ViewBuilder private var content: some View {
        if host.showsBareView {
            RendererSurface(view: host.view)
        } else {
            #if os(macOS)
            if host.options.checksWindowLifecycle {
                ResettableShellWindow(shell: host.resettableShell)
            } else {
                ShellWindow()
            }
            #else
            ShellWindow()
            #endif
        }
    }
}

#if os(macOS)
/// A terminal window with a Reset, as an app shapes one. Resetting hands the same view a new session while the old
/// one is still connected, and the caller closes the old one once the view shows the new one.
private struct ResettableShellWindow: View {
    @ObservedObject var shell: ResettableShell

    var body: some View {
        NavigationStack {
            TerminalView(shell.session)
                .navigationTitle("Terminal")
                .toolbar(removing: .title)
        }
    }
}

@MainActor final class ResettableShell: ObservableObject {
    @Published private(set) var session = ResettableShell.newSession()

    /// Starts a new shell in the window and returns the one it replaced, which is still connected.
    func reset() -> TerminalSession {
        let previous = session
        session = Self.newSession()
        return previous
    }

    private static func newSession() -> TerminalSession {
        TerminalSession(server: WindowModel.server, id: UUID().uuidString)
    }
}
#endif

/// The app benchmark draws on the Metal view before the sample opens a session on it.
#if os(macOS)
private struct RendererSurface: NSViewRepresentable {
    let view: TerminalMetalView
    func makeNSView(context: Context) -> TerminalMetalView { view }
    func updateNSView(_ view: TerminalMetalView, context: Context) {}
}
#else
private struct RendererSurface: UIViewRepresentable {
    let view: TerminalMetalView
    func makeUIView(context: Context) -> TerminalMetalView { view }
    func updateUIView(_ view: TerminalMetalView, context: Context) {}
}
#endif

#if os(macOS)
@MainActor final class E2EDelegate: NSObject, NSApplicationDelegate {
    private let host = E2EHost.shared

    func applicationWillFinishLaunching(_ notification: Notification) {
        // SwiftUI restores the frame a previous run left, so each test starts from the sample's default window.
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        // The tests pass paths as arguments, which AppKit would otherwise open as documents in place of the window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
        NSWindow.allowsAutomaticWindowTabbing = false
        setAppearance(host.options.appearance)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        host.setRendering(true)
    }

    // Connected terminal views observe their window's visibility themselves and keep their shells attached while hidden.
    func applicationWillHide(_ notification: Notification) { host.setRendering(false) }
    func applicationDidUnhide(_ notification: Notification) { host.setRendering(true) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !host.keepsRunningWithoutWindows }

    private func setAppearance(_ appearance: E2EOptions.Appearance) {
        NSApp.appearance = switch appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
#else
@MainActor final class E2EDelegate: NSObject, UIApplicationDelegate {
    // The host's Metal view asks UIKit for its scene's text effects window, and making that window
    // inside the window group evaluates the group again. So the host starts before any scene connects.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        _ = E2EHost.shared
        return true
    }
}
#endif
