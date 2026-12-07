import Foundation
import ThrushCore
import ThrushProtocol

/// Connects a client to the PTY the app opens. Opening it makes a fresh shell, an accepted resize is the shell's
/// answer, paced as the client's state paces it, and EOF or a failure ends the client. It keeps reading while the view is hidden, since an app's PTY has no
/// server to resume from.
final class PTYConnection: ClientActor.Connection {
    typealias Open = @Sendable (Terminal.Size) async throws -> any PTY

    private let open: Open
    fileprivate var opened: (any PTY)?
    /// The attachment the open PTY belongs to, or 0 when there's none.
    fileprivate var attachment = 0
    private var reader: Task<Void, Never>?
    /// Without a server, a shell that isn't open has nothing to come back to.
    let canReattach = false

    init(open: @escaping Open) { self.open = open }

    func connect(attachment: Int, at size: Terminal.Size, in client: isolated ClientActor) {
        self.attachment = attachment
        // A suspended read or open must not retain the client and its screen.
        reader = Task { [weak client, open] in
            do {
                let pty = try await open(size)
                let taken = await client?.ptyOpened(pty, attachment: attachment)
                if taken == nil {
                    // A cancelled factory can still deliver an open resource.
                    await Task { await pty.close() }.value
                }
                guard taken == true else { return }
                while let bytes = try await pty.read() {
                    guard await client?.ptyReceived(bytes, attachment: attachment) == true else { return }
                }
            } catch {
                // Failure and EOF both close the client with its last confirmed screen.
            }
            await client?.ptyEnded(attachment: attachment)
        }
    }

    func disconnect(in _: isolated ClientActor) -> Task<Void, Error>? {
        reader?.cancel()
        reader = nil
        attachment = 0
        guard let opened else { return nil }
        self.opened = nil
        // EOF arrives on the reader just cancelled. Closing runs uncancelled, once per PTY.
        return Task { await opened.close() }
    }

    func write(_ write: ClientActor.Write, in client: isolated ClientActor) -> Task<Void, Error>? {
        guard let opened else { return nil }
        let attachment = attachment
        let data: Data
        switch write {
        case .input(let bytes), .reply(let bytes): data = Data(bytes)
        case .resize: data = Data()
        case .exit: return nil
        }
        return client.orderWrite { client in
            guard client.pty?.attachment == attachment else { throw CancellationError() }
            do {
                if case .resize(let size) = write {
                    try await opened.resize(to: size)
                    client.handle(.answer(attachment: attachment, size))
                } else {
                    try await opened.write(data)
                }
            } catch {
                // The PTY is closed by the time the write that failed reports it.
                for closing in client.handle(.exit(attachment: attachment)) { _ = await closing.result }
                throw error
            }
        }
    }

    func receive(in client: isolated ClientActor) async throws { await client.waitForChange() }

    func hide(in _: isolated ClientActor) {}

    func release(in client: isolated ClientActor) async { await client.closeShell() }
}

extension ClientActor {
    fileprivate var pty: PTYConnection? { connection as? PTYConnection }

    /// Returns whether the client took the PTY, or nil once the client is gone.
    fileprivate func ptyOpened(_ opened: any PTY, attachment: Int) async -> Bool {
        guard let pty, pty.attachment == attachment else {
            await Task { await opened.close() }.value
            return false
        }
        pty.opened = opened
        await respond(to: .opened(attachment: attachment))
        if pty.attachment == attachment { await respond(to: .ready(attachment: attachment, resumed: false)) }
        return pty.attachment == attachment
    }

    fileprivate func ptyReceived(_ bytes: Data, attachment: Int) async -> Bool {
        guard pty?.attachment == attachment else { return false }
        guard !bytes.isEmpty else {
            await Task.yield()
            return true
        }
        binary = bytes
        await respond(to: .binary(attachment: attachment))
        return true
    }

    fileprivate func ptyEnded(attachment: Int) async {
        if pty?.attachment == attachment { await respond(to: .exit(attachment: attachment)) }
    }
}
