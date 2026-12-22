#if os(macOS)
import Foundation
import Testing
import Thrush
import ThrushServer

/// A server that gets SIGHUP runs its executable again in its own place, at the same port and with the same secret, and
/// its client goes back to the same shell and screen.
@Test func aServerThatGetsSIGHUPKeepsItsShellsAndItsSecret() async throws {
    try await ServerProcess.run("--secret", "a secret") { server in
        try await expectSameShell(as: server.client(["secret": "a secret"]), in: server) {
            kill(server.process.processIdentifier, SIGHUP)
        }
        #expect(server.addresses.count == 2 && Set(server.addresses).count == 1)
        for (query, opens) in [(["secret": "a secret"], true), (["secret": "a wrong one"], false), ([:], false)] {
            let url = TerminalClient.socketURL(server.url(query), id: nil, size: .init(columns: 80, rows: 24))!
            let socket = URLSession.shared.webSocketTask(with: url)
            socket.resume()
            let opened = (try? await socket.receive()) != nil
            #expect(opened == opens, "\(query)")
            socket.cancel()
        }
    }
}

/// Runs `restart` while `client` shows a shell, and checks that it goes back to the same shell, with its screen, on a
/// server whose process is the same.
private func expectSameShell(as client: TerminalClient, in server: ServerProcess, once restart: () async -> Void) async throws {
    // Each line names the shell and its supervisor's parent, which is the server.
    let report = "echo shell $$ of $(ps -o ppid= -p $PPID)\r"
    func reported(_ times: Int) async throws -> [String] {
        try await client.actor.type(report)
        @Sendable func lines(_ terminal: Terminal) -> [String] { terminal.lines.filter { $0.wholeMatch(of: /shell \d+ of \d+/) != nil } }
        return try await lines(client.actor.read { lines($0).count == times })
    }
    try await client.actor.open()
    let before = try await reported(1)
    #expect(before[0].hasSuffix(" \(server.process.processIdentifier)"))
    await restart()
    // The prompt can follow the report.
    var change = try await client.actor.nextChange()
    while change == .output { change = try await client.actor.nextChange() }
    while change == .reconnecting { change = try await client.actor.nextChange() }
    #expect(change == .ready(resumed: true))
    #expect(try await client.actor.nextChange() == .replay)
    #expect(try await reported(2) == before + before)
    await client.close()
}

/// A Mac app runs its server from a file, which only the user can read. The file picks the port and secret before the
/// server first runs and keeps them for the next one, and it names the process that serves until that ends.
@Test func aServersFileSaysWhereToAttachAndWhichProcessServes() async throws {
    try await withServerFile { file, executable in
        let url = TerminalServer.url(file: file)
        #expect(TerminalServer.url(file: file) == url)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(TerminalServer.process(file: file) == nil)

        for signal in [SIGTERM, SIGKILL] {
            try await ServerProcess.run("--file", file.path, executable: executable) { server in
                #expect(url.absoluteString.hasPrefix(server.addresses[0]))
                #expect(TerminalServer.process(file: file) == server.process.processIdentifier)
                // A second server on the file leaves the first one serving.
                let second = Process()
                (second.executableURL, second.arguments) = (executable, ["--file", file.path, "--shell", "/bin/sh"])
                second.standardOutput = FileHandle.nullDevice
                try second.run()
                try await waitFor("A second server must end at once.") { !second.isRunning }
                #expect(second.terminationStatus == 0)
                #expect(TerminalServer.process(file: file) == server.process.processIdentifier)
                kill(server.process.processIdentifier, signal)
                try await waitFor("The file must name no process.") { TerminalServer.process(file: file) == nil }
            }
        }
    }
}

/// A server whose port something else took moves to another, and writes it to its file.
@Test func aServerWhosePortIsTakenWritesAnotherToItsFile() async throws {
    try await withServerFile { file, executable in
        let port = TerminalServer.url(file: file).port!
        try await ServerProcess.run("--port", "\(port)") { _ in
            try await ServerProcess.run("--file", file.path, executable: executable) { server in
                let url = TerminalServer.url(file: file)
                #expect(url.port != port)
                #expect(url.absoluteString.hasPrefix(server.addresses[0]))
            }
        }
    }
}

/// An app that updates itself moves its server onto the new build, and its shells go on. A server that already runs its
/// file's build stays as it is.
@Test func updatingAServersFileMovesItOntoItsNewBuild() async throws {
    try await withServerFile { file, executable in
        try await ServerProcess.run("--file", file.path, executable: executable) { server in
            #expect(await update(file) == [server.process.processIdentifier])
            #expect(server.addresses.count == 1)
            let build = executable.appendingPathExtension("new")
            try FileManager.default.copyItem(at: executable, to: build)
            _ = try FileManager.default.replaceItemAt(executable, withItemAt: build)
            let client = await TerminalClient(url: TerminalServer.url(file: file), id: UUID().uuidString)
            try await expectSameShell(as: client, in: server) {
                #expect(await update(file) == [server.process.processIdentifier])
            }
            #expect(server.addresses.count == 2 && Set(server.addresses).count == 1)
        }
    }
}

/// Runs `test` with a file for a server and a copy of `thrush-server`, which stands in for an app that runs its own.
private func withServerFile(_ test: (_ file: URL, _ executable: URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "thrush-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let executable = folder.appending(path: "thrush-server")
    try FileManager.default.copyItem(at: ServerProcess.executable, to: executable)
    try await test(folder.appending(path: "Server.json"), executable)
}

/// Updates the server that serves from `file`, and returns every process the file named until that returned.
private func update(_ file: URL) async -> Set<pid_t?> {
    await withCheckedContinuation { continuation in
        let updating = DispatchGroup()
        DispatchQueue.global().async(group: updating) { TerminalServer.update(file: file) }
        DispatchQueue.global().async {
            var processes: Set<pid_t?> = []
            repeat { processes.insert(TerminalServer.process(file: file)) }
            while updating.wait(timeout: .now() + .milliseconds(1)) == .timedOut
            continuation.resume(returning: processes)
        }
    }
}
#endif
