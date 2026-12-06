import AppKit
import Observation
import Thrush
import WebKit

/// One of a tab's splits: a terminal or a web page.
@MainActor @Observable final class Split: Identifiable {
    enum Content {
        /// A shell on the app's server, whose ID there is the split's.
        case terminal(TerminalSession)
        case page(WebPage)
    }

    let id: UUID
    let content: Content

    init(id: UUID, content: Content) {
        self.id = id
        self.content = content
    }

    /// What the tab strip and window title show for the split.
    var title: String {
        switch content {
        case .terminal(let session):
            if !session.title.isEmpty { return session.title }
            if let folder = session.workingDirectory?.lastPathComponent, !folder.isEmpty { return folder }
            return "Terminal"
        case .page(let page):
            if !page.title.isEmpty { return page.title }
            return page.url?.host() ?? "Page"
        }
    }

    /// The folder a terminal's shell is in, so a tab opened from it starts there too.
    var folder: URL? {
        guard case .terminal(let session) = content, let url = session.workingDirectory, url.isFileURL else { return nil }
        return URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory)
    }
}

/// A window's tab: one split, or several arranged by a tree.
@MainActor @Observable final class Tab: Identifiable {
    let id: UUID
    private(set) var tree: SplitTree
    private(set) var splits: [UUID: Split]
    /// The split that takes keys.
    var focus: UUID

    init(id: UUID = UUID(), tree: SplitTree, splits: [Split], focus: UUID) {
        self.id = id
        self.tree = tree
        self.splits = Dictionary(uniqueKeysWithValues: splits.map { ($0.id, $0) })
        self.focus = tree.contains(focus) ? focus : tree.splits[0]
    }

    convenience init(_ split: Split) {
        self.init(tree: SplitTree(split.id), splits: [split], focus: split.id)
    }

    var focused: Split { splits[focus]! }
    var title: String { focused.title }

    /// Every split in reading order.
    var orderedSplits: [Split] { tree.splits.compactMap { splits[$0] } }

    func insert(_ split: Split, beside target: UUID, on axis: SplitTree.Axis, after: Bool = true) {
        splits[split.id] = split
        tree.insert(split.id, beside: target, on: axis, after: after)
        focus = split.id
    }

    /// Takes a split out of the tab and focuses the one that takes its space. The last split stays.
    func remove(_ id: UUID) -> (split: Split, neighbor: UUID, axis: SplitTree.Axis, after: Bool)? {
        guard let neighbor = tree.neighbor(takingSpaceOf: id), let split = splits[id] else { return nil }
        tree.remove(id)
        splits[id] = nil
        if focus == id { focus = neighbor.split }
        return (split, neighbor.split, neighbor.axis, neighbor.after)
    }

    func resize(_ divider: SplitTree.Divider, from start: SplitTree, by distance: CGFloat, in bounds: CGRect,
                spacing: CGFloat, minimum: CGFloat) {
        var tree = start
        tree.move(divider, by: distance, in: bounds, spacing: spacing, minimum: minimum)
        self.tree = tree
    }

    func even(_ divider: SplitTree.Divider) {
        tree.even(divider)
    }
}

/// A window of tabs.
@MainActor @Observable final class Window: Identifiable {
    let id: UUID
    var tabs: [Tab]
    var selection: UUID

    init(id: UUID = UUID(), tabs: [Tab], selection: UUID? = nil) {
        self.id = id
        self.tabs = tabs
        self.selection = selection.flatMap { id in tabs.first { $0.id == id }?.id } ?? tabs[0].id
    }

    var selectedTab: Tab { tabs.first { $0.id == selection } ?? tabs[0] }

    func insert(_ tab: Tab, at index: Int? = nil) {
        let index = index ?? (tabs.firstIndex { $0.id == selection }.map { $0 + 1 } ?? tabs.count)
        tabs.insert(tab, at: min(index, tabs.count))
        selection = tab.id
    }

    /// Takes a tab out of the window and selects its neighbor, the one after it or, for the last, before it.
    func remove(_ tab: Tab) -> Int? {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return nil }
        tabs.remove(at: index)
        if selection == tab.id, !tabs.isEmpty { selection = tabs[min(index, tabs.count - 1)].id }
        return index
    }

    func selectTab(offset: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == selection }) else { return }
        selection = tabs[(index + offset + tabs.count) % tabs.count].id
    }
}

/// Every window, the tabs and splits closed a moment ago, and the server their shells run on.
@MainActor @Observable final class Workspace {
    static let shared = Workspace(server: UserDefaults.standard.string(forKey: "server").flatMap(URL.init(string:))
        ?? URL(string: "http://127.0.0.1:9138")!)

    /// How long a closed terminal's shell keeps running, so ⇧⌘T brings it back live.
    static let closedShellLifetime = Duration.seconds(30)

    /// Where the windows, tabs and splits are saved for the next launch.
    static let file = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "Thrush", directoryHint: .isDirectory)
        .appending(path: "Workspace.json")

    let server: URL
    private(set) var windows: [Window] = []
    /// The window in front, which the menus act on.
    var mainWindow: Window?
    @ObservationIgnored private var controllers: [UUID: WindowController] = [:]
    private var closed: [Closed] = []
    /// Set as the app quits, when windows close without closing their shells.
    private(set) var isQuitting = false

    private struct Closed {
        enum Item {
            case split(Split, tab: UUID, beside: UUID, axis: SplitTree.Axis, after: Bool)
            case tab(Tab, window: UUID, index: Int)
            case window(Window)
        }
        let id = UUID()
        let item: Item
    }

    init(server: URL) {
        self.server = server
        restore()
    }

    func window(_ id: UUID) -> Window? { windows.first { $0.id == id } }

    // MARK: Splits

    /// A terminal on a new shell, started in `folder` when there is one.
    func terminal(id: UUID = UUID(), in folder: URL? = nil) -> Split {
        var url = server
        if let folder { url.append(queryItems: [URLQueryItem(name: "directory", value: folder.path(percentEncoded: false))]) }
        return Split(id: id, content: .terminal(TerminalSession(url: url, id: id.uuidString)))
    }

    func page(id: UUID = UUID(), _ url: URL) -> Split {
        let page = WebPage()
        page.isInspectable = true
        page.load(url)
        return Split(id: id, content: .page(page))
    }

    // MARK: Windows and tabs

    /// Opens the windows saved at the last quit, with the one that was in front in front again, or a new window.
    func launch() {
        if windows.isEmpty { return newWindow() }
        let front = mainWindow ?? windows[windows.count - 1]
        for window in windows where window !== front { show(window) }
        show(front)
    }

    /// Opens a window, or brings it to the front.
    func show(_ window: Window) {
        let controller = controllers[window.id] ?? WindowController(window: window)
        controllers[window.id] = controller
        controller.showWindow(nil)
    }

    /// Opens a window with one terminal, in `folder` when there is one.
    func newWindow(in folder: URL? = nil) {
        let window = Window(tabs: [Tab(terminal(in: folder))])
        windows.append(window)
        save()
        show(window)
    }

    func newTab(in window: Window) {
        window.insert(Tab(terminal(in: window.selectedTab.focused.folder)))
        save()
    }

    func split(_ window: Window, on axis: SplitTree.Axis) {
        let tab = window.selectedTab
        tab.insert(terminal(in: tab.focused.folder), beside: tab.focus, on: axis)
        save()
    }

    /// Closes the focused split, or its tab when it's the tab's only one, or the window with its last tab.
    func close(in window: Window) {
        let tab = window.selectedTab
        if let removed = tab.remove(tab.focus) {
            bury(.split(removed.split, tab: tab.id, beside: removed.neighbor, axis: removed.axis, after: removed.after))
        } else if window.tabs.count > 1, let index = window.remove(tab) {
            bury(.tab(tab, window: window.id, index: index))
        } else {
            return closeWindow(window)
        }
        save()
    }

    func close(_ tab: Tab, in window: Window) {
        guard window.tabs.count > 1, let index = window.remove(tab) else { return }
        bury(.tab(tab, window: window.id, index: index))
        save()
    }

    /// Forgets a window a person closed, keeping its shells for a moment so ⇧⌘T can bring it back. Quitting closes
    /// windows too, and leaves them as they are for the next launch.
    func closeWindow(_ window: Window) {
        guard !isQuitting, let index = windows.firstIndex(where: { $0.id == window.id }) else { return }
        windows.remove(at: index)
        if mainWindow === window { mainWindow = nil }
        bury(.window(window))
        save()
        controllers.removeValue(forKey: window.id)?.close()
    }

    /// Forgets a window a person closed with its close button, which AppKit is closing already.
    func windowWillClose(_ window: Window) {
        controllers[window.id] = nil
        closeWindow(window)
    }

    /// Brings back the last split, tab or window closed.
    func reopen(in current: Window?) {
        guard let last = closed.popLast() else { return }
        switch last.item {
        case .split(let split, let tabID, let beside, let axis, let after):
            if let tab = windows.lazy.flatMap(\.tabs).first(where: { $0.id == tabID }), tab.tree.contains(beside) {
                tab.insert(split, beside: beside, on: axis, after: after)
                windows.first { $0.tabs.contains { $0 === tab } }?.selection = tab.id
            } else {
                place(Tab(split), in: current)
            }
        case .tab(let tab, let windowID, let index):
            if let window = window(windowID) {
                window.insert(tab, at: index)
            } else {
                place(tab, in: current)
            }
        case .window(let window):
            windows.append(window)
            show(window)
        }
        save()
    }

    var canReopen: Bool { !closed.isEmpty }

    /// Puts a tab whose window is gone in the current window, or in a window of its own.
    private func place(_ tab: Tab, in window: Window?) {
        if let window, self.window(window.id) != nil { return window.insert(tab) }
        let window = Window(tabs: [tab])
        windows.append(window)
        show(window)
    }

    private func bury(_ item: Closed.Item) {
        let entry = Closed(item: item)
        closed.append(entry)
        Task { [weak self] in
            try? await Task.sleep(for: Self.closedShellLifetime)
            await self?.expire(entry.id)
        }
    }

    private func expire(_ id: UUID) async {
        guard let index = closed.firstIndex(where: { $0.id == id }) else { return }
        let entry = closed.remove(at: index)
        if case .window(let window) = entry.item { NSWindow.removeFrame(usingName: WindowController.frameName(window.id)) }
        await Self.closeShells(of: entry)
    }

    private static func closeShells(of entry: Closed) async {
        let splits: [Split] = switch entry.item {
        case .split(let split, _, _, _, _): [split]
        case .tab(let tab, _, _): Array(tab.splits.values)
        case .window(let window): window.tabs.flatMap { $0.splits.values }
        }
        for split in splits {
            if case .terminal(let session) = split.content { await session.close() }
        }
    }

    /// Saves where everything is and ends the shells closed a moment ago, since nothing can bring them back.
    func quit() async {
        isQuitting = true
        save()
        let entries = closed
        closed = []
        await withTaskGroup { group in
            for entry in entries { group.addTask { await Self.closeShells(of: entry) } }
        }
    }

    // MARK: Links

    /// Opens a link a terminal printed: a local address, or any link with ⇧⌘, in a web tab beside the current one,
    /// and anything else in the default browser. Returns false for the system to open it.
    func open(_ url: URL, from window: Window, inWebTab forced: Bool) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()), forced || Self.isLocal(url) else { return false }
        window.insert(Tab(page(url)))
        save()
        return true
    }

    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(host) || host.hasSuffix(".localhost")
    }

    // MARK: Saving

    private struct Saved: Codable {
        struct Window: Codable {
            var id: UUID
            var tabs: [Tab]
            var selection: UUID
        }
        struct Tab: Codable {
            var id: UUID
            var tree: SplitTree
            var focus: UUID
            /// The page each web split shows. Every other split is a terminal.
            var pages: [UUID: URL]
            /// The folder each terminal was in, for a shell started again after the Mac restarts.
            var folders: [UUID: URL]
        }
        var windows: [Window]
        /// The window that was in front.
        var front: UUID?
    }

    func save() {
        let saved = Saved(windows: windows.map { window in
            Saved.Window(id: window.id, tabs: window.tabs.map { tab in
                var pages: [UUID: URL] = [:], folders: [UUID: URL] = [:]
                for split in tab.splits.values {
                    switch split.content {
                    case .page(let page): pages[split.id] = page.url
                    case .terminal: folders[split.id] = split.folder
                    }
                }
                return Saved.Tab(id: tab.id, tree: tab.tree, focus: tab.focus, pages: pages, folders: folders)
            }, selection: window.selection)
        }, front: mainWindow?.id)
        do {
            try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: Self.file, options: .atomic)
        } catch {
            print("Thrush couldn't save its windows: \(error)")
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Self.file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        windows = saved.windows.compactMap { window in
            let tabs = window.tabs.map { tab in
                Tab(id: tab.id, tree: tab.tree, splits: tab.tree.splits.map { id in
                    tab.pages[id].map { page(id: id, $0) } ?? terminal(id: id, in: tab.folders[id])
                }, focus: tab.focus)
            }
            return tabs.isEmpty ? nil : Window(id: window.id, tabs: tabs, selection: window.selection)
        }
        mainWindow = windows.first { $0.id == saved.front }
    }
}
