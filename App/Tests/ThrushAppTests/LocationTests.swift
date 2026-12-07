import Foundation
import Testing
@testable import ThrushApp

struct LocationTests {
    private func page(_ address: String, _ title: String? = nil) -> Location {
        Location(URL(string: address)!, title: title)
    }

    @Test func aPageShowsItsAddressWithoutItsSchemeAndAFolderItsPathFromHome() {
        #expect(page("http://localhost:5173").text == "localhost:5173")
        #expect(page("http://localhost:5173").url == page("http://localhost:5173/").url, "A root reads the same either way.")
        #expect(page("https://github.com/lostintangent/thrush/").text == "github.com/lostintangent/thrush/")
        #expect(page("https://example.com/?q=1").text == "example.com/?q=1")
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(Location(home.appending(path: "Developer/thrush")).text == "~/Developer/thrush")
        #expect(Location(home).text == "~")
        #expect(Location(URL(filePath: "/tmp/")).text == "/tmp")
    }

    @Test func openingAgainMovesARowToTheFrontAndKeepsItsTitleAndTheLatestFifty() {
        let older = (0..<50).map { page("https://site\($0).example/") }
        var recents = Location.remembering(page("http://localhost:5173/", "Thrush"), in: older)
        #expect(recents.count == 50 && recents.first?.title == "Thrush" && recents.last?.text == "site48.example")
        recents = Location.remembering(page("https://site3.example/"), in: recents)
        recents = Location.remembering(page("http://localhost:5173"), in: recents)
        #expect(recents.prefix(2).map(\.text) == ["localhost:5173", "site3.example"])
        #expect(recents.first?.title == "Thrush", "A row opened again keeps the title it had.")
        #expect(recents.count == 50)
    }

    @Test func theListLeadsWithFavoritesAndPutsFirstWhatTheTypingCompletes() {
        let favorites = [page("https://github.com/"), page("http://localhost:3000/", "Toy Box")]
        let recents = (1...7).map { page("http://localhost:\(5170 + $0)/") } + [page("https://github.com/")]
        let empty = Location.list(for: "", favorites: favorites, recents: recents)
        #expect(empty.map(\.text) == ["github.com", "localhost:3000"] + (5171...5175).map { "localhost:\($0)" },
                "Nothing typed lists the favorites and the five opened last that aren't favorites.")
        #expect(Location.list(for: "toy", favorites: favorites, recents: recents).map(\.text) == ["localhost:3000"],
                "Typing finds a page by its title too.")
        let typed = Location.list(for: "LOCALHOST:517", favorites: favorites, recents: recents)
        #expect(typed.first?.text == "localhost:5171" && typed.count == 7 && typed.allSatisfy { $0.completes("localhost:517") })
        #expect(Location.list(for: "hub", favorites: favorites, recents: recents).map(\.text) == ["github.com"],
                "A favorite shows once, and a row that only contains the typing still shows.")
        #expect(Location.list(for: "local", favorites: favorites, recents: recents).count == Location.listLimit)
    }

    @Test func typingListsTheAddressesTerminalsPrintedAfterFavoritesAndBeforeRecents() {
        let favorites = [page("http://localhost:3000/", "Toy Box")]
        let recents = [page("http://localhost:5174/"), page("http://localhost:5173/", "Thrush")]
        let printed = ["http://localhost:5173", "http://localhost:4000/", "http://localhost:3000/"].map { URL(string: $0)! }
        #expect(Location.list(for: "", favorites: favorites, localAddresses: printed, recents: recents).map(\.text)
                    == ["localhost:3000", "localhost:5174", "localhost:5173"], "Nothing typed lists no printed address.")
        let rows = Location.list(for: "local", favorites: favorites, localAddresses: printed, recents: recents)
        #expect(rows.map(\.text) == ["localhost:3000", "localhost:5173", "localhost:4000", "localhost:5174"])
        #expect(rows[1].title == "Thrush", "A printed address that's a recent should show its page's title.")
    }

    @Test func aLocalAddressAnswersWhileItsServerListens() async throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listens = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, length) == 0 && listen(server, 4) == 0 && getsockname(server, $0, &length) == 0
            }
        }
        try #require(listens)
        let port = UInt16(bigEndian: address.sin_port)
        for host in ["127.0.0.1", "localhost", "app.localhost"] {
            #expect(await Workspace.answers(URL(string: "http://\(host):\(port)/")!), "\(host) should answer.")
        }
        close(server)
        #expect(!(await Workspace.answers(URL(string: "http://localhost:\(port)/")!)), "A server that stopped doesn't answer.")
    }

    @Test func aRowTheFieldCompletesInAnotherCaseStillOpensOnReturn() throws {
        let row = page("http://localhost:5173/App")
        let shown = try #require(row.completion(of: "localhost:5173/a"))
        #expect(shown == "localhost:5173/app", "The field keeps what was typed as it was.")
        #expect(row.isNamed(by: shown), "Return should open the row the field completed to.")
        #expect(!row.isNamed(by: "localhost:5173/ap"))
    }

    @Test func aPathCompletesToTheFoldersInItAsGoToFolderDoes() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        for folder in ["Alpha", "alps", "beta", ".hidden"] {
            try files.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appending(path: "almanac.txt"))
        defer { try? files.removeItem(at: root) }
        let path = root.path(percentEncoded: false)
        let base = path.hasSuffix("/") ? path : path + "/"
        #expect(Location.folders(completing: base + "al").map(\.url.lastPathComponent) == ["Alpha", "alps"],
                "Folders only, whatever their case.")
        #expect(Location.folders(completing: base).map(\.url.lastPathComponent) == ["Alpha", "alps", "beta"])
        #expect(Location.folders(completing: base + ".h").map(\.url.lastPathComponent) == [".hidden"])
        #expect(Location.folders(completing: "notes").isEmpty, "Only a path completes to folders.")
        let list = Location.list(for: base + "AL", favorites: [], recents: [])
        #expect(list.first?.completes(base + "AL") == true)
    }
}

@MainActor struct LocationFieldTests {
    @Test func theFieldReadsAFolderAnAddressOrACommand() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(Workspace.entry("  ~  ") == .folder(URL(filePath: home, directoryHint: .isDirectory)))
        #expect(Workspace.entry("") == nil)
        let addresses = [
            "github.com/lostintangent/thrush": "https://github.com/lostintangent/thrush",
            "notes.md": "https://notes.md",
            "localhost:5173": "http://localhost:5173",
            "app.localhost:3000": "http://app.localhost:3000",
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

@MainActor struct SavedLocationTests {
    /// A tab as Workspace.json saved it before locations, with its pages and its terminals' folders apart.
    private struct TabBeforeLocations: Codable {
        var id: UUID
        var tree: SplitTree
        var focus: UUID
        var pages: [UUID: URL]
        var folders: [UUID: URL]
    }

    @Test func aSaveFromBeforeLocationsRestoresItsPagesAndFolders() throws {
        let page = UUID(), terminal = UUID(), home = UUID()
        let tree = SplitTree(root: .stack(.horizontal, [page, terminal, home].map { .init(node: .split($0), share: 1.0 / 3) }))
        let before = TabBeforeLocations(id: UUID(), tree: tree, focus: page,
                                        pages: [page: URL(string: "http://localhost:5173/")!],
                                        folders: [terminal: URL(filePath: "/tmp/", directoryHint: .isDirectory)])
        let tab = try JSONDecoder().decode(Workspace.Saved.Tab.self, from: JSONEncoder().encode(before))
        let locations = tab.savedLocations.mapValues { Location($0) }
        #expect(locations[page]?.isFolder == false && locations[page]?.text == "localhost:5173")
        #expect(locations[terminal]?.isFolder == true, "A folder restores as a terminal there.")
        #expect(locations[home] == nil, "A terminal with no folder restores in the home folder.")
    }
}
