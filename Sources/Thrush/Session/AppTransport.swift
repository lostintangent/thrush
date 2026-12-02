import Foundation
import ThrushCore

/// Drives the transport supplied by the app. Its view subscribes to screen changes while visible.
final class AppTransport: SessionActor.Transport {
    typealias Open = @Sendable (Terminal.Size) async throws -> any TerminalTransport

    private let open: Open
    private var transport: (any TerminalTransport)?
    // Includes an in-flight resize. The terminal itself retains the last accepted grid.
    private var scheduledSize: Terminal.Size?
    private var reader: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var subscription: Subscription?

    init(open: @escaping Open) { self.open = open }

    /// A slow view needs the latest screen. Terminal bytes never pass through this buffer.
    private final class Subscription {
        let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var hasOpened = false
        var hasOutput = false
        var isReading = false
    }

    func show(userInitiated _: Bool, in session: isolated SessionActor) -> Bool {
        if subscription == nil, session.state == .connected || session.state == .connecting || session.state == .closing {
            // The shell kept running or opening while the view was hidden. The view reads on from what show answers.
            subscription = Subscription()
        }
        guard session.beginOpening() else { return false }
        subscription?.changes.continuation.finish()
        subscription = Subscription()
        session.state = .connecting
        let stamp = session.lifetime
        let size = session.requestedSize
        // A suspended read or open must not retain the session and its screen.
        reader = Task { [weak session, open] in
            do {
                let transport = try await open(size)
                guard try await session?.acceptAppTransport(transport, size: size, stamp: stamp) == true else {
                    // A cancelled factory can still deliver an open resource.
                    await Task { await transport.close() }.value
                    return
                }
                while !Task.isCancelled, let bytes = try await transport.read() {
                    try await session?.receiveAppBytes(bytes, stamp: stamp)
                }
            } catch {
                // Failure and EOF both close the session with its last confirmed screen.
            }
            await session?.closeAppTransport(stamp: stamp)
        }
        return true
    }

    func hide(in _: isolated SessionActor) {
        subscription?.changes.continuation.finish()
        subscription = nil
    }

    func nextEvent(in session: isolated SessionActor) async throws -> SessionActor.Event {
        guard let view = subscription else { throw SessionActor.TransportError.inactiveTransport }
        guard !view.isReading else { throw SessionActor.TransportError.concurrentRead }
        view.isReading = true
        defer { view.isReading = false }
        var changes = view.changes.stream.makeAsyncIterator()
        while true {
            try Task.checkCancellation()
            guard view === subscription else { throw CancellationError() }
            if view.hasOpened {
                view.hasOpened = false
                return .ready(resumed: false)
            }
            if view.hasOutput {
                view.hasOutput = false
                return .output
            }
            if session.state == .closed { return .closed }
            guard await changes.next() != nil else { throw CancellationError() }
        }
    }

    fileprivate func opened(_ transport: any TerminalTransport, size: Terminal.Size,
                            stamp: UInt64, in session: isolated SessionActor) async throws {
        self.transport = transport
        scheduledSize = size
        session.resetTerminal(size: size)
        session.pendingReceipt = nil
        await session.publishMetadata()
        try session.checkLifetime(stamp)
        // The view can rotate while the transport is opening.
        while session.terminal.size != session.requestedSize {
            try await resizeIfNeeded(in: session)
            try session.checkLifetime(stamp)
        }
        session.state = .connected
        session.hasSeenReady = true
        subscription?.hasOpened = true
        subscription?.changes.continuation.yield()
    }

    fileprivate func received(_ bytes: Data, stamp: UInt64, in session: isolated SessionActor) async throws {
        guard !bytes.isEmpty else {
            await Task.yield()
            return
        }
        session.recordReceipt(of: bytes)
        let reply = session.apply(bytes)
        subscription?.hasOutput = true
        subscription?.changes.continuation.yield()
        if !reply.isEmpty { try await write(.bytes(Data(reply)), in: session) }
        try session.checkLifetime(stamp)
        await session.publishMetadata()
    }

    func send(_ input: Terminal.Input, in session: isolated SessionActor) async throws {
        guard session.state == .connected else { throw SessionActor.TransportError.inactiveTransport }
        let bytes = session.terminal.encode(input)
        if !bytes.isEmpty { try await write(.bytes(Data(bytes)), in: session) }
    }

    func resize(in session: isolated SessionActor) async throws {
        if session.state == .connected { try await resizeIfNeeded(in: session) }
    }

    private func resizeIfNeeded(in session: isolated SessionActor) async throws {
        let size = session.requestedSize
        guard size != scheduledSize else { return }
        scheduledSize = size
        try await write(.resize(size), in: session)
        // Like a WebSocket answer, the new grid reaches the view as output, in order with the bytes around it.
        subscription?.hasOutput = true
        subscription?.changes.continuation.yield()
    }

    private enum Write { case bytes(Data), resize(Terminal.Size) }

    private func write(_ operation: Write, in session: isolated SessionActor) async throws {
        guard let transport else { throw SessionActor.TransportError.inactiveTransport }
        let stamp = session.lifetime
        let next = session.orderWrite { session in
            try session.checkLifetime(stamp)
            switch operation {
            case .bytes(let data): try await transport.write(data)
            case .resize(let size):
                try await transport.resize(to: size)
                try session.checkLifetime(stamp)
                session.terminal.resize(to: size)
            }
        }
        do {
            try await next.value
            try session.checkLifetime(stamp)
        } catch {
            if session.lifetime == stamp { await close(in: session) }
            throw error
        }
    }

    func release(in session: isolated SessionActor) async { await close(in: session) }

    func close(in session: isolated SessionActor) async {
        if session.state == .closed || session.state == .closing {
            await closing?.value
            return
        }
        // Invalidate queued writes before waking a blocked read or write.
        session.lifetime &+= 1
        session.state = .closing
        reader?.cancel()
        reader = nil
        let transport = self.transport
        self.transport = nil
        session.lastWrite = nil
        // EOF arrives on the reader we just cancelled. Cleanup runs uncancelled, once per transport.
        let cleanup = Task {
            await transport?.close()
            session.state = .closed
            await session.publishMetadata()
            closing = nil
            subscription?.changes.continuation.yield()
        }
        closing = cleanup
        await cleanup.value
    }
}

extension SessionActor {
    init(observer: TerminalSession.MetadataObserver, openTransport: @escaping AppTransport.Open) {
        self.init(transport: AppTransport(open: openTransport), size: nil,
                  palette: .default, state: .idle, observer: observer)
    }

    // The reader borrows the session for each callback and releases it before its next read.
    fileprivate func acceptAppTransport(_ transport: any TerminalTransport, size: Terminal.Size, stamp: UInt64) async throws -> Bool {
        guard lifetime == stamp, state == .connecting, let app = self.transport as? AppTransport else { return false }
        try await app.opened(transport, size: size, stamp: stamp, in: self)
        return true
    }

    fileprivate func receiveAppBytes(_ bytes: Data, stamp: UInt64) async throws {
        guard lifetime == stamp, let app = transport as? AppTransport else { throw CancellationError() }
        try await app.received(bytes, stamp: stamp, in: self)
    }

    fileprivate func closeAppTransport(stamp: UInt64) async {
        guard lifetime == stamp, let app = transport as? AppTransport else { return }
        await app.close(in: self)
    }
}
