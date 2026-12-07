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
            Workspace.Saved.Tab(id: UUID(), tree: SplitTree(pinned), focus: pinned, locations: [pinned: folder],
                                pinned: true, color: .green),
            Workspace.Saved.Tab(id: UUID(), tree: tree, focus: terminal, locations: [page: address],
                                fontSizeOffsets: [terminal: 2], inherited: .green),
        ]
        let window = Workspace.Saved.Window(id: UUID(), tabs: tabs, selection: tabs[1].id)
        try JSONEncoder().encode(Workspace.Saved(windows: [window], front: window.id)).write(to: file)
        let restored = Workspace(server: server, file: file)
        restored.save()
        await restored.saved()

        let workspace = Workspace(server: server, file: file)
        let saved = try #require(workspace.windows.first)
        #expect(workspace.windows.count == 1 && workspace.mainWindow === saved && saved.id == window.id)
        #expect(saved.tabs.map(\.id) == tabs.map(\.id) && saved.selection == tabs[1].id)
        let (first, second) = (saved.tabs[0], saved.tabs[1])
        #expect(first.isPinned && first.chosenTint == .green && first.focused.location == Location(folder))
        #expect(!second.isPinned && second.chosenTint == nil && second.inherited == .green)
        #expect(second.tree == tree && second.focus == terminal)
        #expect(second.splits[page]?.location?.url == address && second.splits[terminal]?.fontSizeOffset == 2)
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
    /// Merge All Windows brings every window's tabs to the end of the front one, in order, and closes the rest, and
    /// the front window keeps showing its tab.
    @Test func mergingAllWindowsBringsEveryTabIntoTheFrontOne() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let ids = (0..<5).map { _ in UUID() }
        func tab(_ id: UUID) -> Workspace.Saved.Tab {
            let split = UUID()
            return Workspace.Saved.Tab(id: id, tree: SplitTree(split), focus: split, locations: [:])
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
                Workspace.Saved.Tab(id: tabs[0], tree: SplitTree(a), focus: a, locations: [:]),
                Workspace.Saved.Tab(id: tabs[1], tree: SplitTree(d), focus: d, locations: [:]),
            ], selection: tabs[0]),
            Workspace.Saved.Window(id: UUID(), tabs: [Workspace.Saved.Tab(id: tabs[2], tree: row, focus: c, locations: [:])],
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
        window.isLocating = true
        window.selection = window.tabs[0].id
        #expect(window.isLocating)
        window.selection = window.tabs[1].id
        #expect(!window.isLocating)
    }
}
