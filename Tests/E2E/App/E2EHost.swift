import SwiftUI
import Thrush

/// Why a check, capture or benchmark in the app failed.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct E2EOptions {
    enum Test: String, CaseIterable {
        case shell, editor, log, vim, prompt, glyphs, styles, colors, links
        case spinnerOpening = "spinner-opening", spinnerReconnecting = "spinner-reconnecting"
        case closed = "shell-closed"

        var capturesSessionState: Bool {
            switch self {
            case .spinnerOpening, .spinnerReconnecting, .closed: true
            default: false
            }
        }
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
    let cyclesAppearance: Bool
    let keyboard: Bool
    /// Where the app benchmark writes its report.
    let benchmarkURL: URL?
    /// The app benchmark records a timing it misses rather than failing the run, as on a hosted runner.
    let recordsTiming: Bool
    let runsWorkflowDriver: Bool
    let showsToolbar: Bool
    /// The toolbar window adds the `.ignoresSafeArea()` apps wrote before the view extended under bars itself.
    let hostIgnoresSafeArea: Bool
    /// The Mac toolbar window puts the terminal view in a split view's detail,
    /// beside a sidebar with its own toolbar item.
    let splitsToolbar: Bool
    /// The Mac toolbar window keeps the window toolbar's background, which a split view draws per column.
    let showsToolbarBackground: Bool
    let frameTraceURL: URL?

    init(_ arguments: [String] = CommandLine.arguments) {
        func value(after key: String) -> String? {
            guard let index = arguments.firstIndex(of: key), index + 1 < arguments.count,
                  !arguments[index + 1].hasPrefix("--") else { return nil }
            return arguments[index + 1]
        }
        showsToolbar = arguments.contains("--toolbar")
        hostIgnoresSafeArea = arguments.contains("--host-ignores-safe-area")
        splitsToolbar = value(after: "--toolbar") == "split"
        showsToolbarBackground = arguments.contains("--toolbar-background")
        runsWorkflowDriver = value(after: "--workflow-driver") != nil && value(after: "--workflow-output") != nil
        frameTraceURL = runsWorkflowDriver && arguments.contains("--trace-lifecycle-frames")
            ? value(after: "--workflow-output").map { URL(fileURLWithPath: $0).appending(path: "native-wire.jsonl") } : nil
        let testName = value(after: "--test")
        test = testName.flatMap(Test.init(rawValue:)) ?? .shell
        // A test alone plays from the mock server on the sample's default port.
        endpoint = (value(after: "--endpoint") ?? testName.map { _ in "http://127.0.0.1:9138" })
            .map { Self.endpoint($0, test: testName) }
        appearance = value(after: "--appearance").flatMap(Appearance.init(rawValue:)) ?? .system
        cyclesAppearance = arguments.contains("--cycle-appearance")
        if arguments.contains("--benchmark") {
            benchmarkURL = value(after: "--benchmark").map { URL(fileURLWithPath: $0) }
                ?? URL.documentsDirectory.appending(path: "app.json")
        } else {
            benchmarkURL = nil
        }
        recordsTiming = arguments.contains("--record-timing")
        keyboard = arguments.contains("--keyboard") || (!arguments.contains("--hide-keyboard") && benchmarkURL == nil)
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
/// and the checks and benchmarks that probe starts. The sample opens every session itself.
@MainActor
final class E2EHost: ObservableObject {
    static let shared = E2EHost(options: E2EOptions())

    let view = TerminalMetalView(frame: .zero)
    let options: E2EOptions
    @Published var theme: TerminalTheme?
    /// The workflow driver detaches and resumes the sample's view through the probe.
    @Published private(set) var isDetached = false
    /// The app benchmark draws on the bare view, then types into the sample's window.
    @Published private(set) var showsBareView: Bool
    /// The session the sample's view shows.
    private(set) var session: TerminalSession?
    private(set) var hasUsableSession = false
    var onReady: ((Bool) -> Void)?
    var onFirstOutput: (() -> Void)?
    var onFirstUsable: (() -> Void)?
    private let trace: WorkflowFrameTrace?
    private var nextShellTrace: (any WebSocketFrameTrace)?
    private var benchmarkTask: Task<Void, Never>?
    private var benchmarkStarted = false
    private var isRendering = false

    init(options: E2EOptions) {
        self.options = options
        showsBareView = options.benchmarkURL != nil
        // Captures and frame counts need the cursor to hold still. The app benchmark blinks it on purpose.
        view.prefersNonBlinkingCursor = true
        if let endpoint = options.endpoint {
            // The sample reads its endpoint from user defaults, as `-endpoint URL` on its command line would set it.
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["endpoint"] = endpoint.absoluteString
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        }
        do {
            trace = try options.frameTraceURL.map(WorkflowFrameTrace.init)
        } catch {
            FileHandle.standardError.write(Data("Could not open the frame trace: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
        nextShellTrace = trace
        if options.benchmarkURL != nil {
            view.onGridSizeChange = { [weak self] _ in self?.scheduleBenchmark() }
        }
    }

    var probe: TerminalView.Probe {
        let assumesVisible = options.benchmarkURL != nil || options.runsWorkflowDriver || options.cyclesAppearance
        return TerminalView.Probe(metalView: view, isVisible: isDetached ? false : assumesVisible ? true : nil,
                                  observe: { [weak self] in self?.observe($0) },
                                  prepare: { [weak self] in await self?.prepare($0) })
    }

    /// The app benchmark draws while the app is in front, and its Mac app pauses while hidden.
    func setRendering(_ rendering: Bool) {
        guard options.benchmarkURL != nil, isRendering != rendering else { return }
        isRendering = rendering
        view.setDrawingVisible(rendering)
        if rendering { scheduleBenchmark() }
    }

    /// Runs beside the window while it shows: the app benchmark's focus on the Mac, and the iPhone's
    /// orientation, keyboard and capture state.
    func attend() async {
        #if os(macOS)
        guard options.benchmarkURL != nil else { return }
        while view.window == nil {
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
        view.focusInput()
        #else
        var capture: (() -> Void)?
        var oriented = false
        var focused = !options.keyboard
        while true {
            if let root = view.window?.rootViewController?.view, let scene = root.window?.windowScene {
                if capture == nil { capture = PhoneCapture.observe(self, view: view, in: root) ?? {} }
                capture?()
                if scene.activationState == .foregroundActive {
                    if !oriented { PhoneCapture.orient(scene) }
                    oriented = true
                    if !focused, options.showsToolbar || hasUsableSession || options.benchmarkURL != nil {
                        focused = view.focusInput()
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        #endif
    }

    #if os(iOS)
    func sceneChanged(to phase: ScenePhase) { setRendering(phase != .background) }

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

    /// Runs before the sample's view first shows each session, so a trace hears its first attachment.
    private func prepare(_ next: TerminalSession) async {
        if let trace = nextShellTrace {
            nextShellTrace = nil
            await next.actor.trace(with: trace)
        }
        let first = session == nil
        session = next
        hasUsableSession = false
        #if os(macOS)
        onFirstUsable = { [weak self] in self?.view.focusInput() }
        #endif
        guard first else { return }
        if options.runsWorkflowDriver { startWorkflowDriver(next) }
        #if os(macOS)
        while view.window == nil { try? await Task.sleep(for: .milliseconds(10)) }
        if let window = view.window {
            MacSpinnerCapture.startIfRequested(host: self, window: window)
            MacWindowLifecycleProbe.startIfRequested(host: self, window: window)
        }
        #endif
    }

    private func startWorkflowDriver(_ first: TerminalSession) {
        WorkflowDriver.startIfRequested(view: view, session: first, trace: trace, setActive: { [weak self] in
            self?.isDetached = !$0
        }) { sockets, received, activate in
            let previous = self.session
            self.nextShellTrace = self.trace?.continuing(after: sockets, received: received)
            defer { self.nextShellTrace = nil }
            try activate()
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while self.session === previous, .now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            guard let next = self.session, next !== previous else {
                throw URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: "The app’s New Shell button did not open a new session."])
            }
            return next
        }
    }

    private func observe(_ event: TerminalView.Probe.Event) {
        guard let session else { return }
        switch event {
        case .ready(let resumed):
            if options.test == .glyphs {
                view.selection = .init(anchorRow: 1, anchorColumn: 2, headRow: 1, headColumn: 2)
            }
            if !resumed { markSessionUsable(session) }
            onReady?(resumed)
        case .output:
            markSessionUsable(session)
            let first = onFirstOutput
            onFirstOutput = nil
            first?()
        }
    }

    private func markSessionUsable(_ session: TerminalSession) {
        guard session.state != .closed, !hasUsableSession else { return }
        hasUsableSession = true
        onFirstUsable?()
        onFirstUsable = nil
    }

    private func scheduleBenchmark() {
        guard !benchmarkStarted, isRendering, let url = options.benchmarkURL, view.gridSize != nil else { return }
        benchmarkStarted = true
        benchmarkTask = Task {
            guard isRendering, let size = view.gridSize else {
                benchmarkStarted = false
                return
            }
            var success = true
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await AppBenchmark.run(in: self, size: size, reportURL: url, recordsTiming: options.recordsTiming)
            } catch {
                success = false
                let message = "Thrush app benchmark failed: \(error)\n"
                FileHandle.standardError.write(Data(message.utf8))
                try? message.write(to: url.deletingLastPathComponent().appending(path: "app-error.txt"),
                                   atomically: true, encoding: .utf8)
            }
            #if os(macOS)
            if success { NSApp.terminate(nil) } else { exit(EXIT_FAILURE) }
            #endif
        }
    }

    /// Swaps the bare view for the sample's window, which opens its session on the same view,
    /// and returns that session once its first output shows.
    func showSample() async throws -> TerminalSession {
        var shown = false
        onFirstOutput = { shown = true }
        showsBareView = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !shown {
            guard .now < deadline else {
                throw Failure("The sample's window showed no output from \(options.endpoint?.absoluteString ?? "its endpoint") within 30 s.")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let session else { throw Failure("The sample's window showed output without a session.") }
        return session
    }

    static var customTheme: TerminalTheme {
        func rgb(_ hex: UInt32) -> Terminal.RGB {
            .init(red: UInt8(hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8), blue: UInt8(truncatingIfNeeded: hex))
        }
        // The tests supply the Ember palette from the design doc. The font and grid metrics stay the same.
        return TerminalTheme(palette: .init(foreground: rgb(0xEEE4D6), background: rgb(0x1C1A18), ansi: [
            0x12110F, 0xDE8676, 0xA6BD89, 0xDDB278, 0x98ABD0, 0xC99DAF, 0x88B9B0, 0xCFC2AD,
            0x978C80, 0xF0A493, 0xBFDAA1, 0xF4CF93, 0xB5C9E8, 0xE3B9C9, 0xA6D4CB, 0xF8EEDD,
        ].map(rgb)), cursor: rgb(0xF0D9B4), cursorInk: rgb(0x1C1A18), selection: rgb(0x78634E),
        selectionInk: rgb(0xFFF4E1))
    }

}
