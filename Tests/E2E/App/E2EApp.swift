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
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    var body: some View {
        ShellWindow()
            .environment(\.terminalProbe, host.probe)
            #if os(iOS)
            .preferredColorScheme(host.options.appearance.colorScheme)
            .environment(\.openURL, OpenURLAction { [host] url in
                host.report(opened: url)
                // The system's answer tells a link it declined apart from a browser that never came forward.
                UIApplication.shared.open(url) { accepted in host.report(opened: url, accepted: accepted) }
                return .handled
            })
            .task { await host.attend() }
            #else
            .onAppear { [openWindow, host] in host.openWindow = { openWindow(id: Self.id) } }
            #endif
    }

}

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
    }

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
