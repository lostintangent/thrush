import Foundation
import Testing
@testable import ThrushApp

@MainActor struct WorkspaceSaveTests {
    @Test func savesAreWrittenInTheOrderTheyreMadeAndAllOfThemByTheTimeSavedReturns() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        for index in 0..<40 { workspace.toggleFavorite(Location(URL(string: "https://site\(index).example/")!)) }
        await workspace.saved()
        let saved = try JSONDecoder().decode(Workspace.Saved.self, from: Data(contentsOf: file))
        #expect(saved.favorites?.map(\.text) == (0..<40).map { "site\($0).example" })
    }
}

@MainActor struct SplitTitleTests {
    @Test func aTerminalIsNamedForItsProgramAndFolderFromItsFirstFrame() {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        // Before its shell reports a folder, a new terminal is named for the one it opens in.
        #expect(workspace.terminal(in: URL(filePath: "/tmp/site/", directoryHint: .isDirectory)).title == "site")
        #expect(workspace.terminal().title == "~")

        let thrush = URL(filePath: "/Users/someone/thrush/", directoryHint: .isDirectory)
        #expect(Split.title("", program: "vim", folder: thrush) == "vim — thrush")
        #expect(Split.title("", program: "codex", folder: .homeDirectory) == "codex — ~")
        #expect(Split.title("notes.md - VIM", program: "vim", folder: thrush) == "notes.md - VIM")
    }
}

@MainActor struct WindowTests {
    @Test func choosingAnotherTabClosesTheLocationField() {
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!,
                                  file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        let window = Window(tabs: [Tab(workspace.terminal()), Tab(workspace.terminal())])
        window.isLocating = true
        window.selection = window.tabs[0].id
        #expect(window.isLocating)
        window.selection = window.tabs[1].id
        #expect(!window.isLocating)
    }
}
