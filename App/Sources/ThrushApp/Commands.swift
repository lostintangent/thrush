import AppKit
import SwiftUI
import WebKit

/// The menu commands for windows, tabs, splits and pages, acting on the window in front.
struct WorkspaceCommands: Commands {
    private let workspace = Workspace.shared
    private var settings = TerminalSettings()
    private var window: Window? { workspace.mainWindow }

    var body: some Commands {
        CommandGroup(after: .appTermination) {
            Button("Quit and Close All Terminals") {
                workspace.closesTerminals = true
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                guard let window else { return newWindow() }
                workspace.newTab(in: window)
            }
            .keyboardShortcut("t")
            Button("New Window") { newWindow() }
                .keyboardShortcut("n")
            Divider()
            Button("Split Right") { split(.horizontal) }
                .keyboardShortcut("d")
                .disabled(window == nil)
            Button("Split Down") { split(.vertical) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(window == nil)
        }
        CommandGroup(replacing: .saveItem) {
            // Settings can be open with no terminal window behind it, and the menu can't watch which window is in
            // front, so Close is always on.
            Button("Close") {
                // Another window in front, such as Settings, closes as any Mac window does.
                guard let window, NSApp.keyWindow?.windowController is WindowController else {
                    NSApp.keyWindow?.performClose(nil)
                    return
                }
                if window.selectedTab.splits.count > 1 {
                    withAnimation(Motion.animation(Motion.settle)) { workspace.close(in: window) }
                } else {
                    workspace.close(in: window)
                }
            }
            .keyboardShortcut("w")
            Button("Close Window") { NSApp.mainWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(window == nil)
            Button("Reopen Closed Tab") {
                withAnimation(Motion.animation(Motion.settle)) { workspace.reopen(in: window) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!workspace.canReopen)
            Divider()
            Button("Clear Recents") { workspace.clearRecents() }
                .disabled(workspace.recents.isEmpty)
        }
        CommandGroup(after: .toolbar) {
            // The window's monitor takes ⌘= for ⌘+, since they share a key.
            Button("Increase Font Size") { stepFontSize(1) }
                .keyboardShortcut("+")
                .disabled(!canStepFontSize(1))
            Button("Decrease Font Size") { stepFontSize(-1) }
                .keyboardShortcut("-")
                .disabled(!canStepFontSize(-1))
            Button("Reset Font Size") { stepFontSize(nil) }
                .keyboardShortcut("0")
                .disabled((terminal?.fontSizeOffset ?? 0) == 0)
            if case .page(let page)? = window?.selectedTab.focused.content {
                Divider()
                Button("Back") { page.web.goBack() }
                    .disabled(page.web.backForwardList.backList.isEmpty)
                    .keyboardShortcut("[")
                Button("Forward") { page.web.goForward() }
                    .disabled(page.web.backForwardList.forwardList.isEmpty)
                    .keyboardShortcut("]")
                Button("Reload Page", action: page.reload)
                    .keyboardShortcut("r")
                // A terminal finds with its own bar, which takes ⌘F when no menu item does.
                Button("Find in Page") { page.isFinding = true }
                    .keyboardShortcut("f")
            }
            Divider()
            Button("Open Location") { window.map { workspace.controller(of: $0)?.strip.isLocating = true } }
                .keyboardShortcut("l")
                .disabled(window == nil)
        }
        CommandGroup(before: .windowArrangement) {
            Button("Show Previous Tab") { window?.selectTab(offset: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled((window?.tabs.count ?? 0) < 2)
            Button("Show Next Tab") { window?.selectTab(offset: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled((window?.tabs.count ?? 0) < 2)
            ForEach(1...9, id: \.self) { number in
                Button("Show Tab \(number)") { selectTab(number) }
                    .keyboardShortcut(KeyEquivalent(Character(String(number))))
                    .disabled(window == nil)
            }
            Divider()
            Button("Focus Split Left") { focus(.left) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Focus Split Right") { focus(.right) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Focus Split Up") { focus(.up) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Focus Split Down") { focus(.down) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button(window?.selectedTab.isZoomed == true ? "Unzoom Split" : "Zoom Split") { zoom() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled((window?.selectedTab.splits.count ?? 0) < 2)
            Divider()
        }
    }

    /// The focused split, when it's a terminal.
    private var terminal: Split? {
        guard let split = window?.selectedTab.focused, case .terminal = split.content else { return nil }
        return split
    }

    /// Steps the focused terminal's font size by `step` points, or back to the Settings size without one.
    private func stepFontSize(_ step: Double?) {
        guard let terminal else { return }
        terminal.fontSizeOffset = step.map { settings.offset(terminal.fontSizeOffset, steppedBy: $0) } ?? 0
        workspace.save()
    }

    private func canStepFontSize(_ step: Double) -> Bool {
        guard let terminal else { return false }
        let offset = terminal.fontSizeOffset
        return settings.size(offset: settings.offset(offset, steppedBy: step)) != settings.size(offset: offset)
    }

    private func newWindow() {
        workspace.newWindow(in: window?.selectedTab.focused.folder)
    }

    private func split(_ axis: SplitTree.Axis) {
        guard let window else { return }
        withAnimation(Motion.animation(Motion.settle)) { workspace.split(window, on: axis) }
    }

    /// Fills the tab with its focused split, whose dividers travel to the tab's edges over the others.
    private func zoom() {
        guard let tab = window?.selectedTab, tab.splits.count > 1 else { return }
        withAnimation(Motion.animation(Motion.settle)) { tab.isZoomed.toggle() }
    }

    /// ⌘1 through ⌘8 show those tabs, and ⌘9 shows the last, as in Safari.
    private func selectTab(_ number: Int) {
        guard let window else { return }
        let index = number == 9 ? window.tabs.count - 1 : number - 1
        if window.tabs.indices.contains(index) { window.selection = window.tabs[index].id }
    }

    private func focus(_ direction: SplitTree.Direction) {
        guard let tab = window?.selectedTab, let next = tab.tree.neighbor(of: tab.focus, toward: direction) else { return }
        tab.focus = next
    }
}
