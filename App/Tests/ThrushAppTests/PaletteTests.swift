import AppKit
import Testing
import Thrush
@testable import ThrushApp

@MainActor struct PaletteTests {
    @Test func aMatchAtAWordsStartRanksAboveOneInsideIt() {
        let match = { (title: String, typed: String) in Palette.match(title, for: typed).map { [$0.rank] + $0.letters } }
        #expect(match("Split Right", "sp") == [3, 0, 1])
        #expect(match("Maximize Split", "SP") == [2, 9, 10])
        #expect(match("thrush-specs", "sp") == [2, 7, 8])
        #expect(match("TerminalView", "view") == [2, 8, 9, 10, 11])
        #expect(match("Show Previous Tab", "sp") == [1, 0, 5])
        #expect(match("Inspect", "sp") == [0, 2, 3])
        #expect(match("Café", "cafe") == [3, 0, 1, 2, 3])
        #expect(match("Close", "sp") == nil)
        #expect(match("Split", "splits") == nil)
    }

    @Test func theBestMatchComesFirstAndNothingTypedKeepsTheOrder() {
        func row(_ title: String) -> Palette.Row { Palette.Row(id: title, title: title) { _ in } }
        let sections = [
            Palette.Section(title: "Tabs", rows: [row("vite — site"), row("inspect")]),
            Palette.Section(title: "Actions", rows: [row("Show Previous Tab"), row("Maximize Split"), row("Split Right")]),
            Palette.Section(title: "Folders", rows: []),
        ]
        let titles = { (sections: [Palette.Section]) in sections.map { [$0.title ?? ""] + $0.rows.map(\.title) } }
        #expect(Palette.rank(sections, for: "sp")[0].rows.map(\.matched) == [[0, 1], [9, 10], [0, 5]])
        #expect(titles(Palette.rank(sections, for: "sp")) == [
            ["Actions", "Split Right", "Maximize Split", "Show Previous Tab"],
            ["Tabs", "inspect"],
        ])
        #expect(titles(Palette.rank(sections, for: "")) == [
            ["Tabs", "vite — site", "inspect"],
            ["Actions", "Show Previous Tab", "Maximize Split", "Split Right"],
        ])
    }

    @Test func theGalleryListsThrushThenTheThemesWithBothAppearancesThenTheRestByName() {
        let names = Gallery.themes.map(\.name)
        let both = Gallery.themes.dropFirst().filter { $0.light != nil }.map(\.name)
        let dark = Gallery.themes.dropFirst().filter { $0.light == nil }.map(\.name)
        let byName = { (names: [String]) in names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        #expect(names.first == "Thrush" && names == ["Thrush"] + both + dark)
        #expect(both == byName(both) && dark == byName(dark))
        #expect(Set(names).count == 10)
    }

    /// The list starts on the theme in use, the selection previews its theme, Return keeps it and closing the list
    /// otherwise puts back the one you had, with a theme that has only a dark appearance giving the app its own.
    @Test func theThemeListPreviewsTheSelectionAndPutsBackTheThemeYouHad() throws {
        let defaults = try #require(UserDefaults(suiteName: "PaletteTests.gallery"))
        defer { defaults.removePersistentDomain(forName: "PaletteTests.gallery") }
        defaults.set("Gone", forKey: "theme")
        #expect(Gallery(defaults: defaults).chosen == .thrush, "A theme no longer in the gallery falls back to Thrush.")
        defaults.set("Gruvbox", forKey: "theme")
        let gallery = Gallery(defaults: defaults)
        let app = NSApplication.shared
        defer { app.appearance = nil }

        var list = gallery.list
        #expect(list.placeholder == "Theme" && list.chosen == "Gruvbox")
        let rows = list.sections("")[0].rows
        list.preview?(try #require(rows.first { $0.id == "Nord" }))
        #expect(gallery.inUse == .nord && gallery.chosen == .gruvbox)
        #expect(app.appearance?.name == .darkAqua)
        list.cancel?()
        #expect(gallery.inUse == .gruvbox && app.appearance == nil)

        list = gallery.list
        let one = try #require(list.sections("on")[0].rows.first)
        list.preview?(one)
        one.perform(false)
        #expect(gallery.chosen == .one && gallery.previewed == nil)
        #expect(defaults.string(forKey: "theme") == "One")

        // A theme Settings chooses while the list previews another shows at once.
        gallery.previewed = .nord
        gallery.chosen = .solarized
        #expect(gallery.inUse == .solarized && gallery.list.chosen == "Solarized")
    }

    /// A theme the list previews goes with the list when another window takes the keyboard or its own window closes.
    @Test func aPreviewEndsWhenItsWindowLosesTheKeyboard() throws {
        let defaults = try #require(UserDefaults(suiteName: "PaletteTests.window"))
        defer { defaults.removePersistentDomain(forName: "PaletteTests.window") }
        let gallery = Gallery(defaults: defaults)
        defer { NSApplication.shared.appearance = nil }
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let controller = WindowController(window: Window(tabs: [Tab(Split(id: id, content: .terminal(client)))]))
        let window = try #require(controller.window)

        controller.palette.show(gallery.list)
        controller.palette.typed = "nord"
        #expect(gallery.inUse == .nord)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(gallery.inUse == .thrush && !controller.palette.isOpen)

        controller.palette.show(gallery.list)
        controller.palette.typed = "drac"
        #expect(gallery.inUse == .dracula)
        window.close()
        #expect(gallery.inUse == .thrush)
    }

    /// A setting's row acts with the palette open, since the next setting may want changing too.
    @Test func aSettingActsWithThePaletteOpen() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "asksBeforePasting")
        defer { defaults.set(saved, forKey: "asksBeforePasting") }
        defaults.removeObject(forKey: "asksBeforePasting")
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let model = Window(tabs: [Tab(Split(id: id, content: .terminal(client)))])
        let controller = WindowController(window: model)
        let window = try #require(controller.window)
        defer { window.close() }

        controller.palette.show(Palette.workspace(for: model))
        controller.palette.typed = "before pasting"
        #expect(controller.palette.selectedRow?.setting == .asksBeforePasting)
        controller.palette.act()
        #expect(!Setting.asksBeforePasting.isOn && controller.palette.isOpen)
    }

    /// The palette makes its panel ahead of time only once the app has gone a second without a key, click or scroll,
    /// which the window's event monitor notes as the app takes each one.
    @Test func keysAndScrollsHoldOffMakingThePanelAheadOfTime() throws {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let controller = WindowController(window: Window(tabs: [Tab(Split(id: id, content: .terminal(client)))]))
        let window = try #require(controller.window)
        defer { window.close() }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: "a",
                                                charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        NSApp.sendEvent(key)
        #expect(WindowController.lastInput == key.timestamp)
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 5,
                                          wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        NSApp.sendEvent(scroll)
        #expect(WindowController.lastInput == scroll.timestamp)
    }

    /// A closed palette keeps its size as the window resizes, so a resize lays out nothing in it, and it takes the
    /// window's size as it opens.
    @Test func aClosedPaletteKeepsItsSizeAsTheWindowResizes() throws {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let controller = WindowController(window: Window(tabs: [Tab(Split(id: id, content: .terminal(client)))]))
        let window = try #require(controller.window)
        defer { window.close() }
        let content = try #require(window.contentView)
        let host = try #require(controller.palette.host)
        #expect(host.frame == content.bounds)
        let size = host.frame.size
        window.setContentSize(CGSize(width: size.width + 100, height: size.height + 50))
        #expect(host.frame.size == size)
        controller.palette.toggle()
        #expect(host.frame == content.bounds)
        controller.palette.cancel()
    }

    /// The field stays in the window while the palette is away, out of sight, where Tab from ⌘L's field passes over it.
    @Test func tabFromTheLocationFieldPassesOverTheHiddenField() async throws {
        let id = UUID()
        let client = TerminalClient(url: URL(string: "ws://127.0.0.1:1")!, id: id.uuidString)
        let model = Window(tabs: [Tab(Split(id: id, content: .terminal(client)))])
        let controller = WindowController(window: model)
        let window = try #require(controller.window)
        defer { window.close() }
        let palette = controller.palette
        func settles(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
            return condition()
        }
        palette.toggle()
        #expect(await settles { palette.hasKeyboard })
        palette.cancel()
        model.isLocating = true
        let editing = { (window.firstResponder as? NSTextView)?.delegate as? NSTextField }
        #expect(await settles { editing() != nil && editing() !== palette.field })
        // The window works out its key-view loop as it shows.
        window.recalculateKeyViewLoop()
        window.selectKeyView(following: try #require(editing()))
        #expect(!palette.hasKeyboard)
    }

    @Test func theCommandsAreTheMenuBarsEnabledOnesWithTheAppsMenuLast() {
        let target = Target()
        func item(_ title: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(Target.run(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = target
            return item
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        let hidden = item("Hidden")
        hidden.isHidden = true
        let alternate = item("Alternate", "w", [.command, .option])
        alternate.isAlternate = true
        let submenu = menu("Move & Resize", [item("Left")])
        let other = NSWindow()
        let window = NSMenuItem(title: "Terminal", action: #selector(NSWindow.makeKeyAndOrderFront(_:)), keyEquivalent: "")
        window.target = other
        let bar = NSMenu()
        bar.addItem(menu("Thrush", [item("Settings…", ","), .separator(), item("Quit Thrush", "q")]))
        bar.addItem(menu("File", [item("New Tab", "t"), item(Target.disabled, "t", [.command, .shift]), hidden,
                                  alternate, submenu]))
        bar.addItem(menu("Window", [item("Show Tab 1", "1"), item("Maximize Split", "\r", [.command, .shift]), window,
                                    item(Palette.command, "p", [.command, .shift])]))
        #expect(Palette.commands(in: bar).map(\.title) == ["New Tab", "Maximize Split", "Settings…", "Quit Thrush"])
        withExtendedLifetime(other) {}
    }

    @Test func aShortcutReadsAsTheMenuShowsIt() {
        func shortcut(_ key: String, _ flags: NSEvent.ModifierFlags) -> String? {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            return Palette.shortcut(of: item)
        }
        #expect(shortcut("d", [.command, .shift]) == "⇧⌘D")
        #expect(shortcut("D", .command) == "⇧⌘D")
        #expect(shortcut("\r", [.command, .shift]) == "⇧⌘↩")
        #expect(shortcut(String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option]) == "⌥⌘←")
        #expect(shortcut("+", .command) == "⌘+")
        #expect(shortcut("q", [.command, .option, .control]) == "⌃⌥⌘Q")
        #expect(shortcut("", .command) == nil)
    }

    /// Runs every command but one, which it disables as SwiftUI disables a command it can't run now.
    private final class Target: NSObject, NSMenuItemValidation {
        static let disabled = "Reopen Closed Tab"

        @objc func run(_ sender: Any?) {}

        func validateMenuItem(_ item: NSMenuItem) -> Bool { item.title != Self.disabled }
    }
}
