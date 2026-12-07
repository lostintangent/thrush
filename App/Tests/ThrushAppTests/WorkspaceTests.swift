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
