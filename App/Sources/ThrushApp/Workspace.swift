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
    /// The points a terminal's font size steps from the Settings size, from ⌘+ and ⌘−, so a change in Settings
    /// still moves it.
    var fontSizeOffset = 0.0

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

    /// How a terminal's shell ended, once it has.
    var exit: TerminalSession.Exit? {
        guard case .terminal(let session) = content else { return nil }
        return session.exit
    }
}

/// A window's tab: one split, or several arranged by a tree.
@MainActor @Observable final class Tab: Identifiable {
    let id: UUID
    private(set) var tree: SplitTree
    private(set) var splits: [UUID: Split]
    /// The split that takes keys.
    var focus: UUID
    /// Whether the tab sits with the pinned tabs at the start of the strip, as an icon.
    var isPinned = false
    /// The tint a person chose from the tab's menu, over the one its project gives it.
    var color: Tint?
    /// The tint of the tab that opened this one, which a page keeps since it has no project of its own.
    var inherited: Tint?
    /// Whether the focused split fills the tab, covering the others.
    var isZoomed = false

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

    /// The tab's hue: the one chosen for it, or its project's, or the one it took from the tab that opened it.
    var tint: Tint? {
        if let color { return color }
        for split in [focused] + orderedSplits {
            if let tint = Tint.project(of: split.folder) { return tint }
        }
        return inherited
    }

    /// Every split in reading order.
    var orderedSplits: [Split] { tree.splits.compactMap { splits[$0] } }

    /// Whether a program in the tab wrote while nobody could see it.
    var hasUnseenOutput: Bool {
        splits.values.contains { split in
            guard case .terminal(let session) = split.content else { return false }
            return session.hasUnseenOutput
        }
    }

    func insert(_ split: Split, beside target: UUID, on axis: SplitTree.Axis, after: Bool = true) {
        splits[split.id] = split
        tree.insert(split.id, beside: target, on: axis, after: after)
        focus = split.id
        isZoomed = false
    }

    /// Puts a new split in an old one's place, as New Shell does for a shell that ended.
    func replace(_ old: UUID, with split: Split) {
        guard splits[old] != nil else { return }
        tree.replace(old, with: split.id)
        splits[old] = nil
        splits[split.id] = split
        if focus == old { focus = split.id }
    }

    /// Takes a split out of the tab and focuses the one that takes its space. The last split stays.
    func remove(_ id: UUID) -> Split? {
        guard let neighbor = tree.neighbor(takingSpaceOf: id), let split = splits[id] else { return nil }
        tree.remove(id)
        splits[id] = nil
        if focus == id { focus = neighbor.split }
        isZoomed = false
        return split
    }

    /// Brings back a split that closed from `tree`, and focuses it. When nothing in the tab has changed since, `tree`
    /// comes back whole, and otherwise the split opens beside the one that took its space. Returns false when that
    /// one is gone too.
    func reopen(_ split: Split, from tree: SplitTree) -> Bool {
        var left = tree
        left.remove(split.id)
        if left == self.tree {
            self.tree = tree
        } else if let neighbor = tree.neighbor(takingSpaceOf: split.id), self.tree.contains(neighbor.split) {
            self.tree.insert(split.id, beside: neighbor.split, on: neighbor.axis, after: neighbor.after)
        } else {
            return false
        }
        splits[split.id] = split
        focus = split.id
        isZoomed = false
        return true
    }

    /// Moves a split onto another's edge, where it takes half that split's space, and focuses it.
    func move(_ id: UUID, onto target: UUID, at edge: SplitTree.Direction) {
        tree.move(id, onto: target, at: edge)
        focus = id
        isZoomed = false
    }

    /// Moves dividers from where a drag found them, each by the drag along its own axis.
    func resize(_ dividers: [SplitTree.Divider], from start: SplitTree, by translation: CGSize, in bounds: CGRect,
                spacing: CGFloat, minimum: (SplitTree.Axis) -> CGFloat, covered: CGFloat, snap: CGFloat) {
        var tree = start
        tree.move(dividers, by: translation, in: bounds, spacing: spacing, minimum: minimum, covered: covered,
                  snap: snap)
        if tree != self.tree { self.tree = tree }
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

    /// How many tabs are pinned, which always come first.
    var pinnedCount: Int { tabs.prefix { $0.isPinned }.count }

    /// Puts a tab after the selected one, or at `index`, and selects it. A pinned tab stays among the pinned ones,
    /// and any other after them.
    func insert(_ tab: Tab, at index: Int? = nil) {
        let index = index ?? (tabs.firstIndex { $0.id == selection }.map { $0 + 1 } ?? tabs.count)
        let pinned = pinnedCount
        tabs.insert(tab, at: tab.isPinned ? min(index, pinned) : min(max(index, pinned), tabs.count))
        selection = tab.id
    }

    /// Moves a tab to `index`, keeping the pinned tabs first.
    func move(_ tab: Tab, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: from)
        let pinned = pinnedCount
        tabs.insert(tab, at: tab.isPinned ? min(index, pinned) : min(max(index, pinned), tabs.count))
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
    static let shared = Workspace(server: Server.url())

    /// How long a closed terminal's shell keeps running, so ⇧⌘T brings it back live.
    static let closedShellLifetime = Duration.seconds(30)

    /// Where the windows, tabs and splits are saved for the next launch.
    static let file = appFolder.appending(path: "Workspace.json")

    /// Where terminals attach, with the server's secret.
    let server: URL
    private(set) var windows: [Window] = []
    /// The window in front, which the menus act on.
    var mainWindow: Window?
    @ObservationIgnored private var controllers: [UUID: WindowController] = [:]
    private var closed: [Closed] = []
    /// Set as the app quits, when windows close without closing their shells.
    private(set) var isQuitting = false
    /// Whether quitting ends every shell too, as Quit and End All Shells does.
    var endsShells = false

    private struct Closed {
        enum Item {
            /// A split, with its tab's tree before it closed.
            case split(Split, tab: UUID, tree: SplitTree)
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
        var url = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        if let folder {
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "directory", value: folder.path(percentEncoded: false))]
        }
        return Split(id: id, content: .terminal(TerminalSession(url: url.url!, id: id.uuidString)))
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

    /// Opens a window, or brings it to the front. A new window fills `frame` on the screen when there is one.
    func show(_ window: Window, frame: CGRect? = nil) {
        let controller = controllers[window.id] ?? WindowController(window: window, frame: frame)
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

    /// Opens a terminal at the end of the strip, in the selected tab's folder.
    func newTab(in window: Window) {
        window.insert(Tab(terminal(in: window.selectedTab.focused.folder)), at: window.tabs.count)
        save()
    }

    /// Opens a terminal right after a tab, in its folder, as its menu's New Tab After does.
    func newTab(after tab: Tab, in window: Window) {
        guard let index = window.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        window.insert(Tab(terminal(in: tab.focused.folder)), at: index + 1)
        save()
    }

    /// Pins a tab after the pinned ones, or unpins it to the start of the rest.
    func pin(_ tab: Tab, in window: Window) {
        let pinned = window.pinnedCount
        tab.isPinned.toggle()
        window.move(tab, to: tab.isPinned ? pinned : pinned - 1)
        save()
    }

    func color(_ tab: Tab, _ tint: Tint?) {
        tab.color = tint
        save()
    }

    /// Moves a tab out to a window of its own, which opens a step down and across from this one.
    func moveToNewWindow(_ tab: Tab, from window: Window) {
        guard window.tabs.count > 1, window.remove(tab) != nil else { return }
        let new = Window(tabs: [tab])
        windows.append(new)
        save()
        show(new)
    }

    /// Moves a split out of its tab into a tab of its own at `index`, as dropping it in the strip does, and selects
    /// it.
    func moveToNewTab(_ id: UUID, from tab: Tab, in window: Window, at index: Int) {
        guard let split = tab.remove(id) else { return }
        window.insert(Self.tab(holding: split, from: tab), at: index)
        save()
    }

    /// Moves a split out of its tab into a window of its own that fills `frame` on the screen, as dropping it in the
    /// middle of a canvas or on the desktop does.
    func moveToNewWindow(_ id: UUID, from tab: Tab, frame: CGRect) {
        guard let split = tab.remove(id) else { return }
        let new = Window(tabs: [Self.tab(holding: split, from: tab)])
        windows.append(new)
        save()
        show(new, frame: frame)
    }

    /// A tab for a split that leaves another, where a page keeps the tint it had, since it has no project of its own.
    private static func tab(holding split: Split, from tab: Tab) -> Tab {
        let new = Tab(split)
        if case .page = split.content { new.inherited = tab.tint }
        return new
    }

    /// Closes every tab but this one and the pinned ones.
    func closeOthers(_ tab: Tab, in window: Window) {
        window.selection = tab.id
        for other in window.tabs.reversed() where other.id != tab.id && !other.isPinned {
            if let index = window.remove(other) { bury(.tab(other, window: window.id, index: index)) }
        }
        save()
    }

    /// Starts a new shell where one ended, in the same folder.
    func newShell(replacing split: Split, in tab: Tab) {
        let new = terminal(in: split.folder)
        new.fontSizeOffset = split.fontSizeOffset
        tab.replace(split.id, with: new)
        save()
    }

    /// Closes the split, tab or window of a shell that exited cleanly. Nothing is left to bring back.
    func shellExited(_ split: Split, in window: Window) {
        guard let tab = window.tabs.first(where: { $0.splits[split.id] != nil }) else { return }
        if tab.remove(split.id) == nil {
            guard window.tabs.count > 1 else { return closeWindow(window, keepsShells: false) }
            _ = window.remove(tab)
        }
        save()
    }

    /// Splits the focused split with a terminal in its folder, at its font size.
    func split(_ window: Window, on axis: SplitTree.Axis) {
        let tab = window.selectedTab
        let new = terminal(in: tab.focused.folder)
        new.fontSizeOffset = tab.focused.fontSizeOffset
        tab.insert(new, beside: tab.focus, on: axis)
        save()
    }

    /// Closes the focused split, or its tab when it's the tab's only one, or the window with its last tab.
    func close(in window: Window) {
        let tab = window.selectedTab
        let tree = tab.tree
        if let split = tab.remove(tab.focus) {
            bury(.split(split, tab: tab.id, tree: tree))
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
    func closeWindow(_ window: Window, keepsShells: Bool = true) {
        guard !isQuitting, let index = windows.firstIndex(where: { $0.id == window.id }) else { return }
        windows.remove(at: index)
        if mainWindow === window { mainWindow = nil }
        if keepsShells { bury(.window(window)) }
        save()
        controllers.removeValue(forKey: window.id)?.close()
    }

    func controller(of window: Window) -> WindowController? { controllers[window.id] }

    /// Forgets a window a person closed with its close button, which AppKit is closing already.
    func windowWillClose(_ window: Window) {
        controllers[window.id] = nil
        closeWindow(window)
    }

    /// Brings back the last split, tab or window closed.
    func reopen(in current: Window?) {
        guard let last = closed.popLast() else { return }
        switch last.item {
        case .split(let split, let tabID, let tree):
            if let window = windows.first(where: { $0.tabs.contains { $0.id == tabID } }),
               let tab = window.tabs.first(where: { $0.id == tabID }), tab.reopen(split, from: tree) {
                window.selection = tab.id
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
        case .split(let split, _, _): [split]
        case .tab(let tab, _, _): Array(tab.splits.values)
        case .window(let window): window.tabs.flatMap { $0.splits.values }
        }
        for split in splits {
            if case .terminal(let session) = split.content { await session.close() }
        }
    }

    /// Saves where everything is and ends the shells closed a moment ago, since nothing can bring them back, or
    /// every shell when the person asked.
    func quit() async {
        isQuitting = true
        save()
        if endsShells { return Server.end() }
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
        openPage(url, in: window)
        return true
    }

    /// Opens a page in a tab after the selected one, taking its tint.
    func openPage(_ url: URL, in window: Window) {
        let tab = Tab(page(url))
        tab.inherited = window.selectedTab.tint
        window.insert(tab)
        save()
    }

    /// Opens a page or a terminal in a split beside the focused one.
    func openSplit(_ split: Split, in window: Window) {
        let tab = window.selectedTab
        tab.insert(split, beside: tab.focus, on: .horizontal)
        save()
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
            /// Each terminal's step from the Settings size, for those that have one.
            var fontSizeOffsets: [UUID: Double]?
            var pinned: Bool?
            var color: Tint?
            var inherited: Tint?
        }
        var windows: [Window]
        /// The window that was in front.
        var front: UUID?
    }

    func save() {
        let saved = Saved(windows: windows.map { window in
            Saved.Window(id: window.id, tabs: window.tabs.map { tab in
                var pages: [UUID: URL] = [:], folders: [UUID: URL] = [:], offsets: [UUID: Double] = [:]
                for split in tab.splits.values {
                    switch split.content {
                    case .page(let page): pages[split.id] = page.url
                    case .terminal: folders[split.id] = split.folder
                    }
                    if split.fontSizeOffset != 0 { offsets[split.id] = split.fontSizeOffset }
                }
                return Saved.Tab(id: tab.id, tree: tab.tree, focus: tab.focus, pages: pages, folders: folders,
                                 fontSizeOffsets: offsets.isEmpty ? nil : offsets, pinned: tab.isPinned ? true : nil,
                                 color: tab.color, inherited: tab.inherited)
            }, selection: window.selection)
        }, front: mainWindow?.id)
        do {
            try JSONEncoder().encode(saved).write(to: Self.file, options: .atomic)
        } catch {
            print("Thrush couldn't save its windows: \(error)")
        }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Self.file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        windows = saved.windows.compactMap { window in
            let tabs = window.tabs.map { saved in
                let tab = Tab(id: saved.id, tree: saved.tree, splits: saved.tree.splits.map { id in
                    guard let url = saved.pages[id] else {
                        let split = terminal(id: id, in: saved.folders[id])
                        split.fontSizeOffset = saved.fontSizeOffsets?[id] ?? 0
                        return split
                    }
                    return page(id: id, url)
                }, focus: saved.focus)
                tab.isPinned = saved.pinned ?? false
                tab.color = saved.color
                tab.inherited = saved.inherited
                return tab
            }
            return tabs.isEmpty ? nil : Window(id: window.id, tabs: tabs, selection: window.selection)
        }
        mainWindow = windows.first { $0.id == saved.front }
    }
}
