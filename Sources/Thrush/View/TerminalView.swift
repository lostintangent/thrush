import QuartzCore
import SwiftUI
import ThrushCore

/// A view that shows a terminal client. It keeps the client attached and its terminal current while hidden, and
/// draws nothing until it shows. Keep the client in a model that outlives the view's SwiftUI updates.
///
/// Like a SwiftUI background, the view's canvas extends under any bar, toolbar or safe area its frame meets,
/// while its grid stays inside the safe area. On iPhone the grid is the rows that fit above the keyboard, so a
/// full-screen program lays out its whole page there, and at a prompt the cursor's row rides just above the key row.
/// With the keyboard down, iPhone rows run on under the home indicator.
@MainActor public struct TerminalView: View {
    private let client: TerminalClient
    private let isActive: Bool
    private let theme: TerminalTheme?
    private let fontFamily: String?
    private let fontSize: CGFloat?
    private let cursorBlinks: Bool
    private let cursorShape: Terminal.CursorShape
    private let confirmPaste: (@MainActor (String) async -> Bool)?
    #if os(iOS)
    private let showsKeyRow: Bool
    #else
    private let optionAsMeta: OptionKeys
    private let menuItems: (@MainActor () -> [NSMenuItem])?
    #endif

    #if os(iOS)
    /// Creates a terminal view for a client, using the system appearance unless a theme is supplied.
    /// The view shows the client and the key row above the keyboard.
    ///
    /// - Parameters:
    ///   - client: The client whose output and input the view presents.
    ///   - isActive: Pass `false` while hiding a tab that remains in the view hierarchy. The view keeps its client
    ///     attached and draws nothing until it shows.
    ///   - theme: A theme override. The default follows the system appearance.
    ///   - fontFamily: The family of an installed monospaced font, such as `"Menlo"`. The default is the system's
    ///     monospaced font, which a family that isn't installed falls back to as well.
    ///   - fontSize: A size in points, from 6 through 96. The default is 13, following Dynamic Type up to the largest
    ///     standard size.
    ///   - cursorBlinks: Pass `false` to keep the cursor solid while the terminal takes typing. Either way, a block
    ///     cursor draws hollow while it doesn't, and the cursor holds steady when the program asks for a steady one
    ///     or the system's Prefer Non-Blinking Cursor setting is on.
    ///   - cursorShape: The cursor's shape until the program asks for its own, such as a bar while an editor inserts.
    ///     The default is a block. A program that asks for the default, as many do as they exit, gets this one back.
    ///   - confirmPaste: Asks before a paste or dropped text would press Return, because it holds a line break and the
    ///     program hasn't turned bracketed paste on, so each line runs as if typed. It gets the text and returns
    ///     whether to paste it. An answer that comes back after the view shows another client, or its shell is
    ///     replaced, is discarded. The default pastes everything straight away.
    ///   - showsKeyRow: Pass `false` to hide the key row of Esc, Ctrl, Tab and arrow keys above the software
    ///     keyboard. The row is shown by default.
    public init(_ client: TerminalClient, isActive: Bool = true, theme: TerminalTheme? = nil,
                fontFamily: String? = nil, fontSize: CGFloat? = nil, cursorBlinks: Bool = true,
                cursorShape: Terminal.CursorShape = .block,
                confirmPaste: (@MainActor (String) async -> Bool)? = nil, showsKeyRow: Bool = true) {
        self.client = client
        self.isActive = isActive
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.cursorBlinks = cursorBlinks
        self.cursorShape = cursorShape
        self.confirmPaste = confirmPaste
        self.showsKeyRow = showsKeyRow
    }
    #else
    /// Creates a terminal view for a client, using the system appearance unless a theme is supplied.
    ///
    /// - Parameters:
    ///   - client: The client whose output and input the view presents.
    ///   - isActive: Pass `false` while hiding a tab that remains in the view hierarchy. The view keeps its client
    ///     attached and draws nothing until it shows.
    ///   - theme: A theme override. The default follows the system appearance.
    ///   - fontFamily: The family of an installed monospaced font, such as `"Menlo"`. The default is the system's
    ///     monospaced font, which a family that isn't installed falls back to as well.
    ///   - fontSize: A size in points, from 6 through 96. The default is 13.
    ///   - cursorBlinks: Pass `false` to keep the cursor solid while the terminal takes typing. Either way, a block
    ///     cursor draws hollow while it doesn't, and the cursor holds steady when the program asks for a steady one
    ///     or the system's Prefer Non-Blinking Cursor setting is on.
    ///   - cursorShape: The cursor's shape until the program asks for its own, such as a bar while an editor inserts.
    ///     The default is a block. A program that asks for the default, as many do as they exit, gets this one back.
    ///   - confirmPaste: Asks before a paste or dropped text would press Return, because it holds a line break and the
    ///     program hasn't turned bracketed paste on, so each line runs as if typed. It gets the text and returns
    ///     whether to paste it. An answer that comes back after the view shows another client, or its shell is
    ///     replaced, is discarded. The default pastes everything straight away.
    ///   - optionAsMeta: The Option keys that are Meta, so Option-B reaches the program as Escape and B rather than
    ///     typing ∫. The default is neither, so Option types é and ∂ as it does in any Mac app. Dead keys on a Meta
    ///     side are Meta too, and the other Option key keeps typing.
    ///   - menuItems: Items for the terminal's menu, which it adds after a separator below Select All, and offers to
    ///     VoiceOver as custom actions. The view asks each time, so a title can follow the app's state.
    public init(_ client: TerminalClient, isActive: Bool = true, theme: TerminalTheme? = nil,
                fontFamily: String? = nil, fontSize: CGFloat? = nil, cursorBlinks: Bool = true,
                cursorShape: Terminal.CursorShape = .block,
                confirmPaste: (@MainActor (String) async -> Bool)? = nil, optionAsMeta: OptionKeys = [],
                menuItems: (@MainActor () -> [NSMenuItem])? = nil) {
        self.client = client
        self.isActive = isActive
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.cursorBlinks = cursorBlinks
        self.cursorShape = cursorShape
        self.confirmPaste = confirmPaste
        self.optionAsMeta = optionAsMeta
        self.menuItems = menuItems
    }

    /// The Option keys on a Mac keyboard, left and right.
    public struct OptionKeys: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        /// The Option key left of the space bar.
        public static let left = Self(rawValue: 1)
        /// The Option key right of the space bar.
        public static let right = Self(rawValue: 2)
        /// Both Option keys.
        public static let both: Self = [.left, .right]
    }
    #endif

    /// How the end-to-end tests, benchmarks and other tests reach inside each terminal view in an app they don't own,
    /// set with `.environment(\.terminalProbe, probe)` above it.
    package struct Probe {
        package enum Change {
            /// The shell is ready, or a resumed shell awaits its replay.
            case ready(resumed: Bool)
            /// Output from the wire reached the screen.
            case output
        }

        /// A native view to present instead of a new one, so a check can drive it directly.
        package var metalView: TerminalMetalView?
        /// Overrides whether the window shows the view. `true` shows it when the window can't be seen, as on a
        /// headless runner, and `false` hides it as a hidden tab would.
        package var isVisible: Bool?
        /// Overrides whether the app is in the foreground. `false` lets the client go, as an iPhone app in the
        /// background does, so a check can detach and resume a view on either platform.
        package var isInForeground: Bool?
        /// Called on the main actor for each change.
        package var observe: ((Change) -> Void)?
        /// Runs before the view first shows each client, so a check can trace its first attachment.
        package var prepare: (@MainActor (TerminalClient) async -> Void)?

        package init(metalView: TerminalMetalView? = nil, isVisible: Bool? = nil, isInForeground: Bool? = nil,
                     observe: ((Change) -> Void)? = nil, prepare: (@MainActor (TerminalClient) async -> Void)? = nil) {
            self.metalView = metalView
            self.isVisible = isVisible
            self.isInForeground = isInForeground
            self.observe = observe
            self.prepare = prepare
        }
    }

    // SwiftUI may retain a tab or navigation destination's native view while it is offscreen. The coordinator keeps the
    // client attached until SwiftUI removes the view, and combines appearance callbacks with actual window and scene
    // visibility to decide whether it shows.
    @StateObject private var coordinator = Coordinator()

    /// The terminal surface for this client.
    public var body: some View {
        Representable(view: self, coordinator: coordinator)
            // The canvas insets the grid itself, from the native safe area.
            .ignoresSafeArea()
            .onAppear { coordinator.setPresented(true) }
            .onDisappear { coordinator.setPresented(false) }
            #if os(iOS)
            .toolbarColorScheme(coordinator.barScheme, for: .navigationBar)
            .toolbarColorScheme(coordinator.statusBarScheme, for: .statusBar)
            #endif
    }

    fileprivate func makeCanvas(_ coordinator: Coordinator, probe: Probe) -> CanvasView {
        let canvas = CanvasView(metalView: probe.metalView ?? TerminalMetalView(frame: .zero))
        coordinator.bind(canvas)
        return canvas
    }

    @MainActor fileprivate final class Coordinator: ObservableObject {
        /// The client's states as a person sees them. Every way the client waits for a shell is connecting.
        private enum Phase: Equatable {
            case idle, connecting, connected, displaced, closed
        }
        private weak var canvas: CanvasView?
        private var metalView: TerminalMetalView? { canvas?.metalView }
        #if os(iOS)
        /// A navigation bar over the view takes the scheme of the background it draws, so its title stays readable.
        @Published private(set) var barScheme: ColorScheme?
        /// The status bar takes the scheme while the view runs beneath it, so the clock stays readable.
        @Published private(set) var statusBarScheme: ColorScheme?
        #endif
        private var view: TerminalView?
        private var probe = Probe()
        /// Whether the view holds its client, from its first measured grid until SwiftUI removes it, and on iPhone
        /// while the app is in the foreground. It keeps reading output, shown or not.
        private var attached = false
        /// Whether a person sees the view. A hidden view takes no input and reports no focus.
        private var shown = false
        private var reportedFocus = false
        private var isPresented = false
        private var drawingVisible = false
        /// Each attachment is one lifetime. Work stamped with an earlier one stops, as it does on the client actor.
        private var lifetime: UInt64 = 0
        /// The lifetime the view began on its client as it attached, which its show and hide name.
        private var clientLifetime: UInt64 = 0
        private var shellRevision: UInt64 = 0
        private var output: OutputMailbox?
        private var reader: Task<Void, Never>?
        private var actions: Task<Void, Never>?
        private var spinnerDelay: Task<Void, Never>?
        private var announcedReconnect = false
        private var phase = Phase.idle {
            didSet {
                guard phase != oldValue else { return }
                if phase != .connecting { announcedReconnect = false }
                updateSpinner()
            }
        }
        /// Whether the view was handed a screen. While connecting, it says "Reconnecting".
        private var hasScreen = false {
            didSet { if hasScreen != oldValue, phase == .connecting { updateSpinner() } }
        }
        private var size: Terminal.Size?
        private var deliveredClose = false
        private var finishingCloseStamp: UInt64?

        fileprivate func bind(_ canvas: CanvasView) {
            self.canvas = canvas
            // The view draws once it shows.
            canvas.metalView.setDrawingVisible(false)
            canvas.onVisibility = { [weak self] in self?.updateActivity() }
            #if os(iOS)
            canvas.onBarSchemeChange = { [weak self] in
                // Layout reports the scheme, and SwiftUI can't observe a change during its own update.
                // UIKit holds a status bar request made during a commit until the next one, so the hop
                // lays SwiftUI out with the new scheme and asks for the style again.
                Task { @MainActor in
                    guard let self, let canvas = self.canvas else { return }
                    self.barScheme = canvas.barScheme
                    self.statusBarScheme = canvas.statusBarScheme
                    canvas.window?.layoutIfNeeded()
                    (canvas.next as? UIViewController)?.setNeedsStatusBarAppearanceUpdate()
                }
            }
            #endif
            canvas.metalView.onGridSizeChange = { [weak self] in self?.resize($0) }
            canvas.metalView.onThemeChange = { [weak self] theme in
                self?.perform { client, _ in await client.actor.setPalette(theme.palette, cursor: theme.cursor) }
            }
            canvas.metalView.onMetricsChange = { [weak self] metrics in
                self?.perform { client, _ in await client.actor.setCellPixels(metrics.cellPixels) }
            }
            canvas.metalView.beforeOutputDraw = { [weak self] in self?.presentOutput() }
            canvas.metalView.onInput = { [weak self] in self?.input($0) }
            canvas.metalView.onInputFocusChange = { [weak self] in self?.updateFocus() }
        }

        /// Takes the view's latest settings. `fades` says the transaction animates, so a change of the theme's
        /// background opacity fades.
        fileprivate func apply(_ next: TerminalView, probe: Probe, fades: Bool) {
            let clientChanged = view?.client !== next.client
            self.probe = probe
            if clientChanged {
                stop()
                phase = .idle
                hasScreen = false
                deliveredClose = false
                metalView?.setInputAvailability(.blocked, dismissKeyboard: false)
                metalView?.reset()
                if let prepare = probe.prepare { enqueue { await prepare(next.client) } }
            }
            view = next
            guard let canvas, let metalView else { return }
            if metalView.theme != next.theme { canvas.changeTheme(fading: fades) { metalView.theme = next.theme } }
            if metalView.fontFamily != next.fontFamily { metalView.fontFamily = next.fontFamily }
            if metalView.fontSize != next.fontSize { metalView.fontSize = next.fontSize }
            metalView.cursorBlinks = next.cursorBlinks
            metalView.cursorShape = next.cursorShape
            #if os(iOS)
            metalView.showsKeyRow = next.showsKeyRow
            #else
            metalView.optionAsMeta = next.optionAsMeta
            metalView.menuItems = next.menuItems
            #endif
            updateActivity()
        }

        fileprivate func setPresented(_ value: Bool) {
            isPresented = value
            updateActivity()
        }

        private func updateActivity() {
            guard let view, let canvas else { return }
            guard probe.isInForeground ?? canvas.isInForeground else {
                if attached { stop() }
                return
            }
            let starting = !attached
            attached = true
            if starting {
                clientLifetime = view.client.actor.beginViewLifetime()
                // A view that takes a client another view let go of, as a tab moved to another window does, draws
                // that view's newest screen as it shows, rather than nothing until the client answers.
                if !hasScreen, let screen = view.client.output?.newest {
                    metalView?.replaceDisplayedTerminal(screen)
                    hasScreen = true
                }
            }
            let wasShown = shown
            shown = isPresented && view.isActive && (probe.isVisible ?? canvas.isShellPresented)
            #if os(macOS)
            // Ends before the view draws as it shows, so it draws at the canvas's size.
            canvas.holdsTerminalSize = !shown
            #endif
            let visible = shown && (probe.isVisible ?? canvas.isDrawingVisible)
            if drawingVisible != visible { setDrawingVisible(visible) }
            if starting, hasScreen {
                // A view that attaches again holds keys until its client answers, as it does while it reconnects,
                // so keys typed as the app returns arrive. A key in a displaced view takes the shell back, and a
                // closed shell takes no keys.
                if phase == .displaced { becomeDisplaced() } else if phase != .closed { becomeConnecting() }
            }
            if shown != wasShown {
                if !shown {
                    metalView?.cancelPendingInput()
                    metalView?.releaseSurfaces()
                }
                updateInput()
            }
            // The client records focus before it opens, so its first DECSET 1004 reply is current.
            updateFocus()
            if starting || shown && !wasShown, let measured = metalView?.gridSize { resize(measured) }
            #if os(macOS)
            // A window shows a few frames before AppKit reports it uncovered, and the view draws as it shows rather
            // than leave the window blank until then. That frame shows the newest screen, with any output the view held
            // while its window was ordered out, and it draws nothing more until AppKit reports it.
            if shown, !visible, probe.isVisible == nil, canvas.isInUnreportedKeyWindow {
                presentOutput()
                metalView?.drawFirstFrame()
            }
            #endif
        }

        private func setDrawingVisible(_ visible: Bool) {
            drawingVisible = visible
            if visible {
                // The first frame shows the newest screen, with any output the view held while hidden.
                presentOutput(notification: true)
                if view?.client.hasUnseenOutput == true { view?.client.hasUnseenOutput = false }
            }
            metalView?.setDrawingVisible(visible)
            updateSpinner()
        }

        /// Programs that set mode 1004 hear whether keystrokes reach this view, and its cursor shows it.
        private func updateFocus() {
            let focused = shown && canvas?.hasKeyboardFocus == true
            metalView?.drawsFocused = focused
            guard focused != reportedFocus, let client = view?.client else { return }
            reportedFocus = focused
            // A detached or reconnecting shell hears the current focus from its replay instead.
            enqueue { await client.actor.setFocused(focused) }
        }

        fileprivate func dismantle(_ surface: AnyObject) {
            guard canvas === surface else { return }
            stop()
            metalView?.beforeOutputDraw = nil
            metalView?.onInput = nil
            metalView?.onThemeChange = nil
            metalView?.onGridSizeChange = nil
            view = nil
            canvas = nil
        }

        private func stop() {
            // Output the view holds is the client's to show again, from the screen it keeps.
            let mailbox = output
            output = nil
            lifetime &+= 1
            reader?.cancel()
            reader = nil
            size = nil
            let wasAttached = attached
            attached = false
            shown = false
            updateFocus()
            drawingVisible = false
            updateSpinner()
            metalView?.onDisplacedTap = nil
            metalView?.setInputAvailability(.blocked, dismissKeyboard: false)
            metalView?.cancelPendingInput()
            metalView?.finishFinalFrame()
            metalView?.setDrawingVisible(false)
            guard wasAttached, let client = view?.client else { return }
            // The hide follows any show still on its way, even after SwiftUI removes the view, and a view that
            // attached the client since keeps it.
            let lifetime = clientLifetime
            enqueue {
                if client.output === mailbox { client.output = nil }
                await client.actor.hide(lifetime: lifetime)
            }
        }

        /// Keep native actions ordered across actor hops and SwiftUI visibility changes. The loop that reads the
        /// client's changes suspends separately, so waiting for output never holds up a keystroke.
        private func enqueue(_ body: @escaping @MainActor () async -> Void) {
            let previous = actions
            actions = Task {
                await previous?.value
                await body()
            }
        }

        private func perform(_ operation: @escaping @MainActor (TerminalClient, UInt64) async throws -> Void) {
            guard let client = view?.client else { return }
            let stamp = lifetime
            enqueue { [weak self] in
                guard let self, lifetime == stamp, attached else { return }
                do { try await operation(client, stamp) }
                catch { await handleError(stamp: stamp) }
            }
        }

        private func resize(_ measured: Terminal.Size) {
            // A hidden view attaches at its first grid and holds later ones until it shows, so a window's live resize
            // reflows only the terminals a person sees.
            guard attached, measured != size, shown || size == nil else { return }
            size = measured
            perform { [weak self] client, stamp in
                // One layout can pass through several grids, as when a window toolbar's safe area settles after
                // the window resizes. The shell hears only the grid it settles on.
                guard let self, size == measured else { return }
                // The new grid arrives as output, so a screen from before it can't draw after it.
                try await client.actor.sendResize(to: measured)
                await start(client, userInitiated: false, stamp: stamp)
            }
        }

        private func input(_ input: Terminal.Input) {
            guard case .paste(let text) = input, let confirmPaste = view?.confirmPaste,
                  view?.client.pastePressesReturn(text) == true else { return send(input) }
            let stamp = lifetime, revision = shellRevision
            Task { [weak self] in
                guard await confirmPaste(text), let self, lifetime == stamp, shellRevision == revision else { return }
                send(input)
            }
        }

        private func send(_ input: Terminal.Input) {
            guard shown else { return }
            if phase == .displaced {
                switch input {
                case .text, .paste, .key: reclaim()
                default: return
                }
            }
            guard phase != .closed else { return }
            // A pointer position belongs to the screen that was under the pointer.
            if case .pointer = input, phase != .connected { return }
            // A queued keystroke belongs to the shell that was on screen when it was typed.
            let revision = shellRevision
            perform { client, _ in try await client.actor.send(input, forShell: revision) }
        }

        private func reclaim() {
            guard attached, phase == .displaced else { return }
            phase = .connecting
            metalView?.onDisplacedTap = nil
            perform { [weak self] client, stamp in
                // Let the read that reported displacement finish before starting another.
                await self?.reader?.value
                await self?.start(client, userInitiated: true, stamp: stamp)
            }
        }

        private func start(_ client: TerminalClient, userInitiated: Bool, stamp: UInt64) async {
            guard lifetime == stamp, attached, reader == nil, let metalView else { return }
            let theme = metalView.resolvedTheme
            guard let showing = await client.actor.show(lifetime: clientLifetime, userInitiated: userInitiated,
                                                        palette: theme.palette, cursor: theme.cursor,
                                                        cellPixels: metalView.metrics?.cellPixels),
                  lifetime == stamp else { return }
            shellRevision = showing.shellRevision
            switch showing.status {
            case .closed:
                if let final = showing.screen { await finishClose(final, stamp: stamp) }
                return
            case .displaced:
                restore(showing.screen)
                becomeDisplaced()
                return
            case .connected:
                // The shell stayed connected while this view wasn't reading, as an app's PTY does while hidden.
                if let screen = showing.screen {
                    metalView.replaceDisplayedTerminal(screen)
                    hasScreen = true
                }
                becomeConnected()
            case .idle, .connecting, .resuming, .waiting, .closing:
                restore(showing.screen)
                becomeConnecting()
            }

            let mailbox = OutputMailbox(screen: showing.screen)
            output = mailbox
            client.output = mailbox
            // The producer keeps only the client actor and this attachment's mailbox while waiting.
            reader = Task { [weak self, actor = client.actor] in
                defer { if self?.lifetime == stamp { self?.reader = nil } }
                do {
                    try await actor.readUpdates(into: mailbox) { [weak self] in
                        guard let self, lifetime == stamp, output === mailbox else { return }
                        if drawingVisible || !mailbox.carriesBytes { presentOutput(notification: true) } else { holdOutput() }
                    } deliver: { [weak self] update in
                        guard let self, lifetime == stamp, output === mailbox else { return false }
                        // Taking output a hidden view held lets the next output wake it again.
                        presentOutput(notification: !drawingVisible)
                        return await apply(update, stamp: stamp)
                    }
                } catch {
                    // A view that showed the client since ended this one's read.
                    guard let self, !Task.isCancelled, lifetime == stamp, !(error is CancellationError) else { return }
                    presentOutput()
                    await handleError(stamp: stamp)
                }
            }
        }

        /// A hidden view leaves the program's output in the mailbox, which wakes it no more until the view takes the
        /// newest as it shows, so a streaming hidden terminal costs the main actor nothing. The view lets go of its own
        /// copies meanwhile, so the program's writes don't keep old rows alive.
        private func holdOutput() {
            noteOutput()
            metalView?.releaseTerminal()
        }

        private func presentOutput(notification: Bool = false) {
            if let frame = output?.take(notification: notification) { present(frame) }
        }

        private func present(_ output: Output) {
            metalView?.display(output.screen)
            hasScreen = true
            if output.carriesBytes { noteOutput() }
        }

        /// The program wrote, which a hidden view marks unseen.
        private func noteOutput() {
            probe.observe?(.output)
            if !drawingVisible, let client = view?.client, !client.hasUnseenOutput { client.hasUnseenOutput = true }
        }

        @discardableResult
        private func apply(_ update: TerminalClient.Update, stamp: UInt64) async -> Bool {
            let screen = update.screen
            switch update.change {
            case .ready(resumed: false):
                metalView?.reset()
                metalView?.display(screen)
                hasScreen = true
                becomeConnected()
                probe.observe?(.ready(resumed: false))
            case .replaced:
                shellRevision = update.shellRevision
                metalView?.cancelPendingInput()
                metalView?.replaceDisplayedTerminal(screen, keepingPreviousShell: true)
                hasScreen = true
                becomeConnected()
                probe.observe?(.ready(resumed: false))
                if shown { metalView?.announce("New shell") }
            case .ready(resumed: true):
                probe.observe?(.ready(resumed: true))
            case .output:
                present(Output(screen: screen, carriesBytes: update.carriesBytes))
            case .replay:
                metalView?.replaceDisplayedTerminal(screen)
                hasScreen = true
                if phase != .connected { becomeConnected() }
                if update.carriesBytes { probe.observe?(.output) }
            case .reconnecting:
                becomeConnecting()
            case .displaced:
                becomeDisplaced()
                return false
            case .closed:
                await finishClose(screen, stamp: stamp)
                return false
            }
            return true
        }

        private func handleError(stamp: UInt64) async {
            guard lifetime == stamp, attached, let status = await view?.client.actor.statusAfterError() else { return }
            guard lifetime == stamp, attached else { return }
            await apply(status, stamp: stamp)
        }

        private func finishClose(_ final: Terminal, stamp: UInt64) async {
            guard lifetime == stamp, attached, !deliveredClose, finishingCloseStamp != stamp else { return }
            finishingCloseStamp = stamp
            let announceClose = phase != .idle && phase != .closed
            phase = .closed
            metalView?.onDisplacedTap = nil
            defer { if finishingCloseStamp == stamp { finishingCloseStamp = nil } }
            // Present the final bytes, including synchronized output, before the keyboard goes down.
            metalView?.setInputAvailability(.blocked, dismissKeyboard: false)
            await metalView?.presentFinal(final)
            guard lifetime == stamp, attached, !deliveredClose else { return }
            deliveredClose = true
            hasScreen = true
            metalView?.setInputAvailability(.blocked, dismissKeyboard: true)
            if announceClose, shown { metalView?.announce("Shell closed") }
        }

        /// A view without a screen shows the one the client kept, so a parked shell reattaches under its last output.
        /// Replacing a screen already on display would drop captured buttons, the pointer and held synchronized output.
        private func restore(_ screen: Terminal?) {
            guard !hasScreen, let screen else { return }
            metalView?.replaceDisplayedTerminal(screen)
            hasScreen = true
        }

        private func becomeConnected() {
            phase = .connected
            metalView?.onDisplacedTap = nil
            updateInput()
        }

        private func becomeConnecting() {
            phase = .connecting
            updateInput()
        }

        private func becomeDisplaced() {
            phase = .displaced
            metalView?.onDisplacedTap = { [weak self] in self?.reclaim() }
            updateInput()
        }

        /// A shown view takes keys while its shell is live. Until its client answers and while it waits for a shell,
        /// a new one included, it holds them, so keys typed into a new terminal reach its shell. A key in a displaced
        /// view takes the shell back.
        private func updateInput() {
            let availability: TerminalMetalView.InputAvailability = switch phase {
            case .connected: .live
            case .idle, .connecting, .displaced: .holdingKeys
            case .closed: .blocked
            }
            metalView?.setInputAvailability(shown ? availability : .blocked, dismissKeyboard: false)
        }

        private func updateSpinner() {
            spinnerDelay?.cancel()
            spinnerDelay = nil
            guard drawingVisible, phase == .connecting else {
                metalView?.setWaiting(nil)
                return
            }
            // Most attachments finish before an indicator or announcement would be useful.
            spinnerDelay = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                // A transition can cancel the wait after the sleep ends but before this resumes.
                guard !Task.isCancelled, let self else { return }
                metalView?.setWaiting(hasScreen ? "Reconnecting" : "Connecting")
                if hasScreen, !announcedReconnect {
                    announcedReconnect = true
                    metalView?.announce("Reconnecting")
                }
            }
        }
    }
}

// A plain key rather than @Entry, since Command Line Tools have no SwiftUI macros.
private struct TerminalProbeKey: EnvironmentKey {
    static var defaultValue: TerminalView.Probe { .init() }
}

extension EnvironmentValues {
    package var terminalProbe: TerminalView.Probe {
        get { self[TerminalProbeKey.self] }
        set { self[TerminalProbeKey.self] = newValue }
    }
}

extension TerminalView {
    @MainActor fileprivate struct Representable {
        let view: TerminalView
        let coordinator: Coordinator
        func makeCoordinator() -> Coordinator { coordinator }

        /// Links open through the environment's action, so an app can send them to its own browser.
        func update(_ canvas: PlatformView, _ environment: EnvironmentValues, fades: Bool) {
            coordinator.apply(view, probe: environment.terminalProbe, fades: fades)
            let openURL = environment.openURL
            (canvas as? CanvasView)?.metalView.openURL = { openURL($0) }
        }

        /// A terminal takes whatever size it's offered, and the grid is whatever fits. So SwiftUI never measures the
        /// canvas's views, and nothing in them can make a terminal wider than its split.
        func size(_ proposal: ProposedViewSize) -> CGSize { proposal.replacingUnspecifiedDimensions(by: .zero) }
    }
}

#if os(macOS)
extension TerminalView.Representable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { view.makeCanvas(coordinator, probe: context.environment.terminalProbe) }
    func updateNSView(_ canvas: NSView, context: Context) {
        update(canvas, context.environment, fades: context.transaction.animation != nil)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { size(proposal) }
    static func dismantleNSView(_ canvas: NSView, coordinator: TerminalView.Coordinator) { coordinator.dismantle(canvas) }
}
#else
extension TerminalView.Representable: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> PhoneCanvasController {
        PhoneCanvasController(view.makeCanvas(coordinator, probe: context.environment.terminalProbe))
    }
    func updateUIViewController(_ controller: PhoneCanvasController, context: Context) {
        update(controller.view, context.environment, fades: context.transaction.animation != nil)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: PhoneCanvasController,
                      context: Context) -> CGSize? {
        size(proposal)
    }
    static func dismantleUIViewController(_ controller: PhoneCanvasController, coordinator: TerminalView.Coordinator) {
        coordinator.dismantle(controller.view)
        controller.releaseHold()
    }
}
#endif
