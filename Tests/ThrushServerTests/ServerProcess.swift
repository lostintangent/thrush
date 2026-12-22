#if os(macOS)
import Foundation
import Testing
import Thrush
import ThrushServer

/// A `thrush-server` that a test runs on loopback, whose shells have a home and a work folder of their own.
final class ServerProcess: Sendable {
    /// The one the package built, beside the tests.
    static let executable = Bundle(for: ServerProcess.self).bundleURL.deletingLastPathComponent().appending(path: "thrush-server")

    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "thrush-" + UUID().uuidString)
    let process = Process()
    var home: URL { folder.appending(path: "data/home") }
    var work: URL { folder.appending(path: "data/work") }
    private var log: URL { folder.appending(path: "server.log") }

    /// Where the server has said it listens, once for each time it started.
    var addresses: [String] {
        let log = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return log.matches(of: /Listening on: (http:\S+)/).map { String($0.1) }
    }

    /// Runs a server for `test`, then ends it and removes what it kept.
    static func run(_ options: String..., executable: URL = executable, shell: String = "/bin/sh",
                    test: (ServerProcess) async throws -> Void) async throws {
        let server = ServerProcess()
        try FileManager.default.createDirectory(at: server.folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: server.folder) }
        try Data().write(to: server.log)
        let log = try FileHandle(forWritingTo: server.log), process = server.process
        process.executableURL = executable
        // macOS gives a server that asks for any port one from a sequence of its own, which can reach the port a
        // parallel test's file just picked. A port picked the way a file picks one comes after that one.
        process.arguments = ["--data-dir", server.folder.appending(path: "data").path, "--shell", shell]
            + (options.contains("--file") || options.contains("--port") ? [] : ["--port", "\(TerminalServer.freePort())"])
            + options
        (process.standardOutput, process.standardError) = (log, log)
        try process.run()
        let result: Result<Void, any Error>
        do {
            try await waitFor("The server must listen.") { !server.addresses.isEmpty || !process.isRunning }
            try #require(!server.addresses.isEmpty, "The server ended before it listened.")
            result = .success(try await test(server))
        } catch {
            Issue.record("The server's log: \(try String(contentsOf: server.log, encoding: .utf8))")
            result = .failure(error)
        }
        if process.isRunning { process.terminate() }
        try await waitFor("The server must end.") { !process.isRunning }
        try result.get()
    }

    /// Where a client attaches, with `query` added.
    func url(_ query: [String: String] = [:]) -> URL {
        URL(string: addresses[0])!.appending(queryItems: query.map { .init(name: $0, value: $1) })
    }

    /// A client of one of the server's shells, with `query` in its URL.
    func client(id: String? = UUID().uuidString, _ query: [String: String] = [:]) async -> TerminalClient {
        await TerminalClient(url: url(query), id: id)
    }
}

extension ClientActor {
    /// A client of the shell `id` at `url`, for a test that drives the actor alone. A `TerminalClient` lets go of its
    /// shell once nothing holds it, so an actor whose client the test dropped could lose its shell partway.
    init(url: URL, id: String = UUID().uuidString) async {
        await self.init(size: nil) { URLSession.shared.webSocketTask(with: TerminalClient.socketURL(url, id: id, size: $0)!) }
    }

    /// Attaches, and hears that the server started a shell, or that it `resumed` one and what its screen shows.
    func open(resumed: Bool = false, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        attach()
        #expect(try await nextChange() == .ready(resumed: resumed), sourceLocation: sourceLocation)
        if resumed { #expect(try await nextChange() == .replay, sourceLocation: sourceLocation) }
    }

    func type(_ text: String) async throws { try await send(.text(text)) }

    /// Reads the shell's output until `done`, and returns the screen then. It gives up once the wait is a hang.
    @discardableResult
    func read(until done: @Sendable (Terminal) async throws -> Bool,
              sourceLocation: SourceLocation = #_sourceLocation) async throws -> Terminal {
        let limit = Task { try await Task.sleep(for: hang); detach() }
        defer { limit.cancel() }
        while !(try await done(terminal)) {
            let change = try? await nextChange()
            try #require(change == .output, "The screen shows \(terminal.lines)", sourceLocation: sourceLocation)
        }
        return terminal
    }

    /// Reads the shell's output until a row reads `line`.
    @discardableResult
    func read(until line: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Terminal {
        try await read(until: { $0.lines.contains(line) }, sourceLocation: sourceLocation)
    }
}

extension Terminal {
    /// What each row reads, without the spaces a program left at its end.
    var lines: [String] { rows.map { $0.text.replacing(/\ +$/, with: "") } }
}

/// How long a test waits for a server or a shell before it calls the wait a hang. A loaded Mac can hold either for tens
/// of seconds, so a test fails when what it waits for never comes, never because it came late.
let hang = Duration.seconds(60)

/// Waits until `condition` holds, and fails the test as a hang if it never does.
func waitFor(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation,
             until condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + hang
    while !(try await condition()) {
        try #require(ContinuousClock.now < deadline, what, sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(10))
    }
}
#endif
