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
    private var settings = TerminalSettings()

    var body: some View {
        content
            .background(WindowController.Marker(controller: controller, split: split.id))
            .onChange(of: split.hasEnded, initial: true) { _, ended in
                guard ended else { return }
                // It closes as ⌘W would, with the splits around it settling into its room.
                withAnimation(tab.splits.count > 1 ? Motion.animation(Motion.settle) : nil) {
                    Workspace.shared.close(ended: split, in: window)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch split.content {
        case .terminal(let client):
            TerminalView(client, isActive: isActive, fontFamily: settings.family,
                         fontSize: settings.size(offset: split.fontSizeOffset),
                         optionAsMeta: settings.optionAsMeta.keys)
                .environment(\.openURL, OpenURLAction { [window] url in
                    // A Thrush view opens a link on ⌘-click, and ⇧⌘-click sends it to the default browser.
                    let inBrowser = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    return Workspace.shared.open(url, from: window, inBrowser: inBrowser) ? .handled : .systemAction
                })
        case .page(let page):
            PageView(page: page)
        }
    }
}
