import AppKit
import SwiftUI

/// The menu commands for windows, tabs, splits and pages, acting on the window in front.
struct WorkspaceCommands: Commands {
    private let workspace = Workspace.shared
    private let quickTerminal = QuickTerminal.shared
    private let updater = Updater.shared
    private var settings = TerminalSettings()
    private var window: Window? { workspace.front }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.ready != nil {
                Button("Restart to Update", systemImage: Symbol.restartToUpdate) { updater.restart() }
            } else {
                Button("Check for Updates…", systemImage: Symbol.checkForUpdates) { updater.checkNow() }
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: Symbol.settings, action: toggleSettings)
                .keyboardShortcut(",")
            Toggle("Secure Keyboard Entry", systemImage: Symbol.secureKeyboardEntry,
                   isOn: Bindable(SecureKeyboardEntry.shared).isOn)
        }
        CommandGroup(replacing: .help) {
            Button("What's New", systemImage: Symbol.whatsNew) {
                workspace.open(Location(Updater.notes), in: window)
            }
        }
        CommandGroup(after: .appTermination) {
            Button("Quit and Close All Terminals", systemImage: Symbol.quitAndClose) {
                WindowController.closeAll(in: NSApp.mainWindow) {
                    workspace.closesTerminals = true
                    NSApp.terminate(nil)
                }
            }
            .keyboardShortcut("q", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(replacing: .newItem) {
            Button("New Tab", systemImage: Symbol.newTab) {
                guard let window else { return newWindow() }
                workspace.newTab(in: window)
            }
            .keyboardShortcut("t")
            Button("New Window", systemImage: Symbol.newWindow) { newWindow() }
                .keyboardShortcut("n")
            Divider()
            Button("Split Right", systemImage: Symbol.splitRight) { split(.horizontal) }
                .keyboardShortcut("d")
                .disabled(window == nil)
            Button("Split Down", systemImage: Symbol.splitDown) { split(.vertical) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(window == nil)
        }
        CommandGroup(replacing: .saveItem) {
            // The menu can't watch which window is in front, so Close is always on.
            Button("Close", systemImage: Symbol.close) {
                // Another window in front, such as About, closes as any Mac window does.
                guard let window, let controller = NSApp.keyWindow?.windowController as? WindowController else {
                    NSApp.keyWindow?.performClose(nil)
                    return
                }
                controller.close(window.selectedTab.focused)
            }
            .keyboardShortcut("w")
            Button("Close Window", systemImage: Symbol.closeWindow) { NSApp.mainWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(window == nil)
            Button("Reopen Closed Tab", systemImage: Symbol.reopen) { workspace.reopen(in: window) }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!workspace.canReopen)
            Divider()
            Button("Clear Recents", systemImage: Symbol.clearRecents) { workspace.clearRecents() }
                .disabled(workspace.recents.isEmpty)
        }
        CommandGroup(after: .pasteboard) {
            // The terminal with the keyboard selects the output of the command at the top of its view, or of the last
            // one to finish at the latest.
            Button("Select Output", systemImage: Symbol.selectOutput) {
                NSApp.sendAction(Selector(("selectOutput:")), to: nil, from: nil)
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(terminal == nil)
        }
        CommandGroup(after: .toolbar) {
            // The window's monitor takes ⌘= for ⌘+, since they share a key.
            Button("Zoom In", systemImage: Symbol.zoomIn) { zoom(by: 1) }
                .keyboardShortcut("+")
                .disabled(!canZoom(by: 1))
            Button("Zoom Out", systemImage: Symbol.zoomOut) { zoom(by: -1) }
                .keyboardShortcut("-")
                .disabled(!canZoom(by: -1))
            Button("Actual Size", systemImage: Symbol.actualSize) { zoom(by: nil) }
                .keyboardShortcut("0")
                .disabled((terminal?.zoom ?? 0) == 0)
            // A page's commands act on the window's page, which the quick terminal's sheet covers while it shows.
            if !quickTerminal.isShown, case .page(let page)? = window?.selectedTab.focused.content {
                Divider()
                Button("Back", systemImage: Symbol.back, action: page.goBack)
                    .disabled(!page.canGoBack)
                    .keyboardShortcut("[")
                Button("Forward", systemImage: Symbol.forward, action: page.goForward)
                    .disabled(!page.canGoForward)
                    .keyboardShortcut("]")
                Button("Reload Page", systemImage: Symbol.reload, action: page.reload)
                    .keyboardShortcut("r")
                // A terminal finds with its own bar, which takes ⌘F when no menu item does.
                Button("Find in Page", systemImage: Symbol.find) { page.find(.showFindInterface) }
                    .keyboardShortcut("f")
                Button("Find Next", systemImage: Symbol.findNext) { page.find(.nextMatch) }
                    .keyboardShortcut("g")
                Button("Find Previous", systemImage: Symbol.findPrevious) { page.find(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            Divider()
            Button(Palette.command, systemImage: Symbol.palette) {
                window.map { workspace.controller(of: $0)?.palette.toggle() }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(window == nil)
            Button("Theme", systemImage: Symbol.theme) {
                window.map { workspace.controller(of: $0)?.palette.show(Gallery.shared.list) }
            }
            .disabled(window == nil)
            Button("Open Location", systemImage: Symbol.openLocation) {
                window?.isLocating = true
            }
            .keyboardShortcut("l")
            .disabled(window == nil)
        }
        CommandGroup(before: .windowArrangement) {
            Button("Show Previous Tab", systemImage: Symbol.previousTab) {
                window?.selectTab(offset: -1)
            }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled((window?.tabs.count ?? 0) < 2)
            Button("Show Next Tab", systemImage: Symbol.nextTab) {
                window?.selectTab(offset: 1)
            }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled((window?.tabs.count ?? 0) < 2)
            Button("Rename Tab", systemImage: Symbol.renameTab) {
                if let window { window.renaming = window.selectedTab.id }
            }
                .disabled(window?.selectedTab.isPinned != false)
            let tab = window?.selectedTab
            Button(tab?.offersMute == false ? "Unmute Tab" : "Mute Tab",
                   systemImage: tab?.offersMute == false ? Symbol.unmute : Symbol.mute) {
                if let tab { workspace.toggleMute(tab) }
            }
                .disabled(tab.map { !$0.isPlayingSound && !$0.isMuted } ?? true)
            Button("Move Tab to New Window", systemImage: Symbol.moveToNewWindow) {
                if let window { workspace.moveToNewWindow(window.selectedTab, from: window) }
            }
                .disabled((window?.tabs.count ?? 0) < 2)
            Button("Merge All Windows", systemImage: Symbol.mergeAllWindows) {
                if let window { workspace.mergeAllWindows(into: window) }
            }
                .disabled(window == nil || workspace.windows.count < 2)
            ForEach(1...9, id: \.self) { number in
                Button("Show Tab \(number)") { selectTab(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))))
                    .disabled(window == nil)
            }
            Divider()
            Button("Focus Split Left", systemImage: Symbol.focusLeft) { focus(.left) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(neighbor(.left) == nil)
            Button("Focus Split Right", systemImage: Symbol.focusRight) { focus(.right) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(neighbor(.right) == nil)
            Button("Focus Split Up", systemImage: Symbol.focusUp) { focus(.up) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(neighbor(.up) == nil)
            Button("Focus Split Down", systemImage: Symbol.focusDown) { focus(.down) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(neighbor(.down) == nil)
            let maximized = window?.selectedTab.isMaximized == true
            Button(maximized ? "Restore Split" : "Maximize Split",
                   systemImage: maximized ? Symbol.restore : Symbol.maximize) {
                maximize()
            }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled((window?.selectedTab.splits.count ?? 0) < 2)
            Divider()
            Button("Quick Terminal", systemImage: Symbol.quickTerminal) { QuickTerminal.shared.toggle() }
            Divider()
        }
    }

    /// The terminal the keyboard is in: the quick terminal's while its sheet shows, or the focused split when it's a
    /// terminal.
    private var terminal: Split? {
        if quickTerminal.isShown { return workspace.quick }
        guard let split = window?.selectedTab.focused, case .terminal = split.content else { return nil }
        return split
    }

    /// Zooms the focused terminal in or out by `step` points, or back to the Settings size without one.
    private func zoom(by step: Double?) {
        guard let terminal else { return }
        terminal.zoom = step.map { settings.zoom(terminal.zoom, steppedBy: $0) } ?? 0
        workspace.save()
    }

    private func canZoom(by step: Double) -> Bool {
        guard let terminal else { return false }
        let zoom = terminal.zoom
        return settings.size(zoom: settings.zoom(zoom, steppedBy: step)) != settings.size(zoom: zoom)
    }

    private func newWindow() {
        workspace.newWindow(in: window?.selectedTab.focused.folder)
    }

    /// Opens Settings in the window in front with its first row selected, or closes it. With no window open, it opens
    /// one first.
    private func toggleSettings() {
        if workspace.windows.isEmpty { workspace.newWindow() }
        guard let window = window ?? workspace.windows.last, let controller = workspace.controller(of: window) else {
            return
        }
        if window !== self.window { workspace.show(window) }
        controller.toggleSettings(selectingFirst: true)
    }

    private func split(_ axis: SplitTree.Axis) {
        guard let window else { return }
        workspace.split(window, on: axis)
    }

    /// Fills the tab with its focused split, whose dividers travel to the tab's edges over the others, or brings them
    /// back.
    private func maximize() {
        guard let tab = window?.selectedTab, tab.splits.count > 1 else { return }
        tab.isMaximized.toggle()
    }

    /// ⌘1 through ⌘8 show those tabs, and ⌘9 shows the last, as in Safari.
    private func selectTab(_ number: Int) {
        guard let window else { return }
        let index = number == 9 ? window.tabs.count - 1 : number - 1
        if window.tabs.indices.contains(index) { window.selection = window.tabs[index].id }
    }

    /// The split beside the focused one in a direction, which ⌥⌘ and an arrow focus.
    private func neighbor(_ direction: SplitTree.Direction) -> UUID? {
        guard let tab = window?.selectedTab else { return nil }
        return tab.tree.neighbor(of: tab.focus, toward: direction)
    }

    private func focus(_ direction: SplitTree.Direction) {
        if let tab = window?.selectedTab, let next = neighbor(direction) { tab.focus = next }
    }
}
