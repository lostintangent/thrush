import Foundation
import ThrushServer

@main
enum ServerMain {
    static func main() {
        TerminalServer.runShellIfLaunched()
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("thrush-server: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        var port: UInt16?
        var shell = "/bin/zsh"
        var dataDirectory: URL?
        var limit = 16
        var secret: String?
        var file: URL?
        var arguments = CommandLine.arguments.dropFirst().makeIterator()
        let usage = "Usage: swift run thrush-server [--port PORT] [--shell EXECUTABLE] [--data-dir EMPTY_DIRECTORY] [--limit SHELLS] [--secret SECRET] [--file FILE]"
        while let option = arguments.next() {
            if option == "--help" { print(usage); return }
            guard let value = arguments.next() else { throw ServerOptionError(usage) }
            switch option {
            case "--port":
                guard let number = UInt16(value) else { throw ServerOptionError(usage) }
                port = number
            case "--shell": shell = URL(filePath: value).standardizedFileURL.path
            case "--data-dir": dataDirectory = URL(filePath: value).standardizedFileURL
            case "--limit":
                guard let number = Int(value), number > 0 else { throw ServerOptionError(usage) }
                limit = number
            case "--secret":
                guard !value.isEmpty else { throw ServerOptionError(usage) }
                secret = value
            case "--file": file = URL(filePath: value).standardizedFileURL
            default: throw ServerOptionError(usage)
            }
        }
        if file != nil, port != nil || secret != nil {
            throw ServerOptionError("The file names the port and secret, so --file takes neither --port nor --secret")
        }

        let files = FileManager.default
        guard files.isExecutableFile(atPath: shell) else { throw ServerOptionError("Shell is not executable: \(shell)") }
        // The build a SIGHUP runs in this one's place inherits the environment, and with it the workspace.
        let kept = ProcessInfo.processInfo.environment["THRUSH_SERVER_DATA"].map { URL(filePath: $0) }
        let data = kept ?? dataDirectory ?? files.temporaryDirectory.appending(path: "thrush-" + UUID().uuidString)
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        defer { if dataDirectory == nil { try? files.removeItem(at: data) } }
        if kept == nil {
            try files.createDirectory(at: data, withIntermediateDirectories: true, attributes: permissions)
            guard try files.contentsOfDirectory(atPath: data.path).isEmpty else {
                throw ServerOptionError("The data directory must be empty: \(data.path)")
            }
            let source = try JSONSerialization.data(withJSONObject: ["server": "thrush-server", "protocol": 1], options: [.prettyPrinted])
            try source.write(to: data.appending(path: "source.json"), options: .withoutOverwriting)
            for name in ["work", "home", "tmp"] {
                try files.createDirectory(at: data.appending(path: name), withIntermediateDirectories: false, attributes: permissions)
            }
            setenv("THRUSH_SERVER_DATA", data.path, 1)
        }
        let home = data.appending(path: "home").path
        let environment = [
            "HOME": home, "CFFIXED_USER_HOME": home, "TMPDIR": data.appending(path: "tmp").path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": shell, "LC_ALL": "en_US.UTF-8",
            "TERM": "xterm-256color", "COLORTERM": "truecolor",
        ]
        print("Shell directory: \(data.appending(path: "work").path)")
        let work = data.appending(path: "work")
        let server = if let file {
            try TerminalServer(file: file, limit: limit, shell: shell, login: false, directory: work, environment: environment)
        } else {
            try TerminalServer(port: port ?? 9138, secret: secret, limit: limit, shell: shell, login: false, directory: work,
                               environment: environment)
        }
        try server.run { port in FileHandle.standardOutput.write(Data("Listening on: http://127.0.0.1:\(port)/\n".utf8)) }
    }
}

private struct ServerOptionError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
