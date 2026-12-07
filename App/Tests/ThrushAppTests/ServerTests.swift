import Foundation
import Testing
@testable import ThrushApp

struct ServerTests {
    @Test func aServerIsKnownByItsArgumentsAfterAnUpdateTakesItsExecutable() throws {
        let folder = URL.temporaryDirectory.appending(path: "thrush-server-\(UUID().uuidString)", directoryHint: .isDirectory)
        let executable = folder.appending(path: "Thrush.app/Contents/MacOS/Thrush")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: executable)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let arguments = [executable.path(percentEncoded: false), "30"]
        #expect(Server.arguments(of: process.processIdentifier) == arguments)
        try FileManager.default.removeItem(at: folder)
        #expect(Server.arguments(of: process.processIdentifier) == arguments,
                "A server whose app was replaced still runs with its arguments.")

        #expect(Server.isServer(["Thrush", "--server"], executable: "Thrush"), "As launchd starts the login item.")
        #expect(Server.isServer([executable.path(percentEncoded: false), "--server"], executable: "Thrush"))
        #expect(!Server.isServer([executable.path(percentEncoded: false), "30"], executable: "Thrush"))
        #expect(!Server.isServer(["/bin/zsh", "--server"], executable: "Thrush"))
    }
}
