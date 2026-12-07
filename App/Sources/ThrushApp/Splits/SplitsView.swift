import AppKit
import SwiftUI
import Thrush
import WebKit

/// A tab's splits in one flat stack keyed by split, each placed where its motion has it, so any change to the tree
/// moves splits and none of them leaves the hierarchy as it moves.
package struct SplitsView: View {
    let window: Window
    let tab: Tab
    /// Whether the tab shows. A hidden tab's terminals stay attached and draw nothing.
    let isActive: Bool
    let controller: WindowController

    package static let spacing: CGFloat = 1
    /// How near an even division a divider holds there.
    package static let snap: CGFloat = 8

    /// The grid's padding across and down a terminal's canvas, where it draws no cells.
    static let padding = CGSize(width: 24, height: 20)

    /// The least width or height a divider leaves a split, which is 20 columns or 4 rows of the default font with the
    /// grid's padding. A split along the top keeps its rows below the strip.
    package static func minimum(on axis: SplitTree.Axis) -> CGFloat {
        switch axis {
        case .horizontal: ceil(20 * columnWidth) + padding.width
        case .vertical: ceil(4 * 13 * 18 / 14) + padding.height
        }
    }

    private static let columnWidth = ("M" as NSString)
        .size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)]).width

    /// Whether a drag on a split's handle is under way, which goes back to false when a drag ends or is cancelled.
    @GestureState private var isMoving = false
    /// The dividers a person is dragging by a divider or a corner.
    @State private var resize: Resize?
    /// Whether a drag on a divider or corner is under way, which goes back to false when a drag ends or is cancelled.
    @GestureState private var isResizing = false
    /// Where the splits and dividers are and where they're going. The window keeps it, since a view that made its own
    /// would differ from the last one each time the window builds its tabs, and every hidden tab would run its body.
    private var motion: SplitsMotion { controller.motion(of: tab) }

    package var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let frames = tab.tree.frames(in: bounds, spacing: Self.spacing)
            let many = tab.splits.count > 1
            let _ = motion.follow(tab, in: bounds, animated: isActive && !tab.isResizing)
            ZStack(alignment: .topLeading) {
                ForEach(motion.canvases) { canvas in
                    // A new or moved split's grid holds its final size while its divider uncovers it, and a closing
                    // split or the empty canvas a moved one leaves keeps its place while its neighbors' dividers cross
                    // it, so each shows only part of where it lies.
                    let place = canvas.grid ?? canvas.frame.value
                    let shown = canvas.isClosing ? motion.uncovered(canvas) : canvas.frame.value
                    // A terminal's canvas reaches up under the strip and insets its grid by as much as the view that
                    // clips it lies under the strip, so the clip reaches the tab's top unless it hides the split's.
                    let top = place.minY < shown.minY ? shown.minY : bounds.minY
                    let isMaximized = tab.isMaximized && canvas.id == tab.focus && !canvas.isClosing
                    Group {
                        if let split = canvas.split {
                            SplitView(window: window, tab: tab, split: split, isActive: isActive, controller: controller)
                        } else {
                            // The place a moved split leaves lies over the window's material, so it draws only the
                            // theme's background, as an empty terminal does.
                            EmptyCanvas(covers: false)
                        }
                    }
                        .frame(width: place.width, height: place.height)
                        // What the maximized split covers isn't drawn through its glass.
                        .background { if motion.covering == canvas.id { WindowMaterial() } }
                        .overlay {
                            if canvas.isClosing, canvas.split != nil { EmptyCanvas().opacity(1 - canvas.ink.value) }
                        }
                        .padding(.leading, place.minX - shown.minX)
                        .padding(.top, place.minY - top)
                        .frame(width: shown.width, height: shown.maxY - top, alignment: .topLeading)
                        .clipped()
                        .padding(.leading, shown.minX)
                        .padding(.top, top)
                        // A maximized split's neighbors keep drawing under it, so they're current when it's restored.
                        .allowsHitTesting(!canvas.isClosing && (!tab.isMaximized || isMaximized))
                        .zIndex(motion.covering == canvas.id ? 2 : canvas.isClosing ? -1 : 0)
                }
                ForEach(motion.dividers.sorted { $0.value.target.minX + $0.value.target.minY
                    < $1.value.target.minX + $1.value.target.minY }, id: \.key) { divider, rect in
                    // A column's divider runs on up under the strip with the canvases beside it, while the strip
                    // keeps the pointer.
                    let frame = rect.value
                    let joins = frames.joins(divider)
                    let isColumn = divider.axis == .horizontal
                    let sides = (before: frames.split(beside: divider, toward: isColumn ? .left : .up),
                                 after: frames.split(beside: divider, toward: isColumn ? .right : .down))
                    DividerHandle(divider: divider, length: isColumn ? frame.height : frame.width,
                                  covered: isColumn ? Self.belowStrip(frame).minY - frame.minY : 0,
                                  joins: joins,
                                  isLit: motion.lit.contains(divider) || resize?.dividers.contains(divider) == true,
                                  isSnapped: resize?.snapped.contains(divider) == true,
                                  sides: isActive ? (sides.before.flatMap { tab.splits[$0] },
                                                     sides.after.flatMap { tab.splits[$0] }) : (nil, nil),
                                  tab: tab, controller: controller)
                        .onTapGesture(count: 2) { even([divider]) }
                        .gesture(resizing([divider], in: bounds))
                        .position(x: frame.midX, y: frame.midY)
                        .zIndex(1)
                        .allowsHitTesting(!tab.isMaximized)
                        // A maximized split covers its tab's dividers.
                        .accessibilityHidden(tab.isMaximized)
                    // Past an end that stops short, where the line doesn't run, the terminals beside it meet as a single
                    // canvas would, so the point between them takes the background of the one before. It comes in as
                    // the line fades, so the glass and the line fade out together.
                    let fills = fills(of: divider, at: rect.value)
                    ForEach(fills.indices, id: \.self) { index in
                        let fill = fills[index]
                        EmptyCanvas(isFocused: fill.split == tab.focus, covers: false)
                            .frame(width: fill.frame.width, height: fill.frame.height)
                            .mask(DividerHandle.strength(along: fill.along, of: frame, divider: divider, joins: joins,
                                                         inverted: true))
                            .position(x: fill.frame.midX, y: fill.frame.midY)
                            .allowsHitTesting(false)
                    }
                }
                ForEach(frames.corners.sorted { $0.value.x + $0.value.y < $1.value.x + $1.value.y }, id: \.key.id) {
                    corner, point in
                    CornerHandle()
                        .onTapGesture(count: 2) { even(corner.dividers) }
                        .gesture(resizing(corner.dividers, in: bounds))
                        .position(point)
                        .zIndex(1.2)
                        .allowsHitTesting(!tab.isMaximized)
                        // VoiceOver steps the dividers that meet here one at a time.
                        .accessibilityHidden(true)
                }
                if many {
                    ForEach(motion.canvases.filter { !$0.isClosing }) { canvas in
                        if let split = canvas.split {
                            let frame = Self.belowStrip(canvas.frame.value)
                            let isHeld = motion.held == split.id
                            SplitHandle(tab: tab, split: split, motion: motion, isHeld: isHeld)
                                .allowsHitTesting(!tab.isMaximized)
                                .gesture(moving(split))
                                // A press focuses the split, before it moves.
                                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
                                    if tab.focus != split.id { tab.focus = split.id }
                                })
                                .position(x: frame.midX, y: frame.minY + SplitHandle.height / 2)
                                // The handle rides its canvas, so a new split's divider uncovers it with the split.
                                .mask(alignment: .topLeading) {
                                    Rectangle().frame(width: frame.width, height: frame.height)
                                        .offset(x: frame.minX, y: frame.minY)
                                }
                                // A maximized split has nowhere to move, and one in hand is the chip.
                                .opacity(tab.isMaximized || isHeld ? 0 : 1)
                                .animation(.easeInOut(duration: 0.15), value: tab.isMaximized)
                                .zIndex(1.5)
                                .transition(.opacity.animation(.easeOut(duration: 0.1)))
                        }
                    }
                }
                if let slab = motion.slab {
                    Slab(split: slab.split, tint: tab.shownColor)
                        .frame(width: slab.frame.width, height: slab.frame.height)
                        .opacity(slab.isLanding ? 0 : 1)
                        .offset(x: slab.frame.minX, y: slab.frame.minY)
                        .id(slab.id)
                        .transition(Motion.reducesMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                        .zIndex(3)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // A divider lights under the pointer, and a split's handle shows near its top. A divider being dragged
            // keeps its light, and nothing else lights mid-drag.
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard !isResizing else { return }
                guard case .active(let point) = phase, many, !tab.isMaximized, controller.move == nil
                else { return hover(nil, lighting: []) }
                if let split = motion.canvases.first(where: { Self.handle(on: $0.frame.value).contains(point) }) {
                    return hover(split.id, lighting: [])
                }
                let lit = Self.dividers(at: point, in: frames)
                hover(lit.isEmpty ? handle(near: point) : nil, lighting: lit)
            }
            .onChange(of: tab.focus) { _, focus in motion.flash(focus) }
            .onAppear { motion.attach(to: controller.window?.contentView) }
            .onDisappear {
                letGo()
                motion.attach(to: nil)
                controller.release(motionOf: tab)
            }
            .onChange(of: isResizing) { _, isResizing in
                guard !isResizing else { return }
                resize = nil
                tab.isResizing = false
            }
            .onChange(of: isActive) { _, isActive in
                // A split can't be carried out of a tab that's no longer showing, so it goes back, and nothing can drop
                // into one.
                guard !isActive else { return }
                motion.hideSlab()
                if let move = controller.move, move.tab === tab, move.split != nil { move.cancel() }
            }
            .onChange(of: isMoving) { _, isMoving in
                // A drag that ends without a drop, as when its handle goes, puts the split back.
                if !isMoving { letGo() }
            }
        }
    }

    // MARK: Showing a split's handle

    /// How far down a split's canvas the pointer shows its handle, across its width: the padding the handle sits in
    /// and about a row and a half, so the handle is there before the pointer reaches it.
    private static let handleReach: CGFloat = 32

    /// The split whose top a pointer is near, whose handle it shows.
    private func handle(near point: CGPoint) -> UUID? {
        motion.canvases.first { canvas in
            let frame = Self.belowStrip(canvas.frame.value)
            return !canvas.isClosing && canvas.split != nil
                && CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: Self.handleReach).contains(point)
        }?.id
    }

    /// The dividers a pointer lights: every divider that meets at the square it's on, since a drag there moves them
    /// all, or the one whose reach it's in.
    static func dividers(at point: CGPoint, in frames: SplitTree.Frames) -> Set<SplitTree.Divider> {
        let square = CornerHandle.size / 2, reach = DividerHandle.reach / 2
        if let corner = frames.corners.first(where: { abs($0.value.x - point.x) <= square
            && abs($0.value.y - point.y) <= square }) {
            return Set(corner.key.dividers)
        }
        return Set(frames.dividers.filter { divider, frame in
            let line = belowStrip(frame)
            return divider.axis == .horizontal
                ? abs(line.midX - point.x) <= reach && (line.minY...line.maxY).contains(point.y)
                : abs(line.midY - point.y) <= reach && (line.minX...line.maxX).contains(point.x)
        }.keys)
    }

    /// Fades in what the pointer reaches over 0.1 s, and what it left out over 0.15 s.
    private func hover(_ handle: UUID?, lighting dividers: Set<SplitTree.Divider>) {
        if motion.hovered != handle {
            withAnimation(handle == nil ? .easeOut(duration: 0.15) : .easeIn(duration: 0.1)) { motion.hovered = handle }
        }
        if motion.lit != dividers {
            withAnimation(dividers.isEmpty ? .easeOut(duration: 0.15) : .easeIn(duration: 0.1)) { motion.lit = dividers }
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
                tab.isResizing = true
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
        for divider in dividers { tab.even(divider) }
        Workspace.shared.save()
    }

    /// How far to move a divider toward `direction`, in the fewest whole points, for `split` to show one column or row
    /// more or less with cells `cell` points in size, as ⌃⌘ and an arrow and VoiceOver move it. It's nil where a split's
    /// least size stops the divider first.
    static func step(_ divider: SplitTree.Divider, toward direction: SplitTree.Direction, resizing split: UUID,
                     cell: CGSize, in tree: SplitTree, bounds: CGRect) -> CGFloat? {
        let sign: CGFloat = direction == .right || direction == .down ? 1 : -1
        func count(_ tree: SplitTree) -> Int? {
            tree.frames(in: bounds, spacing: spacing).splits[split].map { cells(in: $0, on: divider.axis, cell: cell) }
        }
        guard let start = count(tree) else { return nil }
        var last = tree
        for distance in 1...Int(bounds.width + bounds.height) {
            var moved = tree
            moved.move(divider, by: sign * CGFloat(distance), in: bounds, spacing: spacing,
                       minimum: minimum(on: divider.axis), covered: StripMotion.height)
            // A divider that held still has reached a split's least size.
            if moved == last { return nil }
            if count(moved) != start { return sign * CGFloat(distance) }
            last = moved
        }
        return nil
    }

    /// How many columns or rows a terminal shows across a canvas `frame` with cells `cell` points in size, counting
    /// below the strip.
    static func cells(in frame: CGRect, on axis: SplitTree.Axis, cell: CGSize) -> Int {
        switch axis {
        case .horizontal: Int((frame.width - padding.width) / cell.width)
        case .vertical: Int((belowStrip(frame).height - padding.height) / cell.height)
        }
    }

    // MARK: Moving a split

    /// Takes a split in hand as the chip once its handle has moved 4 pt, and lands it where the pointer lets it go.
    private func moving(_ split: Split) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($isMoving) { _, isMoving, _ in isMoving = true }
            .onChanged { _ in
                if controller.move == nil { controller.move = Move(split, of: tab, from: controller) }
                controller.move?.drag(to: NSEvent.mouseLocation)
            }
            .onEnded { _ in
                guard let move = controller.move, move.tab === tab, move.split != nil else { return }
                controller.move = nil
                move.end()
            }
    }

    /// Puts back a split this tab's handle still holds once its drag has gone, as when the handle goes.
    private func letGo() {
        guard let move = controller.move, move.tab === tab, move.split != nil else { return }
        controller.move = nil
        move.cancel()
    }

    /// The edge of another split whose third of its canvas holds a point, where a drop would put the splits `item`
    /// arranges, which are a split of the tab or another tab's. An edge counts only if the drop there would change how
    /// the splits are arranged and would leave no split narrower or shorter than the least a divider leaves it, unless
    /// it already was.
    static func edge(for item: SplitTree, at point: CGPoint, in tree: SplitTree,
                     bounds: CGRect) -> (split: UUID, edge: SplitTree.Direction)? {
        // The canvases tile the tab with no gap between them, so crossing a divider never drops the slab.
        let tiles = SplitTree.Frames(splits: tree.frames(in: bounds, spacing: 0).splits.mapValues(belowStrip))
        guard let under = tiles.edge(at: point), !item.contains(under.split), let edge = under.edge else { return nil }
        var moved = tree
        moved.move(item, onto: under.split, at: edge)
        guard !moved.isArranged(like: tree) else { return nil }
        let before = tree.frames(in: bounds, spacing: spacing).splits.mapValues(belowStrip)
        let after = moved.frames(in: bounds, spacing: spacing).splits.mapValues(belowStrip)
        // A split that rounds a point smaller hasn't shrunk, and one from another tab had no size here.
        let shrinks = after.contains { id, frame in
            let old = before[id]?.size ?? CGSize(width: CGFloat.infinity, height: .infinity)
            return frame.width < minimum(on: .horizontal) && frame.width < old.width - 1
                || frame.height < minimum(on: .vertical) && frame.height < old.height - 1
        }
        return shrinks ? nil : (under.split, edge)
    }

    /// The point between canvases along a divider, beside each terminal before it, which fills it. `along` is where
    /// each part lies along the divider's line.
    private func fills(of divider: SplitTree.Divider,
                       at rect: CGRect) -> [(split: UUID, frame: CGRect, along: ClosedRange<CGFloat>)] {
        let isColumn = divider.axis == .horizontal
        return motion.canvases.compactMap { canvas in
            let frame = canvas.frame.value
            guard !canvas.isClosing, case .terminal = tab.splits[canvas.id]?.content,
                  abs((isColumn ? frame.maxX : frame.maxY) - (isColumn ? rect.minX : rect.minY)) < 0.5 else { return nil }
            let start = max(isColumn ? rect.minY : rect.minX, isColumn ? frame.minY : frame.minX)
            let end = min(isColumn ? rect.maxY : rect.maxX, isColumn ? frame.maxY : frame.maxX)
            guard start < end else { return nil }
            let origin = isColumn ? rect.minY : rect.minX
            return (canvas.id, isColumn ? CGRect(x: rect.minX, y: start, width: rect.width, height: end - start)
                        : CGRect(x: start, y: rect.minY, width: end - start, height: rect.height),
                    (start - origin)...(end - origin))
        }
    }

    /// Where a split's handle takes the pointer, at the top of its canvas below the strip.
    static func handle(on canvas: CGRect) -> CGRect {
        let frame = belowStrip(canvas)
        return CGRect(x: frame.midX - SplitHandle.width / 2, y: frame.minY, width: SplitHandle.width,
                      height: SplitHandle.height)
    }

    /// The part of a canvas or divider below the strip, where it takes the pointer, since it runs on up under the
    /// strip, which keeps the pointer to drag the window.
    static func belowStrip(_ frame: CGRect) -> CGRect {
        guard frame.minY < StripMotion.height else { return frame }
        return CGRect(x: frame.minX, y: StripMotion.height, width: frame.width,
                      height: max(0, frame.maxY - StripMotion.height))
    }
}

/// What a canvas with nothing in it shows: the theme's background, as an empty terminal draws it. One that covers
/// something draws the window's material under it too. It reads the settings itself, since a view holding them
/// differs from its last one each time its parent runs, and ``SplitsView`` would then run its body for every hidden
/// tab.
struct EmptyCanvas: View {
    var isFocused = false
    var covers = true
    private var settings = TerminalSettings()

    var body: some View {
        let theme = settings.theme(focused: isFocused)
        let background = Color(theme.palette.background)
            .animation(.easeInOut(duration: 0.15)) { $0.opacity(theme.backgroundOpacity) }
        if covers {
            // The canvas fades as one, so the material doesn't show through the background partway.
            ZStack {
                WindowMaterial()
                background
            }
            .compositingGroup()
        } else {
            background
        }
    }
}

/// What a split shows on an empty canvas while it can't show its terminal or page: the system's spinner while it
/// waits, or a symbol once it has failed, then its title, the reason and what a person can do. Nothing in it is
/// colored, since a split that waits or fails isn't an alarm.
struct Notice: View {
    /// The symbol a failure shows, or nil for the spinner while the split waits.
    var symbol: String?
    let title: String
    var reason: String?
    var action: (title: String, perform: () -> Void)?

    var body: some View {
        ZStack {
            EmptyCanvas()
            VStack(spacing: 0) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.top, 10)
                } else {
                    ProgressView().controlSize(.small)
                    Text(title)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                }
                if let reason {
                    Text(reason)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 360)
                        .padding(.top, 4)
                }
                if let action {
                    Button(action.title, action: action.perform)
                        .buttonStyle(.glass)
                        .padding(.top, 14)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
        }
        .font(.system(size: 13))
    }
}

/// A split's handle, a pill at the top of its canvas inside the grid's padding, which a drag moves the split by. It shows
/// while the pointer is near the top of its split and for a moment as focus moves to it, and on the focused split it
/// takes the tab's tint.
private struct SplitHandle: View {
    let tab: Tab
    let split: Split
    let motion: SplitsMotion
    let isHeld: Bool
    @Environment(\.colorScheme) private var scheme

    /// How far down the canvas the handle takes the pointer, which is the grid's padding, so it covers no cell.
    static let height: CGFloat = 10
    static let width: CGFloat = 64

    var body: some View {
        let isFocused = tab.focus == split.id
        Capsule()
            .fill(.primary.opacity(0.22))
            // Only the tint fades, since an animation of the handle would glide it with a split that moves as it
            // takes focus.
            .overlay {
                Capsule().fill(tab.shownColor?.color(scheme) ?? .accentColor)
                    .animation(.easeInOut(duration: 0.15)) { $0.opacity(isFocused ? 1 : 0) }
            }
            .frame(width: 36, height: 4)
            .opacity(motion.hovered == split.id || motion.flashed == split.id ? 1 : 0)
            .frame(width: Self.width, height: Self.height)
            .contentShape(Rectangle())
            .pointerStyle(isHeld ? .grabActive : .grabIdle)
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

/// The line between two splits, which a drag moves and a double-click evens. Under the pointer and through a drag a
/// 2 pt line lights over the hairline in the label color, and while a drag holds it at an even division it takes the
/// accent color. VoiceOver reads it as a stepper with the size of the terminals beside it, and steps it a column or row
/// of the split before it at a time.
struct DividerHandle: View {
    let divider: SplitTree.Divider
    let length: CGFloat
    /// How far a column's top runs under the strip, where it takes no pointer.
    let covered: CGFloat
    /// Whether its top or leading end and its bottom or trailing end meet another divider, where the line runs on to
    /// it. An end at the window's edge stops short and fades.
    let joins: (start: Bool, end: Bool)
    let isLit: Bool
    let isSnapped: Bool
    /// The first split on each side of the divider, which a hidden tab leaves out, so its terminals' sizes don't run
    /// this view.
    let sides: (before: Split?, after: Split?)
    let tab: Tab
    let controller: WindowController

    /// How wide the handle takes the pointer, centered on the line.
    static let reach: CGFloat = 9
    /// How far short of the window's edge the line stops, which is the margin the text keeps, and how long it takes to
    /// fade in from there.
    static let short: CGFloat = 12
    static let fade: CGFloat = 24

    var body: some View {
        let isColumn = divider.axis == .horizontal
        ZStack {
            line(.separator, width: 1)
            // The light fades in over the hairline rather than growing it, so no frame lands on half a pixel.
            line(isSnapped ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.4)), width: 2)
                .opacity(isLit || isSnapped ? 1 : 0)
        }
            .frame(width: isColumn ? Self.reach : length, height: isColumn ? length : Self.reach)
            .contentShape(Path(CGRect(x: 0, y: covered, width: isColumn ? Self.reach : length,
                                      height: max(0, (isColumn ? length : Self.reach) - covered))))
            .pointerStyle(isColumn ? .columnResize : .rowResize)
            // SwiftUI gives an adjustable action no role on the Mac, so a stepper stands in for VoiceOver.
            .accessibilityRepresentation {
                Stepper("Divider", onIncrement: { step(isColumn ? .right : .down) },
                        onDecrement: { step(isColumn ? .left : .up) })
            }
            .accessibilityValue(reading)
    }

    private func step(_ direction: SplitTree.Direction) {
        guard let split = sides.before?.id else { return }
        controller.step(divider, of: tab, resizing: split, toward: direction)
    }

    /// The size of each terminal beside the divider, such as “54 columns left, 32 columns right”.
    private var reading: String {
        let isColumn = divider.axis == .horizontal
        func size(_ split: Split?, _ side: String) -> String? {
            guard case .terminal(let client) = split?.content, let size = client.size else { return nil }
            return isColumn ? "\(size.columns) columns \(side)" : "\(size.rows) rows \(side)"
        }
        return [size(sides.before, isColumn ? "left" : "above"), size(sides.after, isColumn ? "right" : "below")]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// The line along the divider's length, which the hairline, the light and the snap all draw, so its ends are the
    /// same in every look. The pointer still takes the divider along its whole length below the strip.
    private func line(_ style: some ShapeStyle, width: CGFloat) -> some View {
        let isColumn = divider.axis == .horizontal
        return Rectangle()
            .fill(style)
            .frame(width: isColumn ? width : length, height: isColumn ? length : width)
            .mask(Self.strength(along: 0...length, of: length, isColumn: isColumn, joins: joins))
    }

    /// How strongly the line draws at a point `position` along a line of `length`: not at all within 12 pt of an end
    /// that stops short, rising evenly over the next 24 pt to full strength, and full at an end that joins another.
    static func strength(at position: CGFloat, of length: CGFloat, joins: (start: Bool, end: Bool)) -> CGFloat {
        func rise(_ distance: CGFloat) -> CGFloat { min(max((distance - short) / fade, 0), 1) }
        return min(joins.start ? 1 : rise(position), joins.end ? 1 : rise(length - position))
    }

    /// A mask over the part of a line `along` it, opaque as strongly as the line draws there, or as weakly when
    /// `inverted`, which is how much the canvas beside it fills the point between canvases.
    static func strength(along: ClosedRange<CGFloat>, of length: CGFloat, isColumn: Bool,
                         joins: (start: Bool, end: Bool), inverted: Bool = false) -> LinearGradient {
        let span = max(along.upperBound - along.lowerBound, 1)
        let bends = [0, short, short + fade, length - short - fade, length - short, length].filter(along.contains)
        let stops = Set(bends + [along.lowerBound, along.upperBound]).sorted().map { position in
            let strength = strength(at: position, of: length, joins: joins)
            return Gradient.Stop(color: .black.opacity(inverted ? 1 - strength : strength),
                                 location: (position - along.lowerBound) / span)
        }
        return LinearGradient(stops: stops, startPoint: isColumn ? .top : .leading, endPoint: isColumn ? .bottom : .trailing)
    }

    /// The same mask for a divider whose line is `line`.
    static func strength(along: ClosedRange<CGFloat>, of line: CGRect, divider: SplitTree.Divider,
                         joins: (start: Bool, end: Bool), inverted: Bool) -> LinearGradient {
        let isColumn = divider.axis == .horizontal
        return strength(along: along, of: isColumn ? line.height : line.width, isColumn: isColumn, joins: joins,
                        inverted: inverted)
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
