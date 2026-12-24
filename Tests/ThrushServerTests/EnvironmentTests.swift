#if os(macOS)
import Darwin
import Foundation
import Testing
import ThrushServer

/// A shell starts from what a login gives, whatever the process that started the server carries.
@Test func aShellStartsFromWhatALoginGives() throws {
    let user = try #require(getpwuid(getuid())?.pointee)
    let process = ["HOME": "/tmp/elsewhere", "PATH": "/opt/tools/bin", "ZDOTDIR": "/tmp/elsewhere/zsh",
                   "DEVELOPER_DIR": "/Applications/Xcode.app", "SSH_AUTH_SOCK": "/tmp/agent", "LANG": "fr_FR.UTF-8"]
    let environment = TerminalServer.loginEnvironment(shell: "/bin/zsh", from: process)
    #expect(environment["HOME"] == String(cString: user.pw_dir))
    #expect(environment["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin")
    #expect(environment["ZDOTDIR"] == nil && environment["DEVELOPER_DIR"] == nil)
    #expect(environment["SSH_AUTH_SOCK"] == "/tmp/agent")
    #expect(environment["LANG"] == "fr_FR.UTF-8")
}

/// A shell starts with the app's variables for its ID over what a login gives, and zsh is set up over them.
@Test func aShellStartsWithTheAppsVariablesForItsID() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "thrush-environment-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try TerminalServer(file: folder.appending(path: "server.json")) { id in
        ["SPLIT": id ?? "none", "PATH": "/app/bin:/usr/bin:/bin", "ZDOTDIR": "/app/zsh"]
    }
    let environment = server.environment(for: "left", shell: "/bin/zsh")
    #expect(environment["SPLIT"] == "left")
    #expect(environment["PATH"] == "/app/bin:/usr/bin:/bin")
    #expect(environment["HOME"] == TerminalServer.loginEnvironment(shell: "/bin/zsh")["HOME"])
    #expect(environment["THRUSH_ZDOTDIR"] == "/app/zsh" && environment["ZDOTDIR"] != "/app/zsh")
    #expect(server.environment(for: nil, shell: "/bin/zsh")["SPLIT"] == "none")
}

/// A launcher that passes an empty language gets the user's, as one that passes none does.
@Test func anEmptyLanguageGivesWayToTheUsers() {
    let language = TerminalServer.loginEnvironment(shell: "/bin/zsh", from: ["LANG": ""])["LANG"]
    #expect(language == TerminalServer.loginEnvironment(shell: "/bin/zsh", from: [:])["LANG"])
    #expect(language?.hasSuffix(".UTF-8") == true)
}
#endif
