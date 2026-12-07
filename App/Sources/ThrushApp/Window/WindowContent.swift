import SwiftUI
import Thrush

/// A window's strip over its tabs' splits, on the system's material. Every tab stays in the hierarchy, so a hidden
/// tab's terminals stay current, and only the selected one shows and takes clicks. A window opens with only its
/// selected tab, so it shows and takes keys without waiting for every tab it restores, and the hidden tabs join after
/// it, each in a turn of its own.
struct WindowContent: View {
    let window: Window
    let controller: WindowController
    /// The hidden tabs that have joined the hierarchy since the window opened, or nil once every tab has.
    @State private var joined: Set<UUID>? = []

    var body: some View {
        let tab = window.selectedTab
        let shown = controller.motion(of: tab).size
        ZStack(alignment: .top) {
            WindowMaterial()
            // Each canvas runs up under the strip, and the terminal keeps its grid below it.
            TabsLayout {
                ForEach(window.tabs.filter { $0.id == window.selection || (joined?.contains($0.id) ?? true) }) { tab in
                    // A window whose only tab is in hand shows nothing.
                    let isSelected = tab.id == window.selection && tab.id != controller.strip.torn
                    SplitsView(window: window, tab: tab, isActive: isSelected, controller: controller)
                        // A tab draws as one group, so its views keep a container of their own as it hides and
                        // shows. Without one, each change of opacity moves them into or out of a container, and
                        // every move lays out the window again.
                        .compositingGroup()
                        // The canvas changes in the frame the selection does, even inside a motion's animation.
                        .animation(nil) { $0.opacity(isSelected ? 1 : 0) }
                        .allowsHitTesting(isSelected)
                        .accessibilityHidden(!isSelected)
                        .zIndex(isSelected ? 1 : 0)
                        .transition(.identity)
                        // A hidden tab keeps the size it was last laid out at, or the shown tab's as it joins, and
                        // catches up as it shows.
                        .layoutValue(key: HeldSize.self,
                                     value: isSelected ? nil : controller.motion(of: tab).size ?? shown)
                }
                if controller.strip.torn == window.selection { EmptyCanvas(covers: false) }
            }
            Strip(window: window, motion: controller.strip, controller: controller)
        }
        .ignoresSafeArea()
        .task {
            joined?.insert(window.selection)
            for tab in window.tabs where joined?.contains(tab.id) == false {
                // A key or a frame waits for one tab at most. A window that closes stops adding them.
                guard (try? await Task.sleep(for: .milliseconds(1))) != nil else { return }
                joined?.insert(tab.id)
            }
            joined = nil
        }
        // A tab shown before its turn stays once it hides again.
        .onChange(of: window.selection) { _, selection in joined?.insert(selection) }
        .navigationTitle(tab.title)
        .onChange(of: FocusTarget(tab: tab.id, split: tab.focus), initial: true) { _, target in
            controller.focus(target.split)
        }
    }

    private struct FocusTarget: Equatable {
        let tab: UUID
        let split: UUID
    }
}

/// A window's tabs over one another at its top leading corner. The shown tab takes the window's size and a hidden one
/// its held size, so resizing the window lays out only the tab that shows. The layout takes what the window proposes
/// and has no alignment of its own, so sizing and aligning it asks none of the tabs.
private struct TabsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(subview[HeldSize.self] ?? bounds.size))
        }
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}

/// The size a hidden tab was last laid out at, or nil for the tab that shows.
private struct HeldSize: LayoutValueKey {
    static let defaultValue: CGSize? = nil
}
