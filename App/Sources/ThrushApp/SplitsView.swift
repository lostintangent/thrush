import AppKit
import SwiftUI
import Thrush
import WebKit

/// A tab's splits in one flat stack keyed by split, each placed at the frame its tree gives it, so any change to the
/// tree animates by moving splits and none of them leaves the hierarchy as it moves.
struct SplitsView: View {
    let window: Window
    let tab: Tab
    /// Whether the tab shows. A hidden tab's terminals stay attached and draw nothing.
    let isActive: Bool
    let controller: WindowController

    static let spacing: CGFloat = 1
    /// The least width or height a divider drag leaves a split.
    static let minimum: CGFloat = 60

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let frames = tab.tree.frames(in: bounds, spacing: Self.spacing)
            ZStack(alignment: .topLeading) {
                ForEach(tab.orderedSplits) { split in
                    let frame = frames.splits[split.id] ?? .zero
                    SplitView(window: window, split: split, isActive: isActive,
                              stepsBack: tab.splits.count > 1 && tab.focus != split.id, controller: controller)
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .transition(.opacity)
                }
                ForEach(frames.dividers.sorted { $0.value.minX + $0.value.minY < $1.value.minX + $1.value.minY },
                        id: \.key) { divider, frame in
                    DividerHandle(tab: tab, divider: divider, frame: frame, bounds: bounds)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}

/// A terminal or web page, which steps back while another split in its tab takes keys.
struct SplitView: View {
    let window: Window
    let split: Split
    let isActive: Bool
    let stepsBack: Bool
    let controller: WindowController

    var body: some View {
        content
            .overlay { Color.black.opacity(stepsBack ? 0.18 : 0).allowsHitTesting(false) }
            .background(WindowController.Marker(controller: controller, split: split.id))
    }

    @ViewBuilder private var content: some View {
        switch split.content {
        case .terminal(let session):
            TerminalView(session, isActive: isActive)
                .environment(\.openURL, OpenURLAction { [window] url in
                    // A Thrush view opens a link on ⌘-click, and ⇧⌘-click opens it in a web tab.
                    let webTab = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    var opened = false
                    withAnimation(.snappy) { opened = Workspace.shared.open(url, from: window, inWebTab: webTab) }
                    return opened ? .handled : .systemAction
                })
        case .page(let page):
            WebView(page)
        }
    }
}

/// The line between two splits, which a drag moves and a double-click evens.
struct DividerHandle: View {
    let tab: Tab
    let divider: SplitTree.Divider
    let frame: CGRect
    let bounds: CGRect
    @State private var start: SplitTree?

    /// How wide the handle takes the pointer, centered on the line.
    private static let reach: CGFloat = 8

    var body: some View {
        let isColumn = divider.axis == .horizontal
        let width = isColumn ? Self.reach : frame.width
        let height = isColumn ? frame.height : Self.reach
        Rectangle()
            .fill(.separator)
            .frame(width: frame.width, height: frame.height)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .pointerStyle(isColumn ? .columnResize : .rowResize)
            .onTapGesture(count: 2) {
                withAnimation(.snappy) { tab.even(divider) }
                Workspace.shared.save()
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = start ?? tab.tree
                    self.start = start
                    tab.resize(divider, from: start, by: isColumn ? drag.translation.width : drag.translation.height,
                               in: bounds, spacing: SplitsView.spacing, minimum: SplitsView.minimum)
                }
                .onEnded { _ in
                    start = nil
                    Workspace.shared.save()
                })
            .offset(x: frame.midX - width / 2, y: frame.midY - height / 2)
    }
}
