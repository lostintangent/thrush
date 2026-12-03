import Foundation
import ThrushCore
import ThrushProtocol

/// Connects a session to the transport the app supplies. Opening it makes a fresh shell, an accepted resize is the
/// shell's answer, and EOF or a failure ends the session. It keeps reading while the view is hidden, since an app's
/// transport has no server to resume from.
final class AppTransport: SessionActor.Transport {
    typealias Open = @Sendable (Terminal.Size) async throws -> any TerminalTransport

    private let open: Open
    fileprivate var transport: (any TerminalTransport)?
    /// The attachment the open transport belongs to, or 0 when there's none.
    fileprivate var attachment = 0
    private var reader: Task<Void, Never>?

    init(open: @escaping Open) { self.open = open }

    func connect(attachment: Int, at size: Terminal.Size, exit: Bool, in session: isolated SessionActor) {
        // Without a server, ending a shell that isn't open needs nothing opened.
        if exit {
            session.handle(.exit(attachment: attachment))
            return
        }
        self.attachment = attachment
        // A suspended read or open must not retain the session and its screen.
        reader = Task { [weak session, open] in
            do {
                let transport = try await open(size)
                let taken = await session?.appOpened(transport, attachment: attachment)
                if taken == nil {
                    // A cancelled factory can still deliver an open resource.
                    await Task { await transport.close() }.value
                }
                guard taken == true else { return }
                while let bytes = try await transport.read() {
                    guard await session?.appReceived(bytes, attachment: attachment) == true else { return }
                }
            } catch {
                // Failure and EOF both close the session with its last confirmed screen.
            }
            await session?.appEnded(attachment: attachment)
        }
    }

    func disconnect(in _: isolated SessionActor) -> Task<Void, Error>? {
        reader?.cancel()
        reader = nil
        attachment = 0
        guard let transport else { return nil }
        self.transport = nil
        // EOF arrives on the reader just cancelled. Closing runs uncancelled, once per transport.
        return Task { await transport.close() }
    }

    func write(_ write: SessionActor.Write, in session: isolated SessionActor) -> Task<Void, Error>? {
        guard let transport else { return nil }
        let attachment = attachment
        let data: Data
        switch write {
        case .input(let bytes), .reply(let bytes): data = Data(bytes)
        case .resize: data = Data()
        case .exit: return nil
        }
        return session.orderWrite { session in
            guard session.app?.attachment == attachment else { throw CancellationError() }
            do {
                if case .resize(let size) = write {
                    try await transport.resize(to: size)
                    session.handle(.answer(attachment: attachment, size))
                } else {
                    try await transport.write(data)
                }
            } catch {
                // The transport is closed by the time the write that failed reports it.
                for closing in session.handle(.exit(attachment: attachment)) { _ = await closing.result }
                throw error
            }
        }
    }

    func receive(in session: isolated SessionActor) async throws { await session.waitForChange() }

    func hide(in _: isolated SessionActor) {}

    func release(in session: isolated SessionActor) async { await session.closeShell() }
}

extension SessionActor {
    init(observer: TerminalSession.MetadataObserver, openTransport: @escaping AppTransport.Open) {
        self.init(transport: AppTransport(open: openTransport), size: nil, palette: .default,
                  sleepForRetry: { try await Task.sleep(for: $0) }, observer: observer)
    }

    fileprivate var app: AppTransport? { transport as? AppTransport }

    /// Returns whether the session took the transport, or nil once the session is gone.
    fileprivate func appOpened(_ opened: any TerminalTransport, attachment: Int) async -> Bool {
        guard let app, app.attachment == attachment else {
            await Task { await opened.close() }.value
            return false
        }
        app.transport = opened
        await respond(to: .opened(attachment: attachment))
        if app.attachment == attachment { await respond(to: .ready(attachment: attachment, resumed: false)) }
        return app.attachment == attachment
    }

    fileprivate func appReceived(_ bytes: Data, attachment: Int) async -> Bool {
        guard app?.attachment == attachment else { return false }
        guard !bytes.isEmpty else {
            await Task.yield()
            return true
        }
        binary = bytes
        await respond(to: .binary(attachment: attachment))
        return true
    }

    fileprivate func appEnded(attachment: Int) async {
        if app?.attachment == attachment { await respond(to: .exit(attachment: attachment)) }
    }
}
