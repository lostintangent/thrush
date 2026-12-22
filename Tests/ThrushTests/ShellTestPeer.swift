import Foundation
import Network
import Testing
@testable import Thrush
#if os(macOS)
import ThrushServer
#endif

/// A loopback server whose shell is the test. It sends what the test says and keeps what the client sends.
final class ShellTestPeer {
    private let listener: NWListener
    private var sockets: [NWConnection] = []
    private let urlSession = URLSession(configuration: .ephemeral)
    var resumeNextAttachment = false
    /// Whether each attachment hears ready as it opens. A test that holds it back sends it.
    var sendsReady = true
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
        // On a Mac a test of a server's file can run beside this one, so the peer picks its port the way the file does,
        // after the file's own.
        #if os(macOS)
        listener = try NWListener(using: options, on: NWEndpoint.Port(rawValue: TerminalServer.freePort())!)
        #else
        listener = try NWListener(using: options, on: .any)
        #endif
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
                if self.sendsReady { self.sendReady(to: socket) }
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
                        self.close(socket, code: .protocolCode(.normalClosure))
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

    func send(_ output: String) throws { try send(Array(output.utf8)) }

    func send(_ output: [UInt8]) throws { send(output, opcode: .binary, to: try #require(sockets.last)) }

    func send(control: String) throws { send(Array(control.utf8), opcode: .text, to: try #require(sockets.last)) }

    func sendReady() throws { sendReady(to: try #require(sockets.last)) }

    private func sendReady(to socket: NWConnection) {
        let history = history.map { #","history":\#($0)"# } ?? ""
        send(Array(#"{"type":"ready","resumed":\#(resumeNextAttachment)\#(history)}"#.utf8), opcode: .text, to: socket)
    }

    private func send(_ payload: [UInt8], opcode: NWProtocolWebSocket.Opcode, to socket: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "shell", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        socket.send(content: payload, contentContext: context, isComplete: true, completion: .idempotent)
    }

    /// Ends the latest attachment without a close code, as a lost network does.
    func drop() { sockets.last?.cancel() }

    /// Closes the latest attachment as a server does when another takes its shell.
    func displace() { sockets.last.map { close($0, code: .privateCode(4000)) } }

    private func close(_ socket: NWConnection, code: NWProtocolWebSocket.CloseCode) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = code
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
