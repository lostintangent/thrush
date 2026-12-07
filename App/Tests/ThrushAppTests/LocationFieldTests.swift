import Foundation
import Testing
@testable import ThrushApp

@MainActor struct LocationFieldTests {
    @Test func theFieldReadsAFolderAnAddressOrACommand() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Workspace.entry("  ~  ") == .folder(URL(filePath: home, directoryHint: .isDirectory)))
        #expect(Workspace.entry("") == nil)
        let addresses = [
            "github.com/lostintangent/thrush": "https://github.com/lostintangent/thrush",
            "notes.md": "https://notes.md",
            "localhost:5173": "http://localhost:5173",
            "10.0.0.2:3000/x": "http://10.0.0.2:3000/x",
            "devbox:8080": "https://devbox:8080",
            "http://example": "http://example",
        ]
        for (entry, url) in addresses { #expect(Workspace.entry(entry) == .address(URL(string: url)!), "\(entry)") }
        for command in ["ls", "npm test", "./run.sh", "~/bin/nope", "/usr/bin/true", "git log -p .", "make -j8"] {
            #expect(Workspace.entry(command) == .command(command))
        }
    }
}
