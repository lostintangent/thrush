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
    /// grid's padding. A split along the top keeps its rows below the strip.
    static func minimum(on axis: SplitTree.Axis) -> CGFloat {
        switch axis {
        case .horizontal: ceil(20 * columnWidth) + 24
        case .vertical: ceil(4 * 13 * 18 / 14) + 20
        }
    }

    private static let columnWidth = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).advancement(forGlyph: 0)
        .width.nonzero ?? ("M" as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13,
                                                                                                    weight: .regular)]).width

    /// The split a person is moving by its handle, where the pointer holds it in the tab's points, and whether it's
    /// flying back to the handle.
    @State private var drag: (split: UUID, location: CGPoint, isReturning: Bool)?
    /// Whether a drag on a split's handle is under way, which goes back to false when a drag ends or is cancelled.
    @GestureState private var isMoving = false
    /// Whether Esc sent the split in hand back, so the rest of its drag does nothing.
    @State private var isEscaped = false
    /// The dividers a person is dragging by a divider or a corner.
    @State private var resize: Resize?
    /// Whether a drag on a divider or corner is under way, which goes back to false when a drag ends or is cancelled.
    @GestureState private var isResizing = false
    /// The slab over the half of a canvas a drop there would take, for the split in hand, and whether it's fading into
    /// the split as it lands. With Reduce Motion each new place has a new number, so the slab cross-fades rather than
    /// gliding.
    @State private var slab: (id: Int, split: UUID, frame: CGRect, isLanding: Bool)?

    private static let space = "splits"

    /// Where a split dropped by its handle lands.
    private enum Drop: Equatable {
        /// On another split's edge, taking half its space.
        case edge(UUID, SplitTree.Direction)
        /// In the strip, as a tab before the one at the index.
        case tab(Int)
        /// In a window of its own, off every window.
        case window
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let frames = tab.tree.frames(in: bounds, spacing: Self.spacing)
            let many = tab.splits.count > 1
            ZStack(alignment: .topLeading) {
                ForEach(tab.orderedSplits) { split in
                    let isZoomed = tab.isZoomed && split.id == tab.focus
                    let frame = isZoomed ? bounds : frames.splits[split.id] ?? .zero
                    SplitView(window: window, tab: tab, split: split, isActive: isActive, controller: controller)
                        .frame(width: frame.width, height: frame.height)
                        .padding(.leading, frame.minX)
                        .padding(.top, frame.minY)
                        // A zoomed split's neighbors keep drawing under it, so they're current when it unzooms.
                        .allowsHitTesting(!tab.isZoomed || isZoomed)
                        .zIndex(isZoomed ? 2 : 0)
                        .transition(.asymmetric(
                            insertion: Self.reveal(tab.tree.axis(of: split.id), in: frame.size),
                            removal: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                                ? .identity : .opacity.animation(.easeOut(duration: 0.1))))
                }
                ForEach(frames.dividers.sorted { $0.value.minX + $0.value.minY < $1.value.minX + $1.value.minY },
                        id: \.key) { divider, frame in
                    let frame = Self.belowStrip(frame)
                    DividerHandle(divider: divider, length: divider.axis == .horizontal ? frame.height : frame.width,
                                  isSnapped: resize?.snapped.contains(divider) == true)
                        .onTapGesture(count: 2) { even([divider]) }
                        .gesture(resizing([divider], in: bounds))
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(1)
                        .allowsHitTesting(!tab.isZoomed)
                        .transition(Self.afterReveal)
                }
                ForEach(frames.corners.sorted { $0.value.x + $0.value.y < $1.value.x + $1.value.y }, id: \.key.id) {
                    corner, point in
                    CornerHandle()
                        .onTapGesture(count: 2) { even(corner.dividers) }
                        .gesture(resizing(corner.dividers, in: bounds))
                        .position(point)
                        .zIndex(1.2)
                        .allowsHitTesting(!tab.isZoomed)
                        .transition(Self.afterReveal)
                }
                if many {
                    ForEach(tab.orderedSplits) { split in
                        let frame = Self.belowStrip(frames.splits[split.id] ?? .zero)
                        let isHeld = drag?.split == split.id && drag?.isReturning == false
                        SplitHandle(tab: tab, split: split, isHeld: isHeld)
                            .allowsHitTesting(!tab.isZoomed)
                            .gesture(moving(split.id, in: bounds))
                            .position(x: frame.midX, y: frame.minY + SplitHandle.height / 2)
                            // A zoomed split has nowhere to move, and one in hand is the chip.
                            .opacity(tab.isZoomed || isHeld ? 0 : 1)
                            .animation(.easeInOut(duration: 0.15), value: tab.isZoomed)
                            .zIndex(1.5)
                            .transition(Self.afterReveal)
                    }
                }
                if let slab, let split = tab.splits[slab.split] {
                    Slab(split: split, tint: tab.tint)
                        .frame(width: slab.frame.width, height: slab.frame.height)
                        .opacity(slab.isLanding ? 0 : 1)
                        .offset(x: slab.frame.minX, y: slab.frame.minY)
                        .id(slab.id)
                        .transition(reducesMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(3)
                        .allowsHitTesting(false)
                }
                if let drag, let split = tab.splits[drag.split] {
                    // The handle grows into the chip, and the chip shrinks back into it.
                    SplitChip(split: split, tint: tab.tint)
                        .scaleEffect(drag.isReturning && !reducesMotion ? 0.25 : 1)
                        .opacity(drag.isReturning ? 0 : 1)
                        .position(drag.location)
                        .zIndex(4)
                        .allowsHitTesting(false)
                        .transition(.asymmetric(
                            insertion: reducesMotion ? .opacity.animation(.easeInOut(duration: 0.15))
                                : .opacity.combined(with: .scale(scale: 0.25)),
                            removal: .opacity))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(.named(Self.space))
            .onChange(of: isResizing) { _, isResizing in
                if !isResizing { resize = nil }
            }
            .onChange(of: isMoving) { _, isMoving in
                guard !isMoving else { return }
                isEscaped = false
                // A drag that ends without a drop, as when its handle goes, puts the split back.
                if let drag, !drag.isReturning { cancel(drag.split, in: bounds) }
            }
        }
    }

    // MARK: Resizing splits

    /// Dividers being dragged, the tree they started from, and which of them hold at an even division.
    private struct Resize: Equatable {
        let dividers: [SplitTree.Divider]
        let start: SplitTree
        var snapped: Set<SplitTree.Divider> = []
    }

    /// Moves dividers with the pointer, each along its own axis and holding near an even division on its own, unless ⌘
    /// is down. The dividers are the ones under the pointer when the drag began, however the corners change under it.
    private func resizing(_ dividers: [SplitTree.Divider], in bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($isResizing) { _, isResizing, _ in isResizing = true }
            .onChanged { drag in
                var held = resize ?? Resize(dividers: dividers, start: tab.tree)
                let snap = NSEvent.modifierFlags.contains(.command) ? 0 : Self.snap
                tab.resize(held.dividers, from: held.start, by: drag.translation, in: bounds, spacing: Self.spacing,
                           minimum: Self.minimum, covered: StripMotion.height, snap: snap)
                let snapped = snap > 0 ? Set(held.dividers.filter(tab.tree.halves)) : []
                if !snapped.isSubset(of: held.snapped) {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                held.snapped = snapped
                if held != resize { resize = held }
            }
            .onEnded { _ in
                resize = nil
                Workspace.shared.save()
            }
    }

    private func even(_ dividers: [SplitTree.Divider]) {
        withAnimation(Motion.animation(Motion.settle)) {
            for divider in dividers { tab.even(divider) }
        }
        Workspace.shared.save()
    }

    /// A new divider or handle shows once the split it belongs to has slid out to it.
    private static let afterReveal = AnyTransition.asymmetric(
        insertion: .opacity.animation(.linear(duration: 0.05).delay(0.25)),
        removal: .opacity.animation(.easeOut(duration: 0.1)))

    // MARK: Moving a split

    private var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func moving(_ id: UUID, in bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($isMoving) { _, isMoving, _ in isMoving = true }
            .onChanged { value in
                guard !isEscaped else { return }
                if let drag, !drag.isReturning {
                    self.drag?.location = value.location
                } else {
                    withAnimation(Motion.animation(Motion.lift)) { drag = (id, value.location, false) }
                    controller.cancelDrag = {
                        isEscaped = true
                        cancel(id, in: bounds)
                    }
                }
                show(drop(of: id, at: value.location, in: bounds), for: id, in: bounds)
            }
            .onEnded { value in
                guard !isEscaped else { return }
                land(id, on: drop(of: id, at: value.location, in: bounds), in: bounds)
            }
    }

    /// Where a split lands from a point: a tab in the strip, an edge of another canvas, or a window off every window.
    /// Anywhere else a drop changes nothing.
    private func drop(of id: UUID, at point: CGPoint, in bounds: CGRect) -> Drop? {
        guard bounds.contains(point) else {
            let pointer = NSEvent.mouseLocation
            return NSApp.windows.contains { $0.isVisible && $0.frame.contains(pointer) } ? nil : .window
        }
        if point.y < StripMotion.height { return .tab(tabIndex(at: point.x)) }
        return Self.edge(for: id, at: point, in: tab.tree, bounds: bounds).map { .edge($0.split, $0.edge) }
    }

    /// The edge of another split whose third of its canvas holds a point, where a drop would put the split `id`. An
    /// edge counts only if the drop there would change how the splits are arranged and would leave no split narrower
    /// or shorter than the least a divider leaves it, unless it already was.
    static func edge(for id: UUID, at point: CGPoint, in tree: SplitTree,
                     bounds: CGRect) -> (split: UUID, edge: SplitTree.Direction)? {
        // The canvases tile the tab with no gap between them, so crossing a divider never drops the slab.
        let tiles = SplitTree.Frames(splits: tree.frames(in: bounds, spacing: 0).splits.mapValues(belowStrip))
        guard let under = tiles.edge(at: point), under.split != id, let edge = under.edge else { return nil }
        var moved = tree
        moved.move(id, onto: under.split, at: edge)
        guard !moved.isArranged(like: tree) else { return nil }
        let before = tree.frames(in: bounds, spacing: spacing).splits.mapValues(belowStrip)
        let after = moved.frames(in: bounds, spacing: spacing).splits.mapValues(belowStrip)
        // A split that rounds a point smaller hasn't shrunk.
        let shrinks = after.contains { id, frame in
            guard let old = before[id] else { return false }
            return frame.width < minimum(on: .horizontal) && frame.width < old.width - 1
                || frame.height < minimum(on: .vertical) && frame.height < old.height - 1
        }
        return shrinks ? nil : (under.split, edge)
    }

    /// How many tabs sit before a point in the strip.
    private func tabIndex(at x: CGFloat) -> Int {
        let strip = controller.strip
        return window.tabs.count { tab in
            strip.rows.first { $0.id == tab.id }.map { strip.frame(of: $0).midX < x } ?? false
        }
    }

    /// Fades the slab in over the half of a canvas a drop would take, glides it between edges and fades it out
    /// where a drop takes no edge.
    private func show(_ drop: Drop?, for id: UUID, in bounds: CGRect) {
        guard case .edge(let target, let edge) = drop,
              let frame = tab.tree.frames(in: bounds, spacing: Self.spacing).splits[target] else {
            if slab != nil { withAnimation(.easeOut(duration: 0.12)) { slab = nil } }
            return
        }
        let half = SplitTree.half(of: Self.belowStrip(frame), toward: edge).insetBy(dx: 6, dy: 6)
        guard let current = slab, !current.isLanding else {
            return withAnimation(.easeOut(duration: 0.12)) { slab = ((slab?.id ?? 0) + 1, id, half, false) }
        }
        guard current.frame != half else { return }
        if reducesMotion {
            withAnimation(.easeInOut(duration: 0.15)) { slab = (current.id + 1, id, half, false) }
        } else {
            withAnimation(Motion.animation(Motion.glide)) { slab?.frame = half }
        }
    }

    private func land(_ id: UUID, on drop: Drop?, in bounds: CGRect) {
        guard let drop else { return cancel(id, in: bounds) }
        controller.cancelDrag = nil
        let frame = Self.belowStrip(tab.tree.frames(in: bounds, spacing: Self.spacing).splits[id] ?? bounds)
        withAnimation(.easeOut(duration: 0.1)) { drag = nil }
        if case .edge = drop, let landing = slab?.frame {
            // The slab grows the last of its inset to the split's edges as it fades.
            withAnimation(.easeOut(duration: 0.2)) {
                slab?.isLanding = true
                if !reducesMotion { slab?.frame = landing.insetBy(dx: -6, dy: -6) }
            } completion: {
                if slab?.isLanding == true { slab = nil }
            }
        } else if slab != nil {
            withAnimation(.easeOut(duration: 0.12)) { slab = nil }
        }
        switch drop {
        case .edge(let target, let edge):
            withAnimation(Motion.animation(Motion.settle)) { tab.move(id, onto: target, at: edge) }
            Workspace.shared.save()
        case .tab(let index):
            withAnimation(Motion.animation(Motion.settle)) {
                Workspace.shared.moveToNewTab(id, from: tab, in: window, at: index)
            }
        case .window:
            // The new window is the split's size with a strip of its own, and opens with its tab under the pointer.
            let size = CGSize(width: max(frame.width, 420), height: max(frame.height + StripMotion.height, 200))
            let pointer = NSEvent.mouseLocation
            let origin = CGPoint(x: pointer.x - StripMotion.tabsX - 24, y: pointer.y + StripMotion.height / 2 - size.height)
            withAnimation(Motion.animation(Motion.settle)) {
                Workspace.shared.moveToNewWindow(id, from: tab, frame: CGRect(origin: origin, size: size))
            }
        }
    }

    /// Flies the chip back into the split's handle, or fades it out with Reduce Motion.
    private func cancel(_ id: UUID, in bounds: CGRect) {
        controller.cancelDrag = nil
        if slab != nil { withAnimation(.easeOut(duration: 0.12)) { slab = nil } }
        let frame = Self.belowStrip(tab.tree.frames(in: bounds, spacing: Self.spacing).splits[id] ?? .zero)
        withAnimation(Motion.animation(Motion.settle)) {
            if !reducesMotion { drag?.location = CGPoint(x: frame.midX, y: frame.minY + SplitHandle.height / 2) }
            drag?.isReturning = true
        } completion: {
            if drag?.isReturning == true { drag = nil }
        }
    }

    /// The split a click at a point in a tab's bounds gives the keyboard to. A click in the strip is the strip's, and
    /// one on a divider's handle or where dividers meet moves them, so none of these focuses a split.
    static func split(at point: CGPoint, in tree: SplitTree, bounds: CGRect) -> UUID? {
        guard point.y >= StripMotion.height else { return nil }
        let frames = tree.frames(in: bounds, spacing: spacing)
        let onHandle = frames.dividers.contains { divider, frame in
            let reach = (DividerHandle.reach - spacing) / 2
            return frame.insetBy(dx: divider.axis == .horizontal ? -reach : 0,
                                 dy: divider.axis == .horizontal ? 0 : -reach).contains(point)
        }
        let onCorner = frames.corners.values.contains {
            abs(point.x - $0.x) <= CornerHandle.size / 2 && abs(point.y - $0.y) <= CornerHandle.size / 2
        }
        return onHandle || onCorner ? nil : frames.splits.first { $0.value.contains(point) }?.key
    }

    /// A divider's line where it runs below the strip, since the canvases beside it run on up under the strip.
    private static func belowStrip(_ frame: CGRect) -> CGRect {
        guard frame.minY < StripMotion.height else { return frame }
        return CGRect(x: frame.minX, y: StripMotion.height, width: frame.width,
                      height: max(0, frame.maxY - StripMotion.height))
    }

    /// A new split, which its divider uncovers from the trailing or bottom edge at its final size. With Reduce Motion
    /// it's there at once, since a canvas fading in would show the bare material behind it.
    private static func reveal(_ axis: SplitTree.Axis?, in size: CGSize) -> AnyTransition {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .identity }
        guard let axis else { return .opacity.animation(.easeInOut(duration: 0.15)) }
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
        case .terminal(let session):
            TerminalView(session, isActive: isActive, fontFamily: settings.family,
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

/// A split's handle, a pill at the top of its canvas inside the grid's padding, which a drag moves the split by. On the
/// focused split it takes the tab's tint.
private struct SplitHandle: View {
    let tab: Tab
    let split: Split
    let isHeld: Bool
    @Environment(\.colorScheme) private var scheme

    /// How far down the canvas the handle takes the pointer, which is the grid's padding, so it covers no cell.
    static let height: CGFloat = 10

    var body: some View {
        let isFocused = tab.focus == split.id
        Capsule()
            .fill(isFocused ? tab.tint?.color(scheme) ?? .accentColor : .primary.opacity(0.22))
            .frame(width: 36, height: 4)
            .frame(width: 64, height: Self.height)
            .contentShape(Rectangle())
            .pointerStyle(isHeld ? .grabActive : .grabIdle)
            .animation(.easeInOut(duration: 0.15), value: isFocused)
    }
}

/// The glass over the half of a canvas a drop would take, washed with the tab's tint as a selected tab is, with the
/// split's icon and title at its center, or its icon alone where the title doesn't fit.
private struct Slab: View {
    let split: Split
    let tint: Tint?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                SplitIcon(split: split, tint: tint, size: 20)
                Text(split.title)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
            }
            SplitIcon(split: split, tint: tint, size: 20)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill((tint?.color(scheme) ?? .clear).opacity(scheme == .dark ? 0.16 : 0.10)))
        .surface(shape)
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
    }
}

/// What a split moving by its handle shows under the pointer: the tab it would be in the strip, lifted onto its own
/// glass as a dragged tab is.
private struct SplitChip: View {
    let split: Split
    let tint: Tint?

    var body: some View {
        HStack(spacing: 6) {
            SplitIcon(split: split, tint: tint)
            Text(split.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .fadesOut()
        }
        .padding(.horizontal, 9)
        .frame(width: StripMotion.tabWidth, height: StripMotion.tabHeight, alignment: .leading)
        .background {
            ZStack {
                Color.clear.surface(Capsule())
                TabFill(to: tint)
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
    }
}

/// The line between two splits, which a drag moves and a double-click evens. While a drag holds it at an even division
/// it takes the accent color.
struct DividerHandle: View {
    let divider: SplitTree.Divider
    let length: CGFloat
    let isSnapped: Bool

    /// How wide the handle takes the pointer, centered on the line.
    static let reach: CGFloat = 9

    var body: some View {
        let isColumn = divider.axis == .horizontal
        let line: CGFloat = isSnapped ? 2 : 1
        Rectangle()
            .fill(isSnapped ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.separator))
            .frame(width: isColumn ? line : length, height: isColumn ? length : line)
            .frame(width: isColumn ? Self.reach : length, height: isColumn ? length : Self.reach)
            .contentShape(Rectangle())
            .pointerStyle(isColumn ? .columnResize : .rowResize)
    }
}

/// The square where a row's divider ends at a column's, which takes both: a drag moves every divider that meets there
/// and a double-click evens them.
struct CornerHandle: View {
    static let size: CGFloat = 15

    var body: some View {
        Color.clear
            .frame(width: Self.size, height: Self.size)
            .contentShape(Rectangle())
            .pointerStyle(.image(Image(nsImage: Self.pointer), hotSpot: .center))
    }

    /// Four arrows, black with a white edge as the system's resize pointers are.
    private static let pointer: NSImage = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        func arrows(_ color: NSColor) -> NSImage? {
            NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration.applying(.init(paletteColors: [color])))
        }
        guard let black = arrows(.black), let white = arrows(.white) else { return NSImage() }
        let size = NSSize(width: black.size.width + 4, height: black.size.height + 4)
        return NSImage(size: size, flipped: false) { rect in
            let symbol = NSRect(x: 2, y: 2, width: black.size.width, height: black.size.height)
            for dx in [-1.5, 0, 1.5] {
                for dy in [-1.5, 0, 1.5] where dx != 0 || dy != 0 {
                    white.draw(in: symbol.offsetBy(dx: dx, dy: dy))
                }
            }
            black.draw(in: symbol)
            return true
        }
    }()
}

private extension CGFloat {
    var nonzero: CGFloat? { self > 0 ? self : nil }
}
