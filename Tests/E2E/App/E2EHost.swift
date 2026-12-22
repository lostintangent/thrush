import SwiftUI
import Thrush

/// Why a check or capture in the app failed.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct E2EOptions {
    enum Test: String, CaseIterable {
        case shell, editor, log, vim, prompt, glyphs, styles, colors, links
    }
    enum Appearance: String {
        case system, light, dark

        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    /// The sample's endpoint, with the test as its path for the mock server, which serves several.
    let endpoint: URL?
    let test: Test
    let appearance: Appearance
    let keyboard: Bool
    /// The iPhone writes what it shows to its Documents folder, and starts in landscape when asked.
    let capturesState, startsInLandscape: Bool
    /// The live controller's address, and the folder the driver writes to.
    let workflow: (driver: URL, output: URL)?
    /// Where a Mac check writes what it found.
    let windowLifecycle, echo: URL?

    init(_ arguments: [String] = CommandLine.arguments) {
        func value(after key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count,
                  !arguments[index + 1].hasPrefix("--") else { return nil }
            return arguments[index + 1]
        }
        let testName = value(after: "--test")
        test = testName.flatMap(Test.init(rawValue:)) ?? .shell
        // A test alone plays from the mock server on the sample's default port.
        endpoint = (value(after: "--endpoint") ?? testName.map { _ in "http://127.0.0.1:9138" })
            .map { Self.endpoint($0, test: testName) }
        appearance = value(after: "--appearance").flatMap(Appearance.init(rawValue:)) ?? .system
        keyboard = !arguments.contains("--hide-keyboard")
        capturesState = arguments.contains("--capture-state")
        startsInLandscape = arguments.contains("--capture-landscape")
        let driver = value(after: "--workflow-driver").flatMap(URL.init(string:))
        workflow = driver.flatMap { driver in value(after: "--workflow-output").map { (driver, URL(filePath: $0)) } }
        windowLifecycle = value(after: "--window-lifecycle").map { URL(filePath: $0) }
        echo = value(after: "--echo").map { URL(filePath: $0) }
    }

    /// The runners pass an HTTP base address like http://127.0.0.1:9138, which the sample reads as a WebSocket origin.
    private static func endpoint(_ address: String, test: String?) -> URL {
        var components = URLComponents(string: address)
        let schemes = ["http": "ws", "ws": "ws", "https": "wss", "wss": "wss"]
        guard let scheme = components?.scheme.flatMap({ schemes[$0] }), components?.host != nil else {
            FileHandle.standardError.write(Data("Pass an http or ws base address, like http://127.0.0.1:9138.\n".utf8))
            exit(EXIT_FAILURE)
        }
        components?.scheme = scheme
        if let test { components?.path = "/" + test }
        return components!.url!
    }
}

/// What the end-to-end tests add around the sample's window: their options, the probe they hand its terminal view,
/// and the checks that probe starts. The sample opens every client itself.
@MainActor
final class E2EHost: ObservableObject {
    static let shared = E2EHost(options: E2EOptions())

    let view = TerminalMetalView(frame: .zero)
    let options: E2EOptions
    /// The workflow driver detaches and resumes the sample's view through the probe.
    @Published private(set) var isDetached = false
    /// The client the sample's view shows.
    private(set) var client: TerminalClient?
    private(set) var hasUsableClient = false
    var onReady: ((Bool) -> Void)?
    /// Hears each of the program's writes as the view takes it.
    var onOutput: (() -> Void)?
    #if os(macOS)
    /// Opens the terminal's window scene again once it has closed.
    var openWindow: (() -> Void)?
    /// The window check closes the app's only window and opens it again, so the app keeps running meanwhile.
    var keepsRunningWithoutWindows = false
    #endif

    init(options: E2EOptions) {
        self.options = options
        // Captures and frame counts need the cursor to hold still.
        view.prefersNonBlinkingCursor = true
        if let endpoint = options.endpoint {
            // The sample reads its server from user defaults, as `-server URL` on its command line would set it.
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["server"] = endpoint.absoluteString
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
    }

    var probe: TerminalView.Probe {
        TerminalView.Probe(metalView: view, isVisible: options.workflow == nil ? nil : true,
                           isInForeground: isDetached ? false : nil,
                           observe: { [weak self] in self?.observe($0) },
                           prepare: { [weak self] in await self?.prepare($0) })
    }

    #if os(iOS)
    /// Runs beside the window while it shows, with the iPhone's orientation, keyboard and capture state.
    func attend() async {
        var capture: (() -> Void)?
        var oriented = false
        var focused = !options.keyboard
        while true {
            if let root = view.window?.rootViewController?.view, let scene = root.window?.windowScene {
                if capture == nil { capture = PhoneCapture.observe(self, view: view, in: root) ?? {} }
                capture?()
                if scene.activationState == .foregroundActive {
                    if !oriented { PhoneCapture.orient(scene, options) }
                    oriented = true
                    if !focused, hasUsableClient {
                        focused = view.focusInput()
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    /// Tells the mock server about each link the sample's view hands to the system, and then the system's
    /// answer, so a links test whose browser never comes forward can say how far the link got.
    nonisolated func report(opened url: URL, accepted: Bool? = nil) {
        guard options.test == .links, let endpoint = options.endpoint,
              var address = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return }
        address.scheme = endpoint.scheme == "wss" ? "https" : "http"
        address.path = "/opened"
        address.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        if let accepted { address.queryItems?.append(URLQueryItem(name: "accepted", value: accepted ? "1" : "0")) }
        var request = URLRequest(url: address.url!)
        request.httpMethod = "POST"
        URLSession.shared.dataTask(with: request).resume()
    }
    #endif

    /// Runs before the sample's view first shows each client.
    private func prepare(_ next: TerminalClient) async {
        let first = client == nil
        client = next
        hasUsableClient = false
        guard first else { return }
        if let (control, output) = options.workflow {
            WorkflowDriver(control: control, output: output, view: view, client: next) { [weak self] in self?.isDetached = !$0 }
                .start()
        }
        #if os(macOS)
        while view.window == nil { try? await Task.sleep(for: .milliseconds(10)) }
        if let window = view.window { startCheck(of: window) }
        #endif
    }

    private func observe(_ change: TerminalView.Probe.Change) {
        guard let client else { return }
        switch change {
        case .ready(let resumed):
            if options.test == .glyphs {
                view.selection = .init(anchor: .init(row: 1, column: 2), head: .init(row: 1, column: 2))
            }
            if !resumed { markClientUsable(client) }
            onReady?(resumed)
        case .output:
            markClientUsable(client)
            onOutput?()
        }
    }

    private func markClientUsable(_ client: TerminalClient) {
        guard client.status != .closed, !hasUsableClient else { return }
        hasUsableClient = true
    }
}
