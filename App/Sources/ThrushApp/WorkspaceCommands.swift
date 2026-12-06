import AppKit
import SwiftUI
import WebKit

/// The menu commands for windows, tabs, splits and pages, acting on the window in front.
struct WorkspaceCommands: Commands {
    private let workspace = Workspace.shared
    private var window: Window? { workspace.mainWindow }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {}
        CommandGroup(after: .appTermination) {
            Button("Quit and End All Shells") {
                workspace.endsShells = true
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .sidebar) {}
        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                guard let window else { return newWindow() }
                withAnimation(.snappy) { workspace.newTab(in: window) }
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
            Button("Close") {
                guard let window else { return }
                withAnimation(.snappy) { workspace.close(in: window) }
            }
            .keyboardShortcut("w")
            .disabled(window == nil)
            Button("Close Window") { NSApp.mainWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(window == nil)
            Button("Reopen Closed Tab") {
                withAnimation(.snappy) { workspace.reopen(in: window) }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!workspace.canReopen)
        }
        CommandGroup(after: .toolbar) {
            if case .page(let page)? = window?.selectedTab.focused.content {
                Divider()
                Button("Back") { PageToolbar.goBack(page) }
                    .keyboardShortcut("[")
                Button("Forward") { PageToolbar.goForward(page) }
                    .keyboardShortcut("]")
                Button("Reload Page") { page.reload() }
                    .keyboardShortcut("r")
            }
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
            Divider()
        }
    }

    private func newWindow() {
        workspace.newWindow(in: window?.selectedTab.focused.folder)
    }

    private func split(_ axis: SplitTree.Axis) {
        guard let window else { return }
        withAnimation(.snappy) { workspace.split(window, on: axis) }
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
