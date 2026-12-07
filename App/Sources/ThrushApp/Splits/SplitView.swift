import AppKit
import SwiftUI
import Thrush

/// A terminal or web page. A terminal closes once its program ends.
struct SplitView: View {
    let window: Window
    let tab: Tab
    let split: Split
    let isActive: Bool
    let controller: WindowController
    /// Whether the window is key, which it can't be while another app is active.
    @Environment(\.controlActiveState) private var windowState

    var body: some View {
        content
            .background(WindowController.Marker(controller: controller, split: split.id))
            .onChange(of: isInFront, initial: true) { _, isInFront in split.isInFront = isInFront }
            .onChange(of: split.hasEnded, initial: true) { _, ended in
                guard ended else { return }
                // It closes as ⌘W would, with the splits around it settling into its room.
                Workspace.shared.close(ended: split, in: window)
            }
    }

    /// Whether a person sees the split: its tab shows, no maximized split covers it, and its window is key.
    private var isInFront: Bool {
        isActive && (!tab.isMaximized || tab.focus == split.id) && windowState == .key
    }

    @ViewBuilder private var content: some View {
        switch split.content {
        case .terminal(let client):
            Terminal(client: client, window: window, controller: controller, isActive: isActive,
                     isFocused: tab.focus == split.id, zoom: split.zoom, menuItems: menuItems)
        case .page(let page):
            PageView(page: page)
                .onAppear { page.menuItems = menuItems }
        }
    }
}

extension SplitView {
    /// What a right-click in the split offers after its own items: splitting it right or down, maximizing it or
    /// restoring the tab, and closing it, as the menu bar does for the focused split. Each acts on this split, wherever
    /// focus is.
    private func menuItems() -> [NSMenuItem] {
        let (window, tab, split) = (window, tab, split)
        let workspace = Workspace.shared
        var items: [NSMenuItem] = []
        for (title, symbol, axis, flags) in [("Split Right", Symbol.splitRight, SplitTree.Axis.horizontal,
                                              NSEvent.ModifierFlags.command),
                                             ("Split Down", Symbol.splitDown, .vertical, [.command, .shift])] {
            let item = StripControl.Item(title, symbol) {
                tab.focus = split.id
                workspace.split(window, on: axis)
            }
            (item.keyEquivalent, item.keyEquivalentModifierMask) = ("d", flags)
            items.append(item)
        }
        if tab.splits.count > 1 {
            let maximized = tab.isMaximized
            let item = StripControl.Item(maximized ? "Restore Split" : "Maximize Split",
                                         maximized ? Symbol.restore : Symbol.maximize) {
                if !tab.isMaximized { tab.focus = split.id }
                tab.isMaximized.toggle()
            }
            (item.keyEquivalent, item.keyEquivalentModifierMask) = ("\r", [.command, .shift])
            items.append(item)
            let close = StripControl.Item("Close Split", Symbol.close) { [controller] in controller.close(split) }
            (close.keyEquivalent, close.keyEquivalentModifierMask) = ("w", .command)
            items += [.separator(), close]
        }
        return items
    }

    /// A split's terminal, drawn and typed as Settings say. It reads the settings itself, since a view holding them
    /// differs from its last one each time its parent runs, and every split would then run its body on each frame of a
    /// motion.
    private struct Terminal: View {
        let client: TerminalClient
        let window: Window
        let controller: WindowController
        let isActive: Bool
        let isFocused: Bool
        let zoom: Double
        let menuItems: @MainActor () -> [NSMenuItem]
        private var settings = TerminalSettings()
        /// Whether the terminal draws as the focused split, which follows focus a transaction later.
        @State private var looksFocused: Bool?

        var body: some View {
            TerminalView(client, isActive: isActive, isFocused: looksFocused ?? isFocused, settings: settings,
                         zoom: zoom, menuItems: menuItems) { [weak controller] in controller?.window }
                // The glass cross-fades with the handle as focus moves, in a transaction of its own, since an animation
                // in the one that moves or opens a split would glide its terminal across the tab too.
                .onChange(of: isFocused, initial: true) { _, focused in
                    withAnimation(looksFocused == nil ? nil : .easeInOut(duration: 0.15)) { looksFocused = focused }
                }
                .environment(\.openURL, OpenURLAction { [window] url in
                    // A Thrush view opens a link on ⌘-click, and ⇧⌘-click sends it to the default browser.
                    let inBrowser = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    return Workspace.shared.open(url, from: window, inBrowser: inBrowser) ? .handled : .systemAction
                })
                .overlay {
                    // The client keeps trying, so the terminal starts as soon as another one closes.
                    if client.status == .full {
                        Notice(title: "Waiting for a free terminal",
                               reason: "Thrush is running as many terminals as it can. Close one, and this one starts.")
                    }
                }
                .animation(.easeOut(duration: 0.15), value: client.status == .full)
        }
    }
}
