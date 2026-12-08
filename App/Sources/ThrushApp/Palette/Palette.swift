import AppKit
import Observation

/// The command palette ⇧⌘P opens over a window. It runs any of the menu bar's commands, goes to any open tab and opens
/// a favorite or recent folder, and the theme gallery lists its themes in it.
///
/// It lists rows under headers for what's typed. ↑ and ↓ move the selection, Return runs the selected row, and Esc,
/// ⇧⌘P or a click outside closes it. Before a row runs, the keyboard goes back to where it was, so a command such as
/// Copy acts on the split the palette opened over.
@MainActor @Observable package final class Palette {
    /// The menu command that opens and closes the palette, which it leaves out of its own list.
    static let command = "Command Palette"
    static let width: CGFloat = 600
    /// How far the panel's top sits below the window's.
    static let top: CGFloat = 96
    static let fieldHeight: CGFloat = 48
    static let rowHeight: CGFloat = 32
    static let headerHeight: CGFloat = 28
    /// How far the list sits inside the panel.
    static let inset: CGFloat = 6
    /// The rows the list shows before it scrolls.
    static let visibleRows = 9

    /// One thing the palette offers: a command, a tab, a folder, a setting, or one of a setting's choices, such as a
    /// theme.
    struct Row: Identifiable {
        enum Icon {
            case symbol(String)
            case image(NSImage)
            /// A tab's icon, as the strip shows it.
            case tab(Tab)
            /// A theme's swatch, with its hues trailing the row in place of a detail.
            case theme(Theme)
        }

        let id: String
        var icon: Icon?
        let title: String
        /// What trails the title in the secondary label color, such as a command's shortcut or a folder's path.
        var detail: String?
        /// Whether the row is a toggle that's on, which shows the menu's checkmark in place of its detail.
        var isOn = false
        /// The setting the row is, which draws its value, and acts with the palette open.
        var setting: Setting?
        /// The font family the row is, which draws in its own face with a sample, or empty for SF Mono.
        var family: String?
        /// Runs the row, as ⌥Return or an ⌥-click does when `option` is true.
        let perform: @MainActor (_ option: Bool) -> Void
        /// The letters of the title that what's typed matched, by their offsets, which draw bold.
        var matched: [Int] = []
    }

    /// Rows under a header, or under none in a list of one kind, as the gallery is.
    struct Section: Identifiable {
        let title: String?
        let rows: [Row]
        var id: String { title ?? "" }
    }

    /// What the palette lists: its sections for what's typed, what follows the selection as it moves, and what puts
    /// things back when the palette closes without running a row. A list of choices, such as the themes, has the one
    /// in use, which it starts on and marks with a checkmark.
    struct List {
        var placeholder = "Actions, tabs and folders"
        let sections: @MainActor (_ typed: String) -> [Section]
        var chosen: Row.ID?
        var preview: (@MainActor (Row) -> Void)?
        var cancel: (@MainActor () -> Void)?
    }

    private unowned let controller: WindowController
    /// What the palette lists while it's open.
    private(set) var list: List?
    /// What's typed in the field, which narrows the list as it changes.
    var typed = "" {
        didSet { if typed != oldValue { refresh(selecting: nil) } }
    }
    private(set) var sections: [Section] = []
    private(set) var selection: Row.ID?
    /// How far the panel has come in, from 0 to 1.
    private(set) var appearance = SpringValue(0)
    /// What had the keyboard before the palette took it, which has it back when the palette closes.
    @ObservationIgnored private weak var keyboard: NSResponder?
    /// The field, so a palette that opens again before it has faded out takes the keyboard again.
    @ObservationIgnored weak var field: NSTextField?
    /// The view the palette draws in.
    @ObservationIgnored weak var host: NSView?
    @ObservationIgnored private var clock: FrameClock!

    init(controller: WindowController) {
        self.controller = controller
        clock = FrameClock { [weak self] seconds in self?.step(seconds) ?? false }
    }

    /// Follows the display the window is on, until the window closes.
    func attach(to view: NSView?) {
        clock.attach(to: view)
    }

    /// Makes the panel ahead of time, out of sight, then lays out the rows it opens on there once, so the first ⇧⌘P
    /// finds SwiftUI's views, the fonts and the icons ready and only shows it. Each step takes a few frames' work, so
    /// it waits until the app has been quiet for a second, the first counting from when the window's terminal first
    /// takes the keyboard, once the window has settled.
    func prepare() {
        guard !isReady, !isPreparing else { return }
        isPreparing = true
        Self.whenQuiet(since: ProcessInfo.processInfo.systemUptime) { [weak self] in
            guard let self, !isReady else { return }
            isReady = true
            Self.whenQuiet { [weak self] in self?.layOutRows() }
        }
    }

    /// Lays out the rows the palette opens on, out of sight, then lets them go once they've been drawn, so the panel
    /// holds no tab that might close.
    private func layOutRows() {
        guard !isShown else { return }
        sections = Self.workspace(for: controller.model).sections("")
        Self.after(0.3) { [weak self] in
            if self?.isShown == false { self?.sections = [] }
        }
    }

    /// Runs an action once the app has gone a second since a time with no key, click or scroll and no frame of a
    /// motion, so its work lands on no one's typing or motion. It looks a moment from now at the soonest, so what the
    /// last step changed has been drawn, and again whenever something has happened since.
    private static func whenQuiet(since start: TimeInterval = 0, _ action: @escaping @MainActor () -> Void) {
        func wait() -> TimeInterval {
            max(start, WindowController.lastInput, FrameClock.lastFrame) + 1 - ProcessInfo.processInfo.systemUptime
        }
        after(max(wait(), 0.3)) { wait() > 0 ? whenQuiet(since: start, action) : action() }
    }

    /// Runs an action after a time in the run loop's default mode, which a drag holds off.
    private static func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(action) },
                         forMode: .default)
    }

    package var isOpen: Bool { list != nil }
    /// Whether the panel has been made, which happens once the window has settled, or as the palette first opens.
    private(set) var isReady = false
    @ObservationIgnored private var isPreparing = false
    /// Whether the field has the keyboard. Keys typed before it does wait for it.
    package var hasKeyboard: Bool { field?.currentEditor() != nil }
    /// Whether the panel shows, which it does while it fades out too.
    var isShown: Bool { isOpen || appearance.value > 0 }
    var rows: [Row] { sections.flatMap(\.rows) }

    // MARK: Opening and closing

    /// Opens the palette on the workspace's tabs, the menu bar's commands and the folders, or closes it.
    package func toggle() {
        if isOpen { return cancel() }
        // The menus say what they can do for the split, so the keyboard comes back to it from the location field
        // first.
        leaveLocationField()
        show(Self.workspace(for: controller.model))
    }

    /// Opens the palette on a list, in place of what it shows.
    func show(_ list: List) {
        guard let window = controller.window else { return }
        isReady = true
        if !isOpen {
            leaveLocationField()
            keyboard = Self.keeper(of: window.firstResponder)
        }
        controller.cancelFocus()
        // The last list puts back what it changed and goes first, with what was typed for it, so the new list starts
        // on its own row and previews nothing else on the way.
        let outgoing = self.list
        self.list = nil
        outgoing?.cancel?()
        typed = ""
        selection = nil
        self.list = list
        fit()
        refresh(selecting: list.chosen)
        appearance.move(to: 1, on: Motion.fade(0.12))
        clock.start()
        if let field, field.window === window {
            // A field still fading out holds the last text, which would show selected for a moment.
            field.stringValue = ""
            window.makeFirstResponder(field)
        }
    }

    /// Gives the panel's view the window's size. Out of sight it keeps the size it had, so resizing the window lays out
    /// nothing in a closed palette, and it takes the window's size again as the palette shows.
    func fit() {
        guard let host, let bounds = host.superview?.bounds, host.frame != bounds, isShown || host.frame.isEmpty
        else { return }
        host.frame = bounds
    }

    /// Closes the palette, puts back what the list changed, and gives the keyboard back.
    func cancel() {
        guard let list else { return }
        close()
        list.cancel?()
    }

    /// Runs the selected row.
    func act(option: Bool = false) {
        guard let row = selectedRow else { return }
        act(row, option: option)
    }

    /// Closes the palette, gives the keyboard back, then runs a row. A setting acts with the palette open, since the
    /// next may want changing too, and a choice's list takes the palette's place.
    func act(_ row: Row, option: Bool = false) {
        guard isOpen else { return }
        if let setting = row.setting {
            row.perform(option)
            if setting.kind == .toggle { announce(row) }
            return
        }
        close()
        row.perform(option)
    }

    /// Hands the field the keys typed since the palette opened.
    func tookKeyboard() {
        controller.releaseKeys()
    }

    /// Closes the palette once the keyboard has gone elsewhere, such as to the location field. A click on the panel
    /// hands the keyboard to the palette's own view on the way to a row, so the field takes it back instead.
    func keyboardLeft() {
        guard isOpen else { return }
        Task { @MainActor [weak self] in
            guard let self, let list, let window = controller.window, !hasKeyboard else { return }
            let responder = window.firstResponder
            if responder === window || host.map({ (responder as? NSView)?.isDescendant(of: $0) == true }) == true {
                if let field { window.makeFirstResponder(field) }
                return
            }
            keyboard = nil
            self.list = nil
            fadeOut()
            list.cancel?()
        }
    }

    private func close() {
        list = nil
        fadeOut()
        guard let window = controller.window else { return }
        if let view = keyboard as? NSView, view.window === window {
            window.makeFirstResponder(view)
        } else {
            controller.focus(controller.model.selectedTab.focus)
            window.makeFirstResponder(nil)
        }
        keyboard = nil
    }

    private func fadeOut() {
        QuickTerminal.shared.stopRecordingHotkey()
        appearance.move(to: 0, on: Motion.fade(0.1))
        clock.start()
    }

    /// Closes the location field and gives its split the keyboard back now, as the palette takes the field's place.
    private func leaveLocationField() {
        guard controller.model.isLocating else { return }
        controller.model.isLocating = false
        controller.takeKeyboard(controller.model.selectedTab.focus)
    }

    /// What to give the keyboard back to: a text field rather than the editor it borrows while it's editing.
    private static func keeper(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField {
            return field
        }
        return responder
    }

    // MARK: The selection

    /// Moves the selection a number of rows, stopping at either end.
    func move(by offset: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? 0
        select(rows[min(max(index + offset, 0), rows.count - 1)].id)
    }

    /// Lists the rows for what's typed, and selects a row, or the first.
    private func refresh(selecting id: Row.ID?) {
        guard let list else { return }
        sections = list.sections(typed)
        let rows = rows
        select((id.flatMap { id in rows.first { $0.id == id } } ?? rows.first)?.id)
    }

    private func select(_ id: Row.ID?) {
        guard id != selection else { return }
        selection = id
        guard let row = rows.first(where: { $0.id == id }) else { return }
        list?.preview?(row)
        announce(row)
    }

    /// The keyboard stays in the field, so VoiceOver says the row the selection lands on, and a switch's new value.
    private func announce(_ row: Row) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let field else { return }
        let value = row.setting?.value ?? (row.isOn ? "On" : row.detail)
        NSAccessibility.post(element: field, notification: .announcementRequested, userInfo: [
            .announcement: [row.title, value].compactMap { $0 }.joined(separator: ", "),
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    /// The selected row.
    var selectedRow: Row? { rows.first { $0.id == selection } }

    // MARK: Frames

    private func step(_ seconds: Double) -> Bool {
        appearance.step(seconds)
        if !isShown { sections = [] }
        return appearance.isMoving
    }
}

// MARK: - Ranking

extension Palette {
    /// How well what's typed matches a title, and the offsets of the letters it matched, or nil when it doesn't. Its
    /// letters match in order, ignoring case and accents. A match at the title's start ranks 3, at a word's start 2,
    /// letters in order from a word's start 1, as initials are, and anywhere else 0.
    static func match(_ title: String, for typed: String) -> (rank: Int, letters: [Int])? {
        let query = Array(fold(typed))
        guard !query.isEmpty else { return (0, []) }
        let letters = Array(title)
        let folded = letters.map { fold(String($0)).first ?? $0 }
        // A word starts after anything but a letter or a digit, and at a capital after a small letter, as in camelCase.
        func startsWord(_ i: Int) -> Bool {
            i == 0 || !(letters[i - 1].isLetter || letters[i - 1].isNumber)
                || (letters[i].isUppercase && letters[i - 1].isLowercase)
        }
        /// The letters that spell the query in order from `start`, taking each as early as it comes.
        func spelling(from start: Int) -> [Int]? {
            var matched = [start]
            for i in folded.indices.dropFirst(start + 1) where matched.count < query.count {
                if folded[i] == query[matched.count] { matched.append(i) }
            }
            return matched.count == query.count ? matched : nil
        }
        let starts = folded.indices.filter { folded[$0] == query[0] }
        let run = { (start: Int) in Array(start..<start + query.count) }
        if folded.starts(with: query) { return (3, run(0)) }
        if let start = starts.first(where: { startsWord($0) && folded[$0...].starts(with: query) }) {
            return (2, run(start))
        }
        if let letters = starts.lazy.filter(startsWord).compactMap(spelling).first { return (1, letters) }
        return starts.lazy.compactMap(spelling).first.map { (0, $0) }
    }

    /// Each section's rows that match what's typed, the best first and otherwise in the order given, and the sections
    /// in the order of their best rows, so the first row is the best match. With nothing typed everything keeps its
    /// order.
    static func rank(_ sections: [Section], for typed: String) -> [Section] {
        guard !typed.isEmpty else { return sections.filter { !$0.rows.isEmpty } }
        let ranked = sections.compactMap { section -> (section: Section, best: Int)? in
            let rows = section.rows.enumerated()
                .compactMap { index, row -> (row: Row, score: Int, index: Int)? in
                    guard let (rank, letters) = match(row.title, for: typed) else { return nil }
                    var row = row
                    row.matched = letters
                    return (row, rank, index)
                }
                .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
            guard let best = rows.first?.score else { return nil }
            return (Section(title: section.title, rows: rows.map(\.row)), best)
        }
        return ranked.enumerated().sorted { ($0.element.best, -$0.offset) > ($1.element.best, -$1.offset) }
            .map(\.element.section)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

// MARK: - The workspace's list

extension Palette {
    /// The palette's own list over a window: the other tabs in every window, the menu bar's commands and, once
    /// something's typed, the settings and the favorite and recent folders. With nothing typed the tabs come most
    /// recently shown first, so ⇧⌘P and Return go back to the last one, and the commands run from the palette last come
    /// first.
    static func workspace(for window: Window) -> List {
        let workspace = Workspace.shared
        let several = workspace.windows.count > 1
        let tabs = workspace.windows
            .flatMap { owner in owner.tabs.map { (owner: owner, tab: $0) } }
            .filter { $0.tab !== window.selectedTab }
            .enumerated()
            .sorted { ($0.element.tab.lastShown, -$0.offset) > ($1.element.tab.lastShown, -$1.offset) }
            .map { _, entry in
                let (owner, tab) = entry
                // A tab in another window names it as the Window menu does, by its title.
                return Row(id: "tab \(tab.id)", icon: .tab(tab), title: tab.shownTitle,
                           detail: several && owner !== window ? owner.selectedTab.shownTitle : nil) { _ in
                    owner.selection = tab.id
                    if owner !== window { workspace.show(owner) }
                }
            }
        let used = usedCommands
        let commands = commands(in: NSApp.mainMenu)
            .enumerated()
            .sorted { first, second in
                let a = used.firstIndex(of: first.element.title) ?? used.count
                let b = used.firstIndex(of: second.element.title) ?? used.count
                return (a, first.offset) < (b, second.offset)
            }
            .map { row(for: $0.element) }
        var seen = Set<URL>()
        let folders = (workspace.favorites + workspace.recents)
            .filter { $0.isFolder && seen.insert($0.url).inserted }
            .map { location in
                Row(id: "folder \(location.url.path(percentEncoded: false))", icon: .symbol(Symbol.folder),
                    title: location.url.lastPathComponent, detail: location.text) { option in
                    workspace.open(location, in: window, inSplit: option)
                }
            }
        let settings = Setting.allCases.map { setting in
            Row(id: "setting \(setting.title)", icon: .symbol(setting.symbol), title: setting.title,
                setting: setting) { _ in
                let controller = workspace.controller(of: window)
                setting.act(in: controller?.window) { controller?.palette.show($0) }
            }
        }
        return List { typed in
            rank([Section(title: "Tabs", rows: tabs), Section(title: "Actions", rows: commands),
                  Section(title: "Settings", rows: typed.isEmpty ? [] : settings),
                  Section(title: "Folders", rows: typed.isEmpty ? [] : folders)], for: typed)
        }
    }

    // MARK: The menu bar's commands

    /// The menu bar's commands as they stand: each enabled command in each menu, with the app's own menu last. It
    /// leaves out the Help menu, submenus, alternates, the system's list of windows, the commands that show a tab by
    /// its number, since tabs are rows by name, the palette's own command, and a command that's a setting, such as
    /// Theme, which the palette lists as the setting.
    static func commands(in bar: NSMenu?) -> [NSMenuItem] {
        guard let menus = bar?.items.compactMap(\.submenu), !menus.isEmpty else { return [] }
        return (menus.dropFirst() + menus.prefix(1))
            .filter { $0 !== NSApp?.helpMenu }
            .flatMap { menu in
                // Each item is enabled as the menu bar would show it now, for the view that has the keyboard.
                menu.update()
                return menu.items.filter { item in
                    item.isEnabled && !item.isHidden && !item.isAlternate && !item.isSeparatorItem
                        && item.submenu == nil && item.action != nil && !(item.target is NSWindow)
                        && item.title != command && !showsTab(item) && Setting(rawValue: item.title) == nil
                }
            }
    }

    /// A command's row, with its menu's symbol, its shortcut and, for a toggle that's on, its checkmark.
    private static func row(for item: NSMenuItem) -> Row {
        let title = item.title
        // A command's symbol draws at the medium weight of the rows' other symbols, which reads beside its title.
        let icon = item.image.map { $0.withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? $0 }
        return Row(id: "command \(title)", icon: icon.map { .image($0) }, title: title, detail: shortcut(of: item),
                   isOn: item.state == .on) { _ in run(title) }
    }

    /// Whether an item shows a tab by its number, as ⌘1 through ⌘9 do.
    private static func showsTab(_ item: NSMenuItem) -> Bool {
        item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == .command
            && item.keyEquivalent.count == 1 && ("1"..."9").contains(item.keyEquivalent)
    }

    /// Runs the command the menu bar holds now under a title, since SwiftUI may have built its menus again since the
    /// palette opened, and puts it first among the commands used last.
    private static func run(_ title: String) {
        guard let item = commands(in: NSApp.mainMenu).first(where: { $0.title == title }), let menu = item.menu
        else { return }
        usedCommands = Array(([title] + usedCommands.filter { $0 != title }).prefix(20))
        menu.performActionForItem(at: menu.index(of: item))
    }

    /// The commands run from the palette, the latest first, by title.
    private static var usedCommands: [String] {
        get { UserDefaults.standard.stringArray(forKey: "paletteCommands") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "paletteCommands") }
    }

    /// A command's shortcut as a menu shows it, such as ⇧⌘D.
    static func shortcut(of item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard let scalar = key.unicodeScalars.first else { return nil }
        var flags = item.keyEquivalentModifierMask
        // A capital letter stands for the letter with Shift.
        if key != key.lowercased() { flags.insert(.shift) }
        var text = ""
        for (flag, glyph) in [(NSEvent.ModifierFlags.function, "fn"), (.control, "⌃"), (.option, "⌥"),
                              (.shift, "⇧"), (.command, "⌘")] where flags.contains(flag) {
            text += glyph
        }
        let names: [Int: String] = [
            0x0D: "↩", 0x03: "⌤", 0x09: "⇥", 0x1B: "⎋", 0x08: "⌫", 0x7F: "⌫", 0x20: "Space",
            NSUpArrowFunctionKey: "↑", NSDownArrowFunctionKey: "↓", NSLeftArrowFunctionKey: "←",
            NSRightArrowFunctionKey: "→", NSDeleteFunctionKey: "⌦", NSHomeFunctionKey: "↖", NSEndFunctionKey: "↘",
            NSPageUpFunctionKey: "⇞", NSPageDownFunctionKey: "⇟",
        ]
        let code = Int(scalar.value)
        if let name = names[code] {
            text += name
        } else if (NSF1FunctionKey...NSF35FunctionKey).contains(code) {
            text += "F\(code - NSF1FunctionKey + 1)"
        } else {
            text += key.uppercased()
        }
        return text
    }
}
