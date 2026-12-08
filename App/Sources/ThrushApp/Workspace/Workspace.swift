import AppKit
import Network
import Observation
import Thrush

/// One of a tab's splits: a terminal or a web page.
@MainActor @Observable package final class Split: Identifiable {
    package enum Content {
        /// A terminal on the app's server, whose ID there is the split's.
        case terminal(TerminalClient)
        case page(Page)
    }

    /// What happened in a split while it wasn't in front of a person, which its tab shows until it is. A mark that says
    /// more replaces one that says less.
    package enum Mark: Comparable {
        /// A command that ran for 10 s or more ended without failing.
        case finished
        /// The program rang the bell or posted a notification.
        case bell
        /// A command failed.
        case failed
    }

    package let id: UUID
    package let content: Content
    /// How far a terminal is zoomed, in points its font size steps from the Settings size with ⌘+ and ⌘−, so a change
    /// in Settings still moves it.
    var zoom = 0.0
    var mark: Mark?
    /// Whether a person sees the split: its tab is selected, no maximized split covers it, its window is key and Thrush is
    /// the active app. The view that shows it keeps it current. As the split comes in front, its mark goes, and so do
    /// its notifications.
    @ObservationIgnored var isInFront = false {
        didSet { if isInFront, !oldValue { clearMark() } }
    }
    /// Whether the split closed, as a person closed it or its program ended. Until ⇧⌘T brings it back, it asks for no
    /// attention, and its mark and notifications are gone.
    @ObservationIgnored var isClosed = false {
        didSet { if isClosed, !oldValue { clearMark() } }
    }
    /// The command running in the split: when it started, and the title the split had as it ran.
    @ObservationIgnored var command: (start: ContinuousClock.Instant, title: String)?
    /// The folder a terminal opened in, or nil for the home folder. It stands for the folder the terminal is in until
    /// its shell reports one, so a new terminal is named for its folder from its first frame.
    private let openedIn: URL?

    init(id: UUID, content: Content, in folder: URL? = nil) {
        self.id = id
        self.content = content
        openedIn = folder
        if case .terminal = content { keepCommandTitle() }
    }

    private func clearMark() {
        mark = nil
        Notifications.shared.remove(from: self)
    }

    /// Keeps the title a running command gives its split. The title a read sets changes before the read's commands are
    /// heard, so the title is kept only once its read is done, and a command that ends keeps the title it ran under
    /// rather than the one the shell sets as it ends.
    private func keepCommandTitle() {
        withObservationTracking { _ = title } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.command != nil { self.command?.title = self.title }
                self.keepCommandTitle()
            }
        }
    }

    /// What the tab strip and window title show for the split.
    var title: String {
        switch content {
        case .terminal(let client):
            return Self.title(client.title, program: client.program, folder: folder)
        case .page(let page):
            // A page that didn't load keeps the title of the one before it, which isn't what it shows.
            if page.problem == nil, !page.title.isEmpty { return page.title }
            return page.address.host() ?? "Page"
        }
    }

    /// A terminal's title: the one its program set, or else the running program, or else the folder at the shell's
    /// prompt. The home folder is `~`, as the shell spells it.
    static func title(_ title: String, program: String?, folder: URL?) -> String {
        if !title.isEmpty { return title }
        if let program { return program }
        guard let folder = folder?.standardizedFileURL, folder.pathComponents != home else { return "~" }
        return folder.lastPathComponent
    }

    private static let home = URL.homeDirectory.standardizedFileURL.pathComponents

    /// The folder a terminal is in, so a tab opened from it starts there too.
    var folder: URL? {
        guard case .terminal(let client) = content else { return nil }
        guard let url = client.workingDirectory, url.isFileURL else { return openedIn }
        return URL(filePath: url.path(percentEncoded: false), directoryHint: .isDirectory)
    }

    /// The program a terminal is running, such as vim, or nil at its prompt and for a page.
    var program: String? {
        guard case .terminal(let client) = content else { return nil }
        return client.program
    }

    /// Whether a terminal's program has ended, however it ended.
    var hasEnded: Bool {
        guard case .terminal(let client) = content else { return false }
        return client.status == .closed
    }
}

/// A window's tab: one split, or several arranged by a tree.
@MainActor @Observable package final class Tab: Identifiable {
    package let id: UUID
    package private(set) var tree: SplitTree
    package private(set) var splits: [UUID: Split]
    /// The split that takes keys.
    var focus: UUID
    /// The title a person gave the tab, or nil for the focused split's.
    var title: String?
    /// The hue a person chose from the tab's menu, or nil for its project's. A page takes the one of the tab that
    /// opened it, since it has no project of its own.
    var color: Tint?
    /// Whether the tab sits with the pinned tabs at the start of the strip, as an icon.
    package var isPinned = false
    /// Whether the focused split fills the tab, covering the others.
    package var isMaximized = false
    /// Whether a person is dragging the tab's dividers, which the splits follow at once rather than settling.
    @ObservationIgnored package var isResizing = false
    /// When the tab last came in front, which orders the palette's tabs.
    @ObservationIgnored var lastShown = Date.distantPast

    init(id: UUID = UUID(), tree: SplitTree, splits: [Split], focus: UUID) {
        self.id = id
        self.tree = tree
        self.splits = Dictionary(uniqueKeysWithValues: splits.map { ($0.id, $0) })
        self.focus = tree.contains(focus) ? focus : tree.splits[0]
    }

    convenience init(_ split: Split) {
        self.init(id: UUID(), tree: SplitTree(split.id), splits: [split], focus: split.id)
    }

    package var focused: Split { splits[focus]! }
    /// What the strip, the window and the palette call the tab: the title a person gave it, which no program's title
    /// overrides, or else its focused split's.
    var shownTitle: String { title ?? focused.title }

    /// The tab's hue as the strip draws it: its own, or its project's.
    var shownColor: Tint? {
        if let color { return color }
        for split in [focused] + orderedSplits {
            if let tint = Tint.project(of: split.folder) { return tint }
        }
        return nil
    }

    /// Every split in reading order.
    var orderedSplits: [Split] { tree.splits.compactMap { splits[$0] } }

    /// Whether a page is in the tab and no maximized split covers it.
    func shows(_ page: Page) -> Bool {
        isMaximized ? focused.page === page : splits.values.contains { $0.page === page }
    }

    /// What happened in the tab while nobody was looking: the mark of its split that says the most.
    var mark: Split.Mark? { splits.values.compactMap(\.mark).max() }

    /// Whether a page in the tab plays sound a person hears.
    var isPlayingSound: Bool { pages.contains { $0.isPlayingSound && !$0.isMuted } }
    /// Whether a page in the tab is muted.
    var isMuted: Bool { pages.contains(where: \.isMuted) }
    /// Whether the tab offers Mute Tab, while a page in it plays sound or none is muted, rather than Unmute Tab.
    var offersMute: Bool { isPlayingSound || !isMuted }
    /// What VoiceOver hears of the tab's sound, while it shows a sound mark.
    var soundState: String { offersMute ? "Playing sound" : "Muted" }

    /// Mutes or unmutes every page in the tab.
    func mute(_ muted: Bool) {
        for page in pages { page.isMuted = muted }
    }

    private var pages: [Page] { splits.values.compactMap(\.page) }

    /// Whether a program in the tab wrote while nobody could see it.
    var hasUnseenOutput: Bool {
        splits.values.contains { split in
            guard case .terminal(let client) = split.content else { return false }
            return client.hasUnseenOutput
        }
    }

    func insert(_ split: Split, beside target: UUID, on axis: SplitTree.Axis, after: Bool = true) {
        splits[split.id] = split
        tree.insert(split.id, beside: target, on: axis, after: after)
        focus = split.id
        isMaximized = false
    }

    /// Takes a split out of the tab and focuses the one that takes its space. The last split stays.
    func remove(_ id: UUID) -> Split? {
        guard let neighbor = tree.neighbor(takingSpaceOf: id), let split = splits[id] else { return nil }
        tree.remove(id)
        splits[id] = nil
        if focus == id { focus = neighbor.split }
        isMaximized = false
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
        isMaximized = false
        return true
    }

    /// Moves a split onto another's edge, where it takes half that split's space, and focuses it.
    package func move(_ id: UUID, onto target: UUID, at edge: SplitTree.Direction) {
        tree.move(id, onto: target, at: edge)
        focus = id
        isMaximized = false
    }

    /// Takes another tab's splits onto a split's edge, where they take half its space arranged as they were there,
    /// and focuses the one that was focused there.
    func take(_ other: Tab, onto target: UUID, at edge: SplitTree.Direction) {
        var tree = tree
        tree.move(other.tree, onto: target, at: edge)
        guard tree != self.tree else { return }
        splits.merge(other.splits) { $1 }
        self.tree = tree
        focus = other.focus
        isMaximized = false
    }

    /// Moves dividers from where a drag found them, each by the drag along its own axis.
    package func resize(_ dividers: [SplitTree.Divider], from start: SplitTree, by translation: CGSize, in bounds: CGRect,
                spacing: CGFloat, minimum: (SplitTree.Axis) -> CGFloat, covered: CGFloat, snap: CGFloat) {
        var tree = start
        tree.move(dividers, by: translation, in: bounds, spacing: spacing, minimum: minimum, covered: covered,
                  snap: snap)
        if tree != self.tree { self.tree = tree }
    }

    package func even(_ divider: SplitTree.Divider) {
        tree.even(divider)
    }
}

/// A window of tabs.
@MainActor @Observable package final class Window: Identifiable {
    package let id: UUID
    package var tabs: [Tab]
    package var selection: UUID {
        didSet {
            selectedTab.lastShown = .now
            if selection != oldValue { isLocating = false }
        }
    }
    /// Whether the location field is open at the strip's trailing end. It belongs to the selected tab, so choosing
    /// another closes it.
    var isLocating = false {
        didSet { if !isLocating { isEditingAddress = false } }
    }
    /// Whether the open field edits the selected page's address, as a click on the address opens it, rather than
    /// opening a new tab as Open Location does.
    var isEditingAddress = false
    /// The tab whose title is a field in the strip while a person renames it.
    var renaming: UUID?

    init(id: UUID = UUID(), tabs: [Tab], selection: UUID? = nil) {
        self.id = id
        self.tabs = tabs
        self.selection = selection.flatMap { id in tabs.first { $0.id == id }?.id } ?? tabs[0].id
    }

    package var selectedTab: Tab { tabs.first { $0.id == selection } ?? tabs[0] }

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

/// Every window and the one in front, the quick terminal's split, the tabs and splits closed a moment ago, the favorite
/// and recent pages and folders, and the server the terminals run on.
@MainActor @Observable package final class Workspace {
    package static let shared = Workspace(server: Server.url())

    /// How long a closed terminal keeps running, so ⇧⌘T brings it back live.
    static let closedTerminalLifetime = Duration.seconds(30)

    /// Where the windows, tabs and splits are saved for the next launch.
    static let file = ThrushApp.folder.appending(path: "Workspace.json")

    /// Where terminals attach, with the server's secret.
    let server: URL
    /// Where this workspace saves, which is the app's file except in tests.
    private let file: URL
    /// Writes each save, in the order they're made, so a slow disk never holds the main thread.
    @ObservationIgnored private let writer = DispatchQueue(label: "Workspace.json", qos: .utility)
    package private(set) var windows: [Window] = []
    /// The pages and folders kept as favorites, in the order they were kept.
    private(set) var favorites: [Location] = []
    /// The last pages and folders opened in any window, the latest first.
    private(set) var recents: [Location] = []
    /// The window in front, which the menus act on.
    package var front: Window? {
        didSet { front?.selectedTab.lastShown = .now }
    }
    /// The quick terminal's split, from its first summon until its program ends.
    var quick: Split?
    @ObservationIgnored private var controllers: [UUID: WindowController] = [:]
    private var closed: [Closed] = []
    /// Set as the app quits, when windows close without closing their terminals.
    private(set) var isQuitting = false
    /// Whether quitting closes every terminal too, as Quit and Close All Terminals does.
    var closesTerminals = false

    private struct Closed {
        enum Item {
            /// A split, with its tab's tree before it closed.
            case split(Split, tab: UUID, tree: SplitTree)
            case tab(Tab, window: UUID, index: Int)
            case window(Window)
        }
        let id = UUID()
        let item: Item

        @MainActor var splits: [Split] {
            switch item {
            case .split(let split, _, _): [split]
            case .tab(let tab, _, _): Array(tab.splits.values)
            case .window(let window): window.tabs.flatMap { $0.splits.values }
            }
        }
    }

    init(server: URL, file: URL = Workspace.file) {
        self.server = server
        self.file = file
        restore()
    }

    func window(_ id: UUID) -> Window? { windows.first { $0.id == id } }

    // MARK: Splits

    /// A new terminal, started in `folder` when there is one, that types `command` at its shell's first prompt. Its
    /// shell is the one Settings names as it's made, which the server starts only for a shell it doesn't already run.
    func terminal(id: UUID = UUID(), in folder: URL? = nil, command: String? = nil) -> Split {
        var url = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        if let folder {
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "directory", value: folder.path(percentEncoded: false))]
        }
        if let shell = TerminalSettings.namedShell {
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "shell", value: shell)]
        }
        let client = TerminalClient(url: url.url!, id: id.uuidString, command: command)
        let split = Split(id: id, content: .terminal(client), in: folder)
        Notifications.shared.listen(to: split)
        return split
    }

    /// The tab a split is in, in any window.
    func tab(of split: Split) -> Tab? {
        windows.lazy.flatMap(\.tabs).first { $0.splits[split.id] === split }
    }

    /// The split with an ID, in any window.
    func split(_ id: UUID) -> Split? {
        if quick?.id == id { return quick }
        for window in windows {
            for tab in window.tabs { if let split = tab.splits[id] { return split } }
        }
        return nil
    }

    /// Brings a split in front of a person, as a click on its notification does: its window comes forward with Thrush
    /// active, its tab is selected, a zoom that covers it ends and it takes the keyboard. The quick terminal's sheet
    /// comes down instead.
    func show(_ split: Split) {
        if split === quick { return QuickTerminal.shared.summon() }
        for window in windows {
            guard let tab = window.tabs.first(where: { $0.splits[split.id] === split }) else { continue }
            window.selection = tab.id
            if tab.focus != split.id {
                tab.isMaximized = false
                tab.focus = split.id
            }
            show(window)
            NSApp.activate()
            controller(of: window)?.focus(split.id)
            return
        }
    }

    /// A split at a location: a terminal in a folder, or a page at any other address. With no location it's a
    /// terminal in the home folder.
    func split(id: UUID = UUID(), at location: Location?) -> Split {
        guard let location, !location.isFolder else { return terminal(id: id, in: location?.url) }
        return Split(id: id, content: .page(Page(location.url)))
    }

    // MARK: Windows and tabs

    /// Opens the windows saved at the last quit, with the one that was in front in front again, or a new window.
    func launch() {
        if windows.isEmpty { return newWindow() }
        let front = self.front ?? windows[windows.count - 1]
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
        newWindow(with: Tab(terminal(in: folder)))
    }

    /// Opens a window holding `tab`, which fills `frame` on the screen when there is one.
    private func newWindow(with tab: Tab, frame: CGRect? = nil) {
        let window = Window(tabs: [tab])
        windows.append(window)
        save()
        show(window, frame: frame)
    }

    /// Opens a terminal at the end of the strip in the selected tab's folder, or right after `tab` in its folder, as
    /// its menu's New Tab After does.
    package func newTab(in window: Window, after tab: Tab? = nil) {
        let index = tab.flatMap { tab in window.tabs.firstIndex { $0.id == tab.id } }
        window.insert(Tab(terminal(in: (tab ?? window.selectedTab).focused.folder)),
                      at: index.map { $0 + 1 } ?? window.tabs.count)
        save()
    }

    /// Opens a blank page at the end of the strip with the field open on it, as Safari's New Tab does, so what's typed
    /// loads in its place.
    func newPage(in window: Window) {
        window.insert(Tab(Split(id: UUID(), content: .page(Page(Page.blank)))), at: window.tabs.count)
        (window.isLocating, window.isEditingAddress) = (true, true)
        save()
    }

    /// Opens a terminal in each folder at the end of the window used last, as Finder's New Thrush Tab Here and folders
    /// dropped on the Dock icon do, and brings the window forward with the last one selected. With no window, one
    /// opens. Each folder becomes the latest recent.
    func openTabs(in folders: [URL]) {
        var opened: Set<String> = []
        // Several files from one folder open it once.
        for folder in folders where opened.insert(Location(folder).url.path(percentEncoded: false)).inserted {
            recents = Location.remembering(Location(folder), in: recents)
            let tab = Tab(terminal(in: folder))
            if let window = front ?? windows.last {
                window.insert(tab, at: window.tabs.count)
            } else {
                windows.append(Window(tabs: [tab]))
            }
        }
        save()
        if let window = front ?? windows.last { show(window) }
    }

    /// Pins a tab after the pinned ones, or unpins it to the start of the rest.
    package func pin(_ tab: Tab, in window: Window) {
        let pinned = window.pinnedCount
        tab.isPinned.toggle()
        window.move(tab, to: tab.isPinned ? pinned : pinned - 1)
        save()
    }

    func color(_ tab: Tab, _ color: Tint?) {
        tab.color = color
        save()
    }

    /// Mutes a tab while it offers Mute Tab, and otherwise unmutes it, as its sound button does.
    func toggleMute(_ tab: Tab) {
        tab.mute(tab.offersMute)
        save()
    }

    /// Gives a tab a title, or with nothing but spaces gives it back its focused split's.
    func rename(_ tab: Tab, _ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.title = title.isEmpty ? nil : title
        save()
    }

    /// Moves a tab out to a window of its own, which fills `frame` on the screen or opens a step down and across from
    /// this one.
    func moveToNewWindow(_ tab: Tab, from window: Window, frame: CGRect? = nil) {
        guard window.tabs.count > 1, window.remove(tab) != nil else { return }
        newWindow(with: tab, frame: frame)
    }

    /// Moves a tab into another window's strip at `index` and selects it there. A window whose last tab leaves closes,
    /// with nothing for ⇧⌘T to bring back.
    func move(_ tab: Tab, from source: Window, to target: Window, at index: Int) {
        remove(tab, from: source)
        target.insert(tab, at: index)
        save()
    }

    /// Moves a tab's splits onto the edge of a split in another tab, where they take half its space arranged as they
    /// were, as dropping the tab there does. A window whose last tab leaves closes, with nothing for ⇧⌘T to bring back.
    func move(_ tab: Tab, from source: Window, onto split: UUID, at edge: SplitTree.Direction, in target: Tab) {
        guard tab !== target, target.tree.contains(split) else { return }
        remove(tab, from: source)
        target.take(tab, onto: split, at: edge)
        save()
    }

    /// Moves a split onto the edge of a split in its own tab or another, as dropping it there by its handle does.
    func move(_ id: UUID, from tab: Tab, onto split: UUID, at edge: SplitTree.Direction, in target: Tab) {
        guard target.tree.contains(split) else { return }
        if tab === target {
            tab.move(id, onto: split, at: edge)
        } else if let moved = tab.remove(id) {
            target.take(Tab(moved), onto: split, at: edge)
        }
        save()
    }

    /// Moves every other window's tabs to the end of this one and closes those windows, as Merge All Windows does.
    /// The window keeps showing the tab it showed.
    func mergeAllWindows(into window: Window) {
        let selection = window.selection
        for other in windows where other !== window {
            for tab in other.tabs {
                remove(tab, from: other)
                window.insert(tab, at: window.tabs.count)
            }
        }
        window.selection = selection
        save()
    }

    /// Takes a tab out of its window, or closes the window with its last tab, with nothing for ⇧⌘T to bring back. A
    /// window always has a tab, since it shows the selected one until it's gone.
    private func remove(_ tab: Tab, from window: Window) {
        if window.tabs.count > 1 {
            _ = window.remove(tab)
        } else {
            closeWindow(window, keepsTerminals: false)
        }
    }

    /// Moves a split out of its tab into a tab of its own at `index`, as dropping it in the strip does, and selects it.
    func moveToNewTab(_ id: UUID, from tab: Tab, in window: Window, at index: Int) {
        guard let split = tab.remove(id) else { return }
        window.insert(Self.tab(holding: split, from: tab), at: index)
        save()
    }

    /// Moves a split out of its tab into a window of its own that fills `frame` on the screen, as dropping it off
    /// every window does.
    func moveToNewWindow(_ id: UUID, from tab: Tab, frame: CGRect) {
        guard let split = tab.remove(id) else { return }
        newWindow(with: Self.tab(holding: split, from: tab), frame: frame)
    }

    /// A tab for a split that leaves another, where a page keeps the hue it had, since it has no project of its own.
    private static func tab(holding split: Split, from tab: Tab) -> Tab {
        let new = Tab(split)
        if case .page = split.content { new.color = tab.shownColor }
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

    /// Closes a terminal whose program ended, with its tab when it's the tab's last split, and its window with the
    /// window's last tab. Nothing is left for ⇧⌘T to bring back. Terminals that end as the app quits stay saved.
    func close(ended split: Split, in window: Window) {
        guard !isQuitting, let tab = window.tabs.first(where: { $0.splits[split.id] != nil }) else { return }
        split.isClosed = true
        if tab.remove(split.id) == nil { remove(tab, from: window) }
        save()
    }

    /// Splits the focused split with a terminal in its folder, at its font size.
    package func split(_ window: Window, on axis: SplitTree.Axis) {
        let focused = window.selectedTab.focused
        let new = terminal(in: focused.folder)
        new.zoom = focused.zoom
        open(new, in: window, inSplit: true, on: axis)
    }

    /// Closes the focused split, or its tab when it's the tab's only one, or the window with its last tab.
    package func close(in window: Window) {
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

    /// Forgets a window a person closed, keeping its terminals for a moment so ⇧⌘T can bring it back. Quitting closes
    /// windows too, and leaves them as they are for the next launch.
    func closeWindow(_ window: Window, keepsTerminals: Bool = true) {
        guard !isQuitting, let index = windows.firstIndex(where: { $0.id == window.id }) else { return }
        windows.remove(at: index)
        if front === window { front = nil }
        if keepsTerminals { bury(.window(window)) }
        save()
        controllers.removeValue(forKey: window.id)?.close()
    }

    package func controller(of window: Window) -> WindowController? { controllers[window.id] }

    /// Forgets a window a person closed with its close button, which AppKit is closing already.
    func windowWillClose(_ window: Window) {
        controllers[window.id] = nil
        closeWindow(window)
    }

    /// Brings back the last split, tab or window closed.
    package func reopen(in current: Window?) {
        guard let last = closed.popLast() else { return }
        for split in last.splits { split.isClosed = false }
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
        for split in entry.splits { split.isClosed = true }
        closed.append(entry)
        Task { [weak self] in
            try? await Task.sleep(for: Self.closedTerminalLifetime)
            await self?.expire(entry.id)
        }
    }

    private func expire(_ id: UUID) async {
        guard let index = closed.firstIndex(where: { $0.id == id }) else { return }
        let entry = closed.remove(at: index)
        if case .window(let window) = entry.item { NSWindow.removeFrame(usingName: WindowController.frameName(window.id)) }
        await Self.closeTerminals(of: entry)
    }

    private static func closeTerminals(of entry: Closed) async {
        for split in entry.splits {
            if case .terminal(let client) = split.content { await client.close() }
        }
    }

    /// Saves where everything is and closes the terminals closed a moment ago, since nothing can bring them back, or
    /// every terminal when the person asked.
    func quit() async {
        isQuitting = true
        save()
        if closesTerminals {
            Server.end()
        } else {
            let entries = closed
            closed = []
            await withTaskGroup { group in
                for entry in entries { group.addTask { await Self.closeTerminals(of: entry) } }
            }
        }
        await saved()
    }

    // MARK: Favorites and recents

    /// The five pages and folders opened last that aren't favorites, which New Tab's list and the Dock's menu list.
    var lastOpened: [Location] { Array(Location.list(for: "", favorites: favorites, recents: recents).dropFirst(favorites.count)) }

    func isFavorite(_ url: URL) -> Bool { favorites.contains { $0.url == Location(url).url } }

    /// Keeps a page or folder as a favorite, or lets it go.
    func toggleFavorite(_ location: Location) {
        if isFavorite(location.url) {
            favorites.removeAll { $0.url == location.url }
        } else {
            var location = location
            location.title = location.title ?? recents.first { $0.url == location.url }?.title
            favorites.append(location)
        }
        save()
    }

    /// Names a page's row after the title it shows at that address.
    func retitle(_ url: URL, _ title: String) {
        let url = Location(url).url
        let stale = { (location: Location) in location.url == url && location.title != title && !title.isEmpty }
        guard favorites.contains(where: stale) || recents.contains(where: stale) else { return }
        for index in favorites.indices where stale(favorites[index]) { favorites[index].title = title }
        for index in recents.indices where stale(recents[index]) { recents[index].title = title }
        save()
    }

    func clearRecents() {
        recents = []
        save()
    }

    /// Forgets a recent page or folder, so the next one takes its place in the lists.
    func forget(_ location: Location) {
        recents.removeAll { $0.url == location.url }
        save()
    }

    /// Opens a location, wherever it comes from: a terminal for a folder and a page for anything else, in a tab beside
    /// the selected one or a split beside the focused one, or a page in the focused page's place. With no window it
    /// opens in a window of its own. It becomes the latest recent.
    func open(_ location: Location, in window: Window?, inSplit: Bool = false, inPlace: Bool = false) {
        recents = Location.remembering(location, in: recents)
        guard let window else {
            let window = Window(tabs: [Tab(split(at: location))])
            windows.append(window)
            save()
            return show(window)
        }
        if !inSplit, inPlace, !location.isFolder, case .page(let page) = window.selectedTab.focused.content {
            page.load(location.url)
            save()
        } else {
            open(split(at: location), in: window, inSplit: inSplit)
        }
    }

    /// Opens a new split in a tab beside the selected one, or beside the focused split on `axis`.
    func open(_ split: Split, in window: Window, inSplit: Bool, on axis: SplitTree.Axis = .horizontal) {
        let tab = window.selectedTab
        if inSplit {
            tab.insert(split, beside: tab.focus, on: axis)
        } else {
            let new = Tab(split)
            if case .page = split.content { new.color = tab.shownColor }
            window.insert(new)
        }
        save()
    }

    /// Opens a page another page opened as a window, in a tab right after the opener's, as Safari does.
    func open(_ page: Page, besideTabOf opener: Page) {
        for window in windows {
            guard let index = window.tabs.firstIndex(where: { $0.splits.values.contains { $0.page === opener } }) else { continue }
            let tab = Tab(Split(id: UUID(), content: .page(page)))
            tab.color = window.tabs[index].shownColor
            window.insert(tab, at: index + 1)
            return save()
        }
    }

    /// Whether a page is in the tab its window shows, and no maximized split covers it.
    func shows(_ page: Page) -> Bool {
        windows.contains { $0.selectedTab.shows(page) }
    }

    /// Closes the split a page is in, as its own script closing its window does.
    func close(_ page: Page) {
        for window in windows {
            if let split = window.tabs.lazy.flatMap({ $0.splits.values }).first(where: { $0.page === page }) {
                return close(ended: split, in: window)
            }
        }
    }

    // MARK: Links

    /// Opens a web link a terminal printed in a web tab beside the current one, unless it goes to the default browser.
    /// Returns false for the system to open it, as it does every other kind of link.
    func open(_ url: URL, from window: Window, inBrowser: Bool) -> Bool {
        guard !inBrowser, ["http", "https"].contains(url.scheme?.lowercased()) else { return false }
        open(Location(url), in: window)
        return true
    }

    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(host) || host.hasSuffix(".localhost")
    }

    /// Whether a server on this Mac takes a connection at a local address, as it does once it's up. It only connects,
    /// so a dev server doesn't build a page to answer it. A server on this Mac answers at once, so one that takes a
    /// second isn't up.
    static func answers(_ address: URL) async -> Bool {
        guard var host = address.host(percentEncoded: false)?.lowercased() else { return false }
        // A browser reads a name under localhost as this Mac, which the system's resolver doesn't.
        if host.hasSuffix(".localhost") { host = "localhost" }
        let number = address.port ?? (address.scheme?.lowercased() == "https" ? 443 : 80)
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: number)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let states = AsyncStream<Bool> { answer in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: answer.yield(true)
                // A refused connection waits for the network to change, which on this Mac it won't.
                case .waiting, .failed, .cancelled: answer.yield(false)
                default: return
                }
                answer.finish()
            }
        }
        connection.start(queue: .global(qos: .utility))
        let timeout = Task {
            try? await Task.sleep(for: .seconds(1))
            connection.cancel()
        }
        defer {
            timeout.cancel()
            connection.cancel()
        }
        for await answered in states { return answered }
        return false
    }

    // MARK: Saving

    struct Saved: Codable {
        struct Window: Codable {
            var id: UUID
            var tabs: [Tab]
            var selection: UUID
        }
        struct Tab: Codable {
            var id: UUID
            var title: String?
            var color: Tint?
            var pinned: Bool?
            var focus: UUID
            var tree: SplitTree
            var splits: [Split]
        }
        /// Where a split is, a terminal's folder or a page's address, its zoom if it has one, and whether a page is
        /// muted. A terminal's folder only matters when its shell is gone, as after the Mac restarts.
        struct Split: Codable {
            var id: UUID
            var location: URL?
            var zoom: Double?
            var muted: Bool?
        }
        var windows: [Window]
        /// The window that was in front.
        var front: UUID?
        var favorites: [Location]?
        var recents: [Location]?
        var quick: Split?
    }

    /// Saves the workspace for the next launch. It's encoded here, where it can't change underneath, and written on
    /// the writer's queue.
    func save() {
        func saved(_ split: Split) -> Saved.Split {
            Saved.Split(id: split.id, location: split.location?.url,
                        zoom: split.zoom == 0 ? nil : split.zoom, muted: split.page?.isMuted == true ? true : nil)
        }
        let saved = Saved(windows: windows.map { window in
            Saved.Window(id: window.id, tabs: window.tabs.map { tab in
                Saved.Tab(id: tab.id, title: tab.title, color: tab.color, pinned: tab.isPinned ? true : nil,
                          focus: tab.focus, tree: tab.tree, splits: tab.orderedSplits.map(saved))
            }, selection: window.selection)
        }, front: front?.id, favorites: favorites, recents: recents, quick: quick.map(saved))
        let file = file
        // The file reads as it's laid out and in the same order every time, for a person who opens it.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(saved)
            writer.async {
                do { try data.write(to: file, options: .atomic) } catch { print("Thrush couldn't save its windows: \(error)") }
            }
        } catch {
            print("Thrush couldn't save its windows: \(error)")
        }
    }

    /// Waits until every save made so far is written.
    func saved() async {
        await withCheckedContinuation { continuation in writer.async { continuation.resume() } }
    }

    private func restore() {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        windows = saved.windows.compactMap { window in
            let tabs = window.tabs.map { saved in
                let tab = Tab(id: saved.id, tree: saved.tree, splits: saved.tree.splits.map { id in
                    let savedSplit = saved.splits.first { $0.id == id }
                    let split = split(id: id, at: savedSplit?.location.map { Location($0) })
                    split.zoom = savedSplit?.zoom ?? 0
                    if savedSplit?.muted == true { split.page?.isMuted = true }
                    return split
                }, focus: saved.focus)
                tab.isPinned = saved.pinned ?? false
                tab.title = saved.title
                tab.color = saved.color
                return tab
            }
            return tabs.isEmpty ? nil : Window(id: window.id, tabs: tabs, selection: window.selection)
        }
        front = windows.first { $0.id == saved.front }
        favorites = saved.favorites ?? []
        recents = saved.recents ?? []
        quick = saved.quick.map { saved in
            let split = terminal(id: saved.id, in: saved.location)
            split.zoom = saved.zoom ?? 0
            return split
        }
    }
}
