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
    /// How near an even division a divider holds there.
    static let snap: CGFloat = 8

    /// The least width or height a divider leaves a split, which is 20 columns or 4 rows of the default font with the
    /// grid's padding.
    static func minimum(on axis: SplitTree.Axis) -> CGFloat {
        switch axis {
        case .horizontal: ceil(20 * columnWidth) + 24
        case .vertical: ceil(4 * 13 * 18 / 14) + 20
        }
    }

    private static let columnWidth = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).advancement(forGlyph: 0)
        .width.nonzero ?? ("M" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13,
                                                                                                    weight: .regular)]).width

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let frames = tab.tree.frames(in: bounds, spacing: Self.spacing)
            let many = tab.splits.count > 1
            ZStack(alignment: .topLeading) {
                ForEach(tab.orderedSplits) { split in
                    let isZoomed = tab.isZoomed && split.id == tab.focus
                    let frame = isZoomed ? bounds : frames.splits[split.id] ?? .zero
                    SplitView(window: window, tab: tab, split: split, isActive: isActive, showsHandle: many,
                              top: frame.minY < StripMotion.height ? StripMotion.height - frame.minY : 0,
                              controller: controller)
                        .frame(width: frame.width, height: frame.height)
                        .padding(.leading, frame.minX)
                        .padding(.top, frame.minY)
                        .zIndex(isZoomed ? 2 : 0)
                        .transition(.asymmetric(
                            insertion: Self.reveal(tab.tree.axis(of: split.id), in: frame.size),
                            removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
                ForEach(frames.dividers.sorted { $0.value.minX + $0.value.minY < $1.value.minX + $1.value.minY },
                        id: \.key) { divider, frame in
                    DividerHandle(tab: tab, divider: divider, frame: Self.belowStrip(frame), bounds: bounds)
                        .zIndex(1)
                        .allowsHitTesting(!tab.isZoomed)
                        // A new divider shows once the split it opens has slid out to it.
                        .transition(.asymmetric(insertion: .opacity.animation(.linear(duration: 0.05).delay(0.25)),
                                                removal: .opacity.animation(.easeOut(duration: 0.1))))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }

    /// A divider's line where it runs below the strip, since the canvases beside it run on up under the strip.
    private static func belowStrip(_ frame: CGRect) -> CGRect {
        guard frame.minY < StripMotion.height else { return frame }
        return CGRect(x: frame.minX, y: StripMotion.height, width: frame.width,
                      height: max(0, frame.maxY - StripMotion.height))
    }

    /// A new split, which its divider uncovers from the trailing or bottom edge at its final size, or which fades in
    /// with Reduce Motion.
    private static func reveal(_ axis: SplitTree.Axis?, in size: CGSize) -> AnyTransition {
        guard let axis, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return .opacity.animation(.easeInOut(duration: 0.15))
        }
        return .modifier(active: Reveal(fraction: 0, axis: axis, size: size),
                         identity: Reveal(fraction: 1, axis: axis, size: size))
    }
}

/// Shows the trailing or bottom `fraction` of a split.
private struct Reveal: ViewModifier, Animatable {
    var fraction: Double
    let axis: SplitTree.Axis
    let size: CGSize

    nonisolated var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func body(content: Content) -> some View {
        content.mask(alignment: .bottomTrailing) {
            Rectangle().frame(width: axis == .horizontal ? size.width * fraction : nil,
                              height: axis == .vertical ? size.height * fraction : nil)
        }
    }
}

/// A terminal or web page, with its handle at the top when its tab has others and a bar once its shell has ended.
struct SplitView: View {
    let window: Window
    let tab: Tab
    let split: Split
    let isActive: Bool
    let showsHandle: Bool
    /// How far down the split the strip reaches, where its grid begins.
    let top: CGFloat
    let controller: WindowController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isFocused = tab.focus == split.id
        content
            .overlay(alignment: .top) {
                Capsule()
                    .fill(isFocused ? tab.tint?.color(scheme) ?? .accentColor : .primary.opacity(0.22))
                    .frame(width: 36, height: 4)
                    .padding(.top, top + 3)
                    .opacity(showsHandle && !tab.isZoomed ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: isFocused)
                    .animation(.easeInOut(duration: 0.15), value: showsHandle && !tab.isZoomed)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if let exit = split.exit, exit != .status(0) {
                    EndedBar(exit: exit, isDefault: isActive && isFocused) {
                        Workspace.shared.newShell(replacing: split, in: tab)
                    }
                    .padding(.bottom, 18)
                    .transition(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                                ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: split.exit)
            .background(WindowController.Marker(controller: controller, split: split.id))
            .onChange(of: split.exit, initial: true) { _, exit in
                guard exit == .status(0) else { return }
                withAnimation(Motion.animation(Motion.settle)) { Workspace.shared.shellExited(split, in: window) }
            }
    }

    @ViewBuilder private var content: some View {
        switch split.content {
        case .terminal(let session):
            TerminalView(session, isActive: isActive)
                .environment(\.openURL, OpenURLAction { [window] url in
                    // A Thrush view opens a link on ⌘-click, and ⇧⌘-click opens it in a web tab.
                    let webTab = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    return Workspace.shared.open(url, from: window, inWebTab: webTab) ? .handled : .systemAction
                })
        case .page(let page):
            WebView(page)
        }
    }
}

/// How a shell ended, and a button that starts a new one in its place.
private struct EndedBar: View {
    let exit: TerminalSession.Exit
    let isDefault: Bool
    let newShell: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Button("New Shell", action: newShell)
                .buttonStyle(.glassProminent)
                .controlSize(.regular)
                .keyboardShortcut(isDefault ? .defaultAction : nil)
        }
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .frame(height: 40)
        .surface(Capsule())
    }

    private var message: String {
        switch exit {
        case .status(let status): "The shell ended with exit status \(status)"
        case .signal(let signal): "The shell was ended by signal \(signal)"
        }
    }
}

/// The line between two splits, which a drag moves and a double-click evens. Near an even division it holds there,
/// unless ⌘ is down.
struct DividerHandle: View {
    let tab: Tab
    let divider: SplitTree.Divider
    let frame: CGRect
    let bounds: CGRect
    @State private var start: SplitTree?
    @State private var isSnapped = false

    /// How wide the handle takes the pointer, centered on the line.
    private static let reach: CGFloat = 9

    var body: some View {
        let isColumn = divider.axis == .horizontal
        let width = isColumn ? Self.reach : frame.width
        let height = isColumn ? frame.height : Self.reach
        let snapped = start != nil && isSnapped
        let line: CGFloat = snapped ? 2 : 1
        Rectangle()
            .fill(snapped ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator))
            .frame(width: isColumn ? line : frame.width, height: isColumn ? frame.height : line)
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .pointerStyle(isColumn ? .columnResize : .rowResize)
            .onTapGesture(count: 2) {
                withAnimation(Motion.animation(Motion.settle)) { tab.even(divider) }
                Workspace.shared.save()
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let start = start ?? tab.tree
                    self.start = start
                    let snap = NSEvent.modifierFlags.contains(.command) ? 0 : SplitsView.snap
                    tab.resize(divider, from: start, by: isColumn ? drag.translation.width : drag.translation.height,
                               in: bounds, spacing: SplitsView.spacing, minimum: SplitsView.minimum(on: divider.axis),
                               snap: snap)
                    let halves = snap > 0 && tab.tree.halves(divider)
                    if halves && !isSnapped {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                    if halves != isSnapped { isSnapped = halves }
                }
                .onEnded { _ in
                    start = nil
                    isSnapped = false
                    Workspace.shared.save()
                })
            .offset(x: frame.midX - width / 2, y: frame.midY - height / 2)
    }
}

private extension CGFloat {
    var nonzero: CGFloat? { self > 0 ? self : nil }
}
