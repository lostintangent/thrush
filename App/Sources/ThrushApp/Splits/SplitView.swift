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

    /// Whether a person sees the split: its tab shows, no zoomed split covers it, and its window is key.
    private var isInFront: Bool {
        isActive && (!tab.isZoomed || tab.focus == split.id) && windowState == .key
    }

    @ViewBuilder private var content: some View {
        switch split.content {
        case .terminal(let client):
            Terminal(client: client, window: window, controller: controller, isActive: isActive,
                     isFocused: tab.focus == split.id, fontSizeOffset: split.fontSizeOffset)
        case .page(let page):
            PageView(page: page)
        }
    }
}

extension SplitView {
    /// A split's terminal, drawn and typed as Settings say. It reads the settings itself, since a view holding them
    /// differs from its last one each time its parent runs, and every split would then run its body on each frame of a
    /// motion.
    private struct Terminal: View {
        let client: TerminalClient
        let window: Window
        let controller: WindowController
        let isActive: Bool
        let isFocused: Bool
        let fontSizeOffset: Double
        private var settings = TerminalSettings()
        /// Whether the terminal draws as the focused split, which follows focus a transaction later.
        @State private var looksFocused: Bool?

        var body: some View {
            TerminalView(client, isActive: isActive, isFocused: looksFocused ?? isFocused, settings: settings,
                         fontSizeOffset: fontSizeOffset) { [weak controller] in controller?.window }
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
                        ZStack {
                            EmptyCanvas()
                            VStack(spacing: 0) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for a free terminal")
                                    .padding(.top, 12)
                                Text("Thrush is running as many terminals as it can. Close one, and this one starts.")
                                    .frame(maxWidth: 360)
                                    .padding(.top, 4)
                            }
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        }
                        .font(.system(size: 13))
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: client.status == .full)
        }
    }
}
