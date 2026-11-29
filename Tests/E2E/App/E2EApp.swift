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
        WindowGroup { E2EWindow(host: .shared) }
            .defaultSize(width: 720, height: 494)
            #if os(macOS)
            .windowToolbarStyle(.unifiedCompact)
            #endif
    }
}

struct E2EWindow: View {
    @ObservedObject var host: E2EHost
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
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
            #endif
            .task { await host.attend() }
    }

    @ViewBuilder private var content: some View {
        let options = host.options
        if host.showsBareView {
            RendererSurface(view: host.view)
        } else if options.showsToolbar {
            #if os(macOS)
            MacToolbarWindow(ignoresSafeArea: options.hostIgnoresSafeArea, split: options.splitsToolbar)
                .toolbarBackgroundVisibility(options.showsToolbarBackground ? .visible : .automatic, for: .windowToolbar)
            #else
            PhoneToolbarWindow(ignoresSafeArea: options.hostIgnoresSafeArea)
            #endif
        } else if options.cyclesAppearance {
            ThemedWindow(theme: host.theme)
        } else {
            ShellWindow()
        }
    }
}

/// The sample's window with a theme the appearance cycle sets.
private struct ThemedWindow: View {
    let theme: TerminalTheme?
    @StateObject private var model = WindowModel()

    var body: some View {
        NavigationStack {
            TerminalView(model.tab.session, theme: theme).navigationTitle("Terminal")
        }
    }
}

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
    private var appearanceSignal: DispatchSourceSignal?
    private var laterAppearances = ["light", "custom"][...]

    func applicationWillFinishLaunching(_ notification: Notification) {
        // SwiftUI restores the frame a previous run left, so each test starts from the sample's default window.
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        // The tests pass paths as arguments, which AppKit would otherwise open as documents in place of the window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": false])
        NSWindow.allowsAutomaticWindowTabbing = false
        setAppearance(host.options.cyclesAppearance ? .dark : host.options.appearance)
        if host.options.cyclesAppearance { host.onFirstOutput = { [weak self] in self?.cycleAppearance() } }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
        host.setRendering(true)
    }

    // Connected terminal views observe their window's visibility themselves and keep their shells attached while hidden.
    func applicationWillHide(_ notification: Notification) { host.setRendering(false) }
    func applicationDidUnhide(_ notification: Notification) { host.setRendering(true) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Reports dark, then steps to light and a custom theme at each SIGUSR1 while the terminal stays attached.
    /// The capture runner sends each signal once it has checked the step before, and listens for each step on stdout.
    private func cycleAppearance() {
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.nextAppearance() }
        }
        source.activate()
        appearanceSignal = source
        report(appearance: "dark")
    }

    private func nextAppearance() {
        guard let step = laterAppearances.popFirst() else { return }
        setAppearance(step == "light" ? .light : .dark)
        host.theme = step == "custom" ? E2EHost.customTheme : nil
        report(appearance: step)
    }

    private func report(appearance step: String) {
        FileHandle.standardOutput.write(Data("appearance=\(step)\n".utf8))
    }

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
