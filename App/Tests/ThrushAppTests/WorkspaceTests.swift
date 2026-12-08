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

    @Test func whatTheWorkspaceRestoresItSavesAsItWas() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let server = URL(string: "ws://127.0.0.1:9/")!
        let folder = URL(filePath: "/tmp/", directoryHint: .isDirectory), address = URL(string: "http://localhost:5173/")!
        let pinned = UUID(), page = UUID(), terminal = UUID()
        let tree = SplitTree(root: .stack(.vertical, [page, terminal].map { .init(node: .split($0), share: 0.5) }))
        let tabs = [
            Workspace.Saved.Tab(id: UUID(), color: .green, pinned: true, focus: pinned, tree: SplitTree(pinned),
                                splits: [.init(id: pinned, location: folder)]),
            Workspace.Saved.Tab(id: UUID(), title: "API", focus: terminal, tree: tree,
                                splits: [.init(id: page, location: address, muted: true), .init(id: terminal, zoom: 2)]),
        ]
        let window = Workspace.Saved.Window(id: UUID(), tabs: tabs, selection: tabs[1].id)
        try JSONEncoder().encode(Workspace.Saved(windows: [window], front: window.id)).write(to: file)
        let restored = Workspace(server: server, file: file)
        restored.save()
        await restored.saved()

        let workspace = Workspace(server: server, file: file)
        let saved = try #require(workspace.windows.first)
        #expect(workspace.windows.count == 1 && workspace.front === saved && saved.id == window.id)
        #expect(saved.tabs.map(\.id) == tabs.map(\.id) && saved.selection == tabs[1].id)
        let (first, second) = (saved.tabs[0], saved.tabs[1])
        #expect(first.isPinned && first.color == .green && first.title == nil)
        #expect(first.focused.location == Location(folder))
        #expect(!second.isPinned && second.color == nil && second.shownTitle == "API")
        #expect(second.tree == tree && second.focus == terminal)
        #expect(second.splits[page]?.location?.url == address && second.splits[terminal]?.zoom == 2)
        #expect(second.splits[page]?.page?.isMuted == true && second.isMuted, "A muted tab stays muted from one launch to the next.")
    }
}

@MainActor struct SplitTitleTests {
    @Test func aTerminalIsNamedForItsProgramOrElseItsFolderFromItsFirstFrame() {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        // Before its shell reports a folder, a new terminal is named for the one it opens in.
        #expect(workspace.terminal(in: URL(filePath: "/tmp/site/", directoryHint: .isDirectory)).title == "site")
        #expect(workspace.terminal().title == "~")

        let thrush = URL(filePath: "/Users/someone/thrush/", directoryHint: .isDirectory)
        #expect(Split.title("", program: "btop", folder: .homeDirectory) == "btop")
        #expect(Split.title("notes.md - VIM", program: "vim", folder: thrush) == "notes.md - VIM")
    }

    /// A title a person gives a tab wins over its focused split's, whatever names that, until it's cleared.
    @Test func aTabsGivenTitleWinsOverItsSplitsUntilItsCleared() {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        let tab = Tab(workspace.terminal(in: URL(filePath: "/tmp/site/", directoryHint: .isDirectory)))
        workspace.rename(tab, " API server ")
        #expect(tab.title == "API server" && tab.shownTitle == "API server")
        workspace.rename(tab, "  ")
        #expect(tab.title == nil && tab.shownTitle == "site")
    }
}

@MainActor struct WindowTests {
    /// Merge All Windows brings every window's tabs to the end of the front one, in order, and closes the rest, and
    /// the front window keeps showing its tab.
    @Test func mergingAllWindowsBringsEveryTabIntoTheFrontOne() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let ids = (0..<5).map { _ in UUID() }
        func tab(_ id: UUID) -> Workspace.Saved.Tab {
            let split = UUID()
            return Workspace.Saved.Tab(id: id, focus: split, tree: SplitTree(split), splits: [])
        }
        let windows = [
            Workspace.Saved.Window(id: UUID(), tabs: [tab(ids[0]), tab(ids[1])], selection: ids[0]),
            Workspace.Saved.Window(id: UUID(), tabs: [tab(ids[2])], selection: ids[2]),
            Workspace.Saved.Window(id: UUID(), tabs: [tab(ids[3]), tab(ids[4])], selection: ids[4]),
        ]
        try JSONEncoder().encode(Workspace.Saved(windows: windows, front: windows[0].id)).write(to: file)
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        let front = try #require(workspace.windows.first)
        let others = workspace.windows.dropFirst()

        workspace.mergeAllWindows(into: front)
        #expect(workspace.windows.map(\.id) == [front.id])
        #expect(front.tabs.map(\.id) == ids && front.selection == ids[0])
        // A window always has a tab, since its view shows the selected one until it's gone.
        #expect(others.allSatisfy { !$0.tabs.isEmpty })
        await workspace.saved()
    }

    /// A tab dropped on a split's edge in another window brings its splits there arranged as they were, and its window
    /// closes as its last tab leaves. A split dropped on another tab's edge leaves its own tab for that one, and one
    /// dropped on its own tab's edge moves there.
    @Test func aTabOrSplitDroppedOnAnotherTabsEdgeJoinsThatTab() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let (a, b, c, d) = (UUID(), UUID(), UUID(), UUID())
        var row = SplitTree(b)
        row.insert(c, beside: b, on: .horizontal)
        let tabs = [UUID(), UUID(), UUID()]
        let windows = [
            Workspace.Saved.Window(id: UUID(), tabs: [
                Workspace.Saved.Tab(id: tabs[0], focus: a, tree: SplitTree(a), splits: []),
                Workspace.Saved.Tab(id: tabs[1], focus: d, tree: SplitTree(d), splits: []),
            ], selection: tabs[0]),
            Workspace.Saved.Window(id: UUID(), tabs: [Workspace.Saved.Tab(id: tabs[2], focus: c, tree: row, splits: [])],
                                   selection: tabs[2]),
        ]
        try JSONEncoder().encode(Workspace.Saved(windows: windows, front: windows[0].id)).write(to: file)
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        let (front, other) = (workspace.windows[0], workspace.windows[1])
        let (target, beside, moved) = (front.tabs[0], front.tabs[1], other.tabs[0])

        workspace.move(moved, from: other, onto: a, at: .down, in: target)
        #expect(workspace.windows.map(\.id) == [front.id])
        #expect(target.tree.root == .stack(.vertical, [.init(node: .split(a), share: 0.5), .init(node: row.root, share: 0.5)]))
        #expect(target.focus == c && Set(target.splits.keys) == [a, b, c])

        workspace.move(b, from: target, onto: d, at: .left, in: beside)
        #expect(target.tree.splits == [a, c] && target.splits[b] == nil)
        #expect(beside.tree.splits == [b, d] && beside.focus == b && beside.splits[b] != nil)

        workspace.move(c, from: target, onto: a, at: .up, in: target)
        #expect(target.tree.splits == [c, a] && target.focus == c)
        await workspace.saved()
    }

    @Test func choosingAnotherTabClosesTheLocationField() {
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!,
                                  file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        let window = Window(tabs: [Tab(workspace.terminal()), Tab(workspace.terminal())])
        (window.isLocating, window.isEditingAddress) = (true, true)
        window.selection = window.tabs[0].id
        #expect(window.isLocating && window.isEditingAddress)
        window.selection = window.tabs[1].id
        #expect(!window.isLocating)
        // So the next Open Location opens a tab rather than editing a page's address.
        window.isLocating = true
        #expect(!window.isEditingAddress)
    }

    /// New Web Tab's field edits the blank page it opens, so what's typed loads there.
    @Test func aNewWebTabOpensTheFieldOnABlankPageAtTheEnd() throws {
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!,
                                  file: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).json"))
        let window = Window(tabs: [Tab(workspace.terminal()), Tab(workspace.terminal())])
        window.selection = window.tabs[0].id
        workspace.newPage(in: window)
        #expect(window.tabs.count == 3)
        #expect(window.selection == window.tabs[2].id)
        let page = try #require(window.selectedTab.focused.page)
        #expect(page.address == Page.blank)
        #expect(window.isLocating && window.isEditingAddress)
    }

    /// A recent's xmark forgets it, and the next recent comes in at the foot of the five opened last.
    @Test func forgettingARecentBringsTheNextOneInAndKeepsTheFavorites() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let pages = (0..<7).map { Location(URL(string: "https://site\($0).example/")!) }
        try JSONEncoder().encode(Workspace.Saved(windows: [], favorites: [pages[0]], recents: pages)).write(to: file)
        let workspace = Workspace(server: URL(string: "ws://127.0.0.1:9/")!, file: file)
        #expect(workspace.lastOpened.map(\.url) == pages[1...5].map(\.url))
        workspace.forget(pages[2])
        #expect(workspace.lastOpened.map(\.url) == [1, 3, 4, 5, 6].map { pages[$0].url })
        #expect(workspace.favorites.map(\.url) == [pages[0].url])
    }
}
