import Foundation
import Observation
import ThrushCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A terminal session an app can observe and display in a ``TerminalView``.
///
/// Keep one session per tab or window. A ``TerminalView`` shows it while visible, and the
/// session retains its screen and history while the view is hidden.
@MainActor @Observable public final class TerminalSession {
    /// The last title set by the shell. The initial title is empty.
    public private(set) var title = ""
    /// Whether the session can reach its shell, or has closed. A new session starts disconnected.
    public private(set) var state = State.disconnected

    /// Whether the session can reach its shell.
    public enum State: Sendable {
        /// The shell is out of reach for now. The session is connecting or reconnecting, its WebSocket
        /// detached while the view was hidden, another attachment took the shell, or ``close()`` is running.
        case disconnected
        /// Input, a resize and ``close()`` reach the shell.
        case connected
        /// The shell exited, ``close()`` finished or an app-supplied transport reached EOF or failed. A closed session
        /// never reconnects, and its final screen stays available. Create a new session to open a shell again.
        /// An expired WebSocket shell is replaced in place instead, so the session stays open.
        case closed
    }

    package let actor: SessionActor

    /// Creates a session that asks the app for a socket on each attachment.
    ///
    /// The factory receives the measured terminal size. Return a fresh, suspended
    /// task from the app's URLSession with the same session ID on every attachment.
    public convenience init(makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) {
        self.init(sleepForRetry: { try await Task.sleep(for: $0) }, makeSocket: makeSocket)
    }

    convenience init(sleepForRetry: @escaping @Sendable (Duration) async throws -> Void,
                     makeSocket: @escaping @Sendable (Terminal.Size) throws -> URLSessionWebSocketTask) {
        self.init { observer in SessionActor(observer: observer, sleepForRetry: sleepForRetry, makeSocket: makeSocket) }
    }

    /// Creates a session on a transport supplied by the app.
    ///
    /// The factory opens the program at the view’s first measured grid size. The session
    /// keeps reading while the view is hidden. EOF, a transport failure, or an explicit
    /// close closes the session. Create a new session to open another transport.
    public convenience init(openTransport: @escaping @Sendable (Terminal.Size) async throws -> any TerminalTransport) {
        self.init { observer in SessionActor(observer: observer, openTransport: openTransport) }
    }

    private init(makeActor: (MetadataObserver) -> SessionActor) {
        let observer = MetadataObserver()
        actor = makeActor(observer)
        observer.session = self
    }

    deinit {
        let actor = actor
        Task { await actor.releaseSession() }
    }

    /// Closes the session and its shell. The session never opens another shell.
    ///
    /// For an app-supplied transport, Thrush calls its `close()` method. If the factory is
    /// still opening the transport, Thrush closes it when the factory returns.
    ///
    /// For a WebSocket, Thrush asks the server to end the shell. If the socket is
    /// unavailable or the request fails, the session closes locally and this method throws.
    /// The server releases any orphaned shell when its orphan window expires.
    ///
    /// Either way, ``state`` is ``State/closed`` once this returns or throws.
    public func close() async throws { try await actor.closeShell() }

    /// A transport read can finish after the app releases the session.
    @MainActor final class MetadataObserver {
        fileprivate weak var session: TerminalSession?
        private var latestRevision: UInt64 = 0

        func apply(title: String, state: State, copiedText: String?, revision: UInt64) {
            guard let session else { return }
            if let copiedText { Self.copyToPasteboard(copiedText) }
            guard revision > latestRevision else { return }
            latestRevision = revision
            if session.title != title { session.title = title }
            if session.state != state { session.state = state }
        }

        /// A program copies with OSC 52, such as a yank in Neovim or tmux.
        private static func copyToPasteboard(_ text: String) {
            #if os(macOS)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            #else
            UIPasteboard.general.string = text
            #endif
        }
    }
}

extension TerminalSession {
    /// An event and the screen from the same turn of the session actor.
    struct Update: Sendable {
        let event: SessionActor.Event
        let screen: Terminal.Snapshot
        /// When the first bytes this update includes arrived, or nil when it includes none, like a resize answer.
        let receivedAt: TimeInterval?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }

    /// What the session is when a view shows it, from one turn of the session actor.
    struct Showing: Sendable {
        let state: SessionActor.State
        /// The screen the session kept, nil until a shell has drawn. A closed session always has its final screen.
        let screen: Terminal.Snapshot?
        /// The shell that input typed over this screen belongs to.
        let shellRevision: UInt64
    }
}

extension TerminalSession.State {
    init(_ state: SessionActor.State) {
        switch state {
        case .connected: self = .connected
        case .closed: self = .closed
        case .idle, .connecting, .reconnecting, .awaitingReplay, .displaced, .closing: self = .disconnected
        }
    }
}

extension SessionActor {
    /// Ordinary output can run ahead of the view. A replay, lifecycle change or DEC synchronized
    /// output must reach the view in order before another socket message is consumed.
    func readUpdates(into output: OutputMailbox, notify: @escaping @MainActor @Sendable () -> Void,
                     deliver: @MainActor @Sendable (TerminalSession.Update) async -> Bool) async throws {
        var synchronized = terminal.modes.synchronizedOutput
        while !Task.isCancelled {
            let update = update(try await nextEvent())
            try Task.checkCancellation()
            let wasSynchronized = synchronized
            synchronized = update.screen.synchronizedOutputID != nil
            if update.event == .output, !wasSynchronized, !synchronized {
                if output.offer(update.screen, receivedAt: update.receivedAt) { Task { @MainActor in notify() } }
                continue
            }
            guard await deliver(update) else { return }
        }
    }

    func show(userInitiated: Bool, palette: Terminal.Palette, cursor: Terminal.RGB) async -> TerminalSession.Showing {
        // An app transport kept its shell while the view was hidden, so that shell hears a new appearance now.
        await setPalette(palette, cursor: cursor)
        show(userInitiated: userInitiated)
        let screen = hasSeenReady || state == .closed ? snapshot() : nil
        return .init(state: state, screen: screen, shellRevision: shellRevision)
    }

    private func update(_ event: Event) -> TerminalSession.Update {
        defer { pendingReceipt = nil }
        return .init(event: event, screen: snapshot(), receivedAt: pendingReceipt, shellRevision: shellRevision)
    }

    func statusAfterError() -> TerminalSession.Update? {
        switch state {
        case .closed: update(.closed)
        case .displaced: update(.displaced)
        case .connecting, .reconnecting, .awaitingReplay: update(.reconnecting)
        case .idle, .closing, .connected: nil
        }
    }
}
