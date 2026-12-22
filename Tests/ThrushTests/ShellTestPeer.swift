import Foundation
import Network
import Testing
@testable import Thrush

/// A loopback server whose shell is the test. It sends what the test says and keeps what the client sends.
@MainActor final class ShellTestPeer {
    private let listener: NWListener
    private var sockets: [NWConnection] = []
    private let urlSession = URLSession(configuration: .ephemeral)
    var resumeNextAttachment = false
    /// The history limit each ready names, or nil for a ready that names none.
    var history: Int?
    private(set) var opens = 0
    private(set) var closes = 0
    private(set) var receivedText: [String] = []
    private(set) var receivedBinary: [String] = []
    /// How long the peer takes to end a shell whose client sent exit, before it closes the socket as a server does.
    var exitDelay = Duration.zero
    private(set) var endedShells = 0
    private let answers: Bool

    /// A peer that doesn't answer takes each connection and never replies to its WebSocket handshake.
    init(answers: Bool = true) async throws {
        self.answers = answers
        let options = NWParameters.tcp
        options.requiredInterfaceType = .loopback
        if answers { options.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0) }
        listener = try NWListener(using: options, on: .any)
        listener.newConnectionHandler = { [weak self] socket in
            MainActor.assumeIsolated { self?.accept(socket) }
        }
        listener.start(queue: .main)
        try await waitFor("The loopback peer must be listening.") { listener.state == .ready }
    }

    /// A client whose shell is this one.
    func client() -> TerminalClient { TerminalClient(url: url, id: "shell", urlSession: urlSession) }

    /// Opens a socket to this shell, for a test that runs a client's actor alone.
    var socket: @Sendable (Terminal.Size) -> URLSessionWebSocketTask {
        { [url, urlSession] _ in urlSession.webSocketTask(with: url) }
    }

    private var url: URL { URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)/socket")! }

    /// Attaches `client`, which starts a shell.
    func attach(_ client: ClientActor) async throws {
        try #require(await client.attach())
        try #require(try await client.nextChange() == .ready(resumed: false))
    }

    /// Detaches `client` and attaches it again, and it hears that its shell is the same one. A replay comes next.
    func reattach(_ client: ClientActor) async throws {
        await client.detach()
        resumeNextAttachment = true
        try #require(await client.attach())
        try #require(try await client.nextChange() == .ready(resumed: true))
    }

    /// Sends `output`, which `client` reads as `change`.
    func send(_ output: String, to client: ClientActor, as change: ClientActor.Change = .output) async throws {
        try send(output)
        #expect(try await client.nextChange() == change)
    }

    private func accept(_ socket: NWConnection) {
        sockets.append(socket)
        socket.stateUpdateHandler = { [weak self, weak socket] state in
            guard case .ready = state, let socket else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.opens += 1
                guard self.answers else { return self.awaitHangUp(socket) }
                let history = self.history.map { #","history":\#($0)"# } ?? ""
                let ready = #"{"type":"ready","resumed":\#(self.resumeNextAttachment)\#(history)}"#
                self.send(ready, opcode: .text, to: socket)
                self.receive(socket)
            }
        }
        socket.start(queue: .main)
    }

    private func awaitHangUp(_ socket: NWConnection) {
        socket.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] _, _, isComplete, error in
            MainActor.assumeIsolated {
                if isComplete || error != nil { self?.closes += 1 } else { self?.awaitHangUp(socket) }
            }
        }
    }

    private func receive(_ socket: NWConnection) {
        socket.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ws = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if ws?.opcode == .text, let data { self.receivedText.append(String(decoding: data, as: UTF8.self)) }
                if ws?.opcode == .text, self.receivedText.last == #"{"type":"exit"}"# {
                    Task {
                        try? await Task.sleep(for: self.exitDelay)
                        self.endedShells += 1
                        self.close(socket)
                    }
                }
                if ws?.opcode == .binary, let data { self.receivedBinary.append(String(decoding: data, as: UTF8.self)) }
                if ws?.opcode == .close || error != nil {
                    self.closes += 1
                    socket.cancel()
                } else {
                    self.receive(socket)
                }
            }
        }
    }

    func send(_ output: String) throws { send(output, opcode: .binary, to: try #require(sockets.last)) }

    func send(control: String) throws { send(control, opcode: .text, to: try #require(sockets.last)) }

    private func send(_ payload: String, opcode: NWProtocolWebSocket.Opcode, to socket: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "shell", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        socket.send(content: Data(payload.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func close(_ socket: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.normalClosure)
        let context = NWConnection.ContentContext(identifier: "shell", isFinal: true, metadata: [metadata])
        socket.send(content: Data(), contentContext: context, isComplete: true, completion: .contentProcessed { _ in socket.cancel() })
    }

    func stop() {
        urlSession.invalidateAndCancel()
        listener.cancel()
        sockets.forEach { $0.cancel() }
    }
}

extension TerminalClient {
    /// A client whose server can't be reached.
    static func unreachable() -> TerminalClient { TerminalClient(url: URL(string: "ws://127.0.0.1:1")!) }
}
