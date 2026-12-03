import Foundation
import Thrush
#if os(iOS)
import UIKit
#endif

/// Opt-in metadata for simulator captures. The screenshot oracle checks the framebuffer separately.
@MainActor
enum PhoneCapture {
    struct Toolbar: Encodable, Equatable {
        let canvasFrame, safeAreaFrame, navigationBarFrame, firstCellFrame: CGRect
    }

    struct State: Encodable, Equatable {
        let test, appearance, orientation: String
        let pid: Int32
        var generation: UInt64 = 0
        var gpuCompleted = false
        var rowsPrepared = 0, glyphUploads = 0
        var cellGridPixels: CGRect?
        let columns, rows: Int
        var windowPoints, gridFrame: CGRect
        let displayScale: CGFloat
        var keyboardHeight, accessoryHeight: CGFloat
        /// The key row's controls, left to right, in `windowPoints` coordinates.
        var keys: [CGRect] = []
        let selection: [Int]?
        var cursorSpinner: CGRect?
        var cursorSpinnerLabel: String?
        var cursorCellFrame, firstCellFrame: CGRect?
        var keyboardLanguage: String?
        var toolbar: Toolbar?
        /// The style UIKit last gave the scene's status bar: default, lightContent or darkContent.
        var statusBarStyle: String?
        var reducesMotion = false
        var historyOffset = 0
        var showsLatest = false
        /// Each swipe's lift so far: seconds since 1970, points moved under the finger, and points per second.
        var scrollReleases: [[Double]] = []
    }

    /// UIKit can move the completed drawable or its keyboard without changing a pixel inside it.
    struct Drawing: Equatable {
        let test: String
        let generation: UInt64
        let size: Terminal.Size
        let drawableSize: CGSize
        let scale: CGFloat
        let fontSize: CGFloat?
        let theme: TerminalTheme
        let selection: [Int]?
        let historyOffset: Int

        init?(state: State, generation: UInt64?, size: Terminal.Size?, drawableSize: CGSize,
              fontSize: CGFloat?, theme: TerminalTheme, historyOffset: Int) {
            guard let generation, let size else { return nil }
            self.test = state.test
            self.generation = generation
            self.size = size
            self.drawableSize = drawableSize
            self.scale = state.displayScale
            self.fontSize = fontSize
            self.theme = theme
            self.selection = state.selection
            self.historyOffset = historyOffset
        }

        func fits(_ state: State) -> Bool {
            size.columns == state.columns && size.rows == state.rows
                && (state.gridFrame.width * scale).rounded() == drawableSize.width
                && (state.gridFrame.height * scale).rounded() == drawableSize.height
        }
    }

    struct Submission {
        let time: Double
        let drawing: Drawing
        let cells: CGRect
        var measurement: FrameMeasurement?

        mutating func complete(_ frame: FrameMeasurement) {
            guard frame.submittedAt == time, frame.gpuCompleted, frame.generation == drawing.generation else { return }
            measurement = frame
        }

        func applying(to state: State, drawing current: Drawing?) -> State {
            guard current == drawing, drawing.fits(state), let measurement else { return state }
            var state = state
            state.generation = measurement.generation
            state.gpuCompleted = true
            state.rowsPrepared = measurement.rowsPrepared
            state.glyphUploads = measurement.glyphUploads
            state.cellGridPixels = cells
            return state
        }
    }

    #if os(iOS)
    static func observe(_ host: E2EHost, view: TerminalMetalView, in root: UIView) -> (() -> Void)? {
        guard CommandLine.arguments.contains("--capture-state") else { return nil }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in PhoneCapture.writeRunningAnimations() }
        }, animationsNotification as CFString, nil, .deliverImmediately)
        let destination = URL.documentsDirectory.appending(path: "capture-state.json")
        var releases: [[Double]] = []
        let layout: () -> (state: State, drawing: Drawing?)? = { [weak host, weak view, weak root] in
            guard let host, let view, let root, let scene = root.window?.windowScene, !root.bounds.isEmpty else { return nil }
            let appearance = view.resolvedTheme == .dark ? "dark" : view.resolvedTheme == .light ? "light" : "custom"
            let selection = view.selection.map { [$0.anchorRow, $0.anchorColumn, $0.headRow, $0.headColumn] }
            let input = view.subviews.first(where: \.isFirstResponder)
            let accessory = input?.inputAccessoryView
            var state = State(test: host.options.test.rawValue, appearance: appearance,
                orientation: scene.effectiveGeometry.interfaceOrientation.isLandscape ? "landscape" : "portrait",
                pid: ProcessInfo.processInfo.processIdentifier,
                columns: view.gridSize?.columns ?? 0, rows: view.gridSize?.rows ?? 0,
                windowPoints: root.bounds, gridFrame: view.convert(view.bounds, to: root),
                displayScale: view.traitCollection.displayScale, keyboardHeight: root.keyboardLayoutGuide.layoutFrame.height,
                accessoryHeight: accessory?.window == nil ? 0 : accessory?.bounds.height ?? 0,
                keys: keyFrames(of: accessory, in: root), selection: selection)
            state.cursorCellFrame = view.cursorCellFrameInWindow
            if host.options.test.capturesSessionState {
                state.cursorSpinner = view.cursorSpinnerFrameInWindow
                state.cursorSpinnerLabel = view.subviews.first {
                    $0 is UIActivityIndicatorView && !$0.isHidden && $0.isAccessibilityElement
                        && $0.accessibilityIdentifier == "terminal.cursorSpinner"
                }?.accessibilityLabel
                state.firstCellFrame = view.cellFrameInWindow(row: 0, column: 0)
                state.keyboardLanguage = input?.textInputMode?.primaryLanguage
            }
            if host.options.showsToolbar { state.toolbar = PhoneToolbarWindow.measure(view) }
            state.statusBarStyle = scene.statusBarManager.map {
                switch $0.statusBarStyle {
                case .lightContent: "lightContent"
                case .darkContent: "darkContent"
                default: "default"
                }
            }
            state.reducesMotion = view.reducesMotion
            // How many rows back from the latest the view reads, the way a person scrolls through history.
            let viewport = view.viewport
            state.historyOffset = max(0, viewport.latest - viewport.position + viewport.rowHeight - 1) / viewport.rowHeight
            state.showsLatest = showsLatest(in: root)
            // Every swipe draws before the next one lifts, so each lift is seen here at least once.
            if let lift = view.lastScrollRelease, lift.time != releases.last?.first {
                releases.append([lift.time, lift.travel, lift.velocity])
            }
            state.scrollReleases = releases
            let drawing = Drawing(state: state, generation: view.snapshot?.generation, size: view.snapshot?.size,
                                  drawableSize: view.drawableSize, fontSize: view.fontSize,
                                  theme: view.resolvedTheme, historyOffset: view.viewport.offset)
            return (state, drawing)
        }
        var lastWritten: State?
        func write(_ state: State) {
            guard state != lastWritten else { return }
            do {
                try JSONEncoder().encode(state).write(to: destination, options: .atomic)
                lastWritten = state
            } catch {
                FileHandle.standardError.write(Data("Could not record capture state: \(error)\n".utf8))
            }
        }
        var latest: Submission?
        func writeLatest() {
            guard let current = layout() else { return }
            write(latest?.applying(to: current.state, drawing: current.drawing) ?? current.state)
        }
        view.onFrameSubmitted = { time, size, cells in
            latest = nil
            guard let current = layout() else { return }
            if let drawing = current.drawing, drawing.size == size {
                latest = Submission(time: time, drawing: drawing, cells: cells)
            }
            write(current.state)
        }
        view.onFrame = { frame in
            latest?.complete(frame)
            writeLatest()
        }
        return writeLatest
    }

    /// The accessory lives in the keyboard's window, so its controls convert through the scene.
    static func keyFrames(of accessory: UIView?, in root: UIView) -> [CGRect] {
        guard let accessory, accessory.window != nil, let scene = root.window?.windowScene?.coordinateSpace else { return [] }
        func buttons(in view: UIView) -> [UIButton] {
            view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
        }
        return buttons(in: accessory).filter { !$0.isHidden }
            .map { root.convert($0.convert($0.bounds, to: scene), from: scene) }
            .sorted { $0.minX < $1.minX }
    }

    private static func showsLatest(in view: UIView) -> Bool {
        view.accessibilityIdentifier == "terminal.latest" ? !view.isHidden : view.subviews.contains { showsLatest(in: $0) }
    }

    /// XCTest waits up to a minute before each action for the animations UIKit started to stop. When the harness sees
    /// it waiting far longer than any animation the app runs, it posts this Darwin notification, and the app writes
    /// every animation still running in its windows to running-animations.json, so the one XCTest waits on is named.
    static let animationsNotification = "app.thrush.e2e.animations"

    struct RunningAnimation: Encodable {
        /// The classes of the views from the window down to the layer's own view.
        let views: String
        let layer, key, animation: String
        let keyPath: String?
        /// The animation's delegate, and whether it's UIKit's animation state, whose starts and stops XCTest counts.
        let delegate: String?
        let uikit: Bool
        /// The layer's bounds in its window, and whether it or a layer above it is hidden.
        let frame: CGRect
        let hidden: Bool
        /// Seconds since the animation began, and how long one pass lasts.
        let age, duration: Double
        let repeatCount: Float
        /// The animation's speed times its layer's. A layer whose speed is 0 holds its animations still.
        let speed: Float
    }

    static func writeRunningAnimations() {
        let now = CACurrentMediaTime()
        let uikit: AnyClass? = NSClassFromString("UIViewAnimationState")
        var windows: [String] = [], animations: [RunningAnimation] = []
        func visit(_ layer: CALayer, in window: UIWindow, views: [String], hidden: Bool) {
            let views = views + ((layer.delegate as? UIView).map { ["\(type(of: $0))"] } ?? [])
            let hidden = hidden || layer.isHidden
            for key in layer.animationKeys() ?? [] {
                guard let animation = layer.animation(forKey: key) else { continue }
                animations.append(RunningAnimation(
                    views: views.joined(separator: " > "), layer: "\(type(of: layer))", key: key,
                    animation: "\(type(of: animation))", keyPath: (animation as? CAPropertyAnimation)?.keyPath,
                    delegate: animation.delegate.map { "\(type(of: $0))" },
                    uikit: uikit.map { (animation.delegate as? NSObject)?.isKind(of: $0) == true } ?? false,
                    frame: layer.convert(layer.bounds, to: window.layer), hidden: hidden,
                    age: now - layer.convertTime(animation.beginTime, to: nil), duration: animation.duration,
                    repeatCount: animation.repeatCount, speed: animation.speed * layer.speed))
            }
            for sublayer in layer.sublayers ?? [] { visit(sublayer, in: window, views: views, hidden: hidden) }
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                windows.append("\(type(of: window))\(window.isHidden ? " (hidden)" : "")")
                visit(window.layer, in: window, views: [], hidden: false)
            }
        }
        struct Report: Encodable {
            let time: Double
            let windows: [String]
            let animations: [RunningAnimation]
        }
        let encoder = JSONEncoder()
        // An animation that repeats forever has an infinite repeat count, which JSON has no number for.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf",
                                                                      nan: "nan")
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let report = Report(time: Date.now.timeIntervalSince1970, windows: windows,
                                animations: animations.sorted { $0.age > $1.age })
            try encoder.encode(report).write(to: URL.documentsDirectory.appending(path: "running-animations.json"),
                                             options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Could not record running animations: \(error)\n".utf8))
        }
    }

    /// The simulated Duo's resizable scene doesn't turn with the device, so a UI test turns it by posting this
    /// Darwin notification, which leaves the keyboard up through the turn.
    static let turnNotification = "app.thrush.e2e.turn"

    static func orient(_ scene: UIScene) {
        guard let window = scene as? UIWindowScene else { return }
        if CommandLine.arguments.contains("--capture-state") {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
                Task { @MainActor in
                    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
                    PhoneCapture.turn(scene, landscape: !scene.effectiveGeometry.interfaceOrientation.isLandscape)
                }
            }, turnNotification as CFString, nil, .deliverImmediately)
        }
        if CommandLine.arguments.contains("--capture-landscape") { turn(window, landscape: true) }
    }

    private static func turn(_ scene: UIWindowScene, landscape: Bool) {
        guard scene.effectiveGeometry.interfaceOrientation.isLandscape != landscape else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeLeft : .portrait)) { error in
            FileHandle.standardError.write(Data("Turn request failed: \(error)\n".utf8))
        }
    }
    #endif
}
