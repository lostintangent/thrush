import Darwin
import Foundation
import ServiceManagement
import ThrushServer

/// The app's own server: the app's executable run as its login item, which keeps every terminal running when the app
/// quits.
///
/// The server always listens at the address in its file. The app picks that address the first time it runs, so it
/// knows where its terminals are before the server answers, and a server that restarts comes back where the app's
/// terminals left it.
package enum Server {
    /// The argument that runs the app's executable as the server.
    package static let argument = "--server"

    package struct Address: Codable {
        var port: UInt16
        var secret: String
        /// The server's process while it runs, and 0 once it has closed its terminals.
        package var process: Int32
    }

    package static let file = ThrushApp.folder.appending(path: "Server.json")

    /// A server to use in place of the app's own, as the `server` default, for tests and working on the app.
    private static let override = UserDefaults.standard.string(forKey: "server").flatMap(URL.init(string:))

    /// The most terminals the server keeps. Hidden tabs keep theirs attached, so it's well past the tabs anyone opens.
    private static let limit = 128
    /// The rows of history each terminal keeps, which a client gets whole when it attaches.
    private static let historyLimit = 10_000

    // MARK: The app

    /// Where the app's terminals attach, with the server's secret.
    static func url() -> URL {
        if let override { return override }
        let address = read() ?? {
            let address = Address(port: freePort(), secret: UUID().uuidString, process: 0)
            try? write(address)
            return address
        }()
        var url = URLComponents()
        url.scheme = "http"
        url.host = "127.0.0.1"
        url.port = Int(address.port)
        url.path = "/"
        url.queryItems = [URLQueryItem(name: "secret", value: address.secret)]
        return url.url!
    }

    /// Starts the server when it isn't running, as the app's login item, or as a process of its own when the system
    /// won't run that.
    static func start() {
        guard override == nil, !isRunning else { return }
        let label = (Bundle.main.bundleIdentifier ?? "") + ".server"
        let agent = SMAppService.agent(plistName: label + ".plist")
        Task.detached {
            // launchd starts the login item as it's registered, at login and after a crash, but not after it has closed
            // its terminals. Then the app asks launchd to start it, since a server the app started itself would count
            // as the app's, and the Dock would show the app running in the background after it quits.
            if agent.status == .enabled {
                if kickstart(label), await serves() { return }
                // launchd runs only the build that registered the login item, so another build registers it again.
                try? await agent.unregister()
            }
            do { try agent.register() } catch {
                FileHandle.standardError.write(Data("Thrush couldn't add its server as a login item: \(error)\n".utf8))
            }
            if agent.status == .enabled, await serves() { return }
            try? spawn()
        }
    }

    /// Closes every terminal along with the server, which starts again when the app next opens.
    static func end() {
        guard override == nil, let address = read(), address.process > 0 else { return }
        kill(address.process, SIGTERM)
    }

    private static var isRunning: Bool {
        guard let process = read()?.process else { return false }
        return isServer(process)
    }

    /// Whether a process is a server this app's executable runs, from this version or another, and not another program
    /// that took its number since. Its arguments tell, since the kernel keeps them, while an update takes the server's
    /// executable out from under it.
    private static func isServer(_ process: Int32) -> Bool {
        guard process > 0, let executable = Bundle.main.executableURL else { return false }
        return isServer(arguments(of: process), executable: executable.lastPathComponent)
    }

    static func isServer(_ arguments: [String], executable: String) -> Bool {
        arguments.count == 2 && URL(filePath: arguments[0]).lastPathComponent == executable && arguments[1] == argument
    }

    /// A process's arguments, the first naming its executable, as the kernel keeps them while it runs.
    static func arguments(of process: Int32) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, process]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        // The count, the executable's path, then each argument, every string ending in zeros.
        return buffer[4..<size].split(separator: 0).dropFirst().prefix(count).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Asks launchd to start a login item, and whether it took the request.
    private static func kickstart(_ label: String) -> Bool {
        let launchctl = Process()
        launchctl.executableURL = URL(filePath: "/bin/launchctl")
        launchctl.arguments = ["kickstart", "gui/\(getuid())/\(label)"]
        launchctl.standardOutput = FileHandle.nullDevice
        launchctl.standardError = FileHandle.nullDevice
        guard (try? launchctl.run()) != nil else { return false }
        launchctl.waitUntilExit()
        return launchctl.terminationStatus == 0
    }

    /// Whether a server records its process within a few seconds, which a start at login can take.
    private static func serves() async -> Bool {
        for _ in 0..<100 {
            if isRunning { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return isRunning
    }

    private static func spawn() throws {
        let server = Process()
        server.executableURL = Bundle.main.executableURL
        server.arguments = [argument]
        server.standardInput = FileHandle.nullDevice
        server.standardOutput = FileHandle.nullDevice
        try server.run()
    }

    /// A port on 127.0.0.1 that nothing listens on, which the system picks.
    private static func freePort() -> UInt16 {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(probe) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                _ = bind(probe, address, length)
                _ = getsockname(probe, address, &length)
            }
        }
        return UInt16(bigEndian: address.sin_port)
    }

    // MARK: The server

    /// Serves terminals at the app's address until the system ends the server, then marks the address as stopped.
    package static func serve() {
        // The server leaves the app's process group, so it outlives the app that started it.
        setsid()
        var address = read() ?? Address(port: 0, secret: UUID().uuidString, process: 0)
        var listened = false
        func run(at port: UInt16) throws {
            try TerminalServer(port: port, secret: address.secret, limit: limit, historyLimit: historyLimit).run { port in
                listened = true
                address.port = port
                address.process = getpid()
                try write(address)
            }
        }
        do {
            do { try run(at: address.port) } catch where !listened && address.port != 0 {
                // The login item and the app both started a server, and the other one is serving.
                usleep(200_000)
                if let other = read()?.process, other != getpid(), isServer(other) { return }
                // Something else took the port while the server was down, so the server moves.
                try run(at: 0)
            }
            address.process = 0
            try write(address)
        } catch {
            FileHandle.standardError.write(Data("Thrush's server stopped: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func read() -> Address? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(Address.self, from: data)
    }

    private static func write(_ address: Address) throws {
        try JSONEncoder().encode(address).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path(percentEncoded: false))
    }
}
