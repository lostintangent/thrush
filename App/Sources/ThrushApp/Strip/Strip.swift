import AppKit
import SwiftUI
import Thrush
import WebKit

/// The window's one row of controls, on glass over the canvas: the window buttons, a capsule holding every tab, New
/// Tab, and at the trailing end what the selected tab offers. ``StripMotion`` says where everything is, and an AppKit
/// view over the row takes the pointer, so a press lands where tabs are going rather than where they're drawn.
struct Strip: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                TabsCapsule(motion: motion)
                TabsLayer(motion: motion)
                LiftedTab(motion: motion)
                StripControl(window: window, motion: motion)
                NewTabButton(window: window, motion: motion)
                TrailingEnd(window: window, motion: motion, controller: controller)
            }
            .coordinateSpace(.named(Strip.space))
            .onChange(of: Layout(window: window, width: proxy.size.width), initial: true) { _, layout in
                motion.sync(width: layout.width)
            }
        }
        .frame(height: StripMotion.height)
    }

    nonisolated static let space = "Strip"

    /// What the strip lays out from.
    private struct Layout: Equatable {
        let tabs: [UUID]
        let pinned: [Bool]
        let selection: UUID
        let width: Double

        @MainActor init(window: Window, width: Double) {
            tabs = window.tabs.map(\.id)
            pinned = window.tabs.map(\.isPinned)
            selection = window.selection
            self.width = width
        }
    }
}

/// The glass the tabs sit in, which wraps them as they come and go.
private struct TabsCapsule: View {
    let motion: StripMotion

    var body: some View {
        Color.clear
            .frame(width: motion.capsuleWidth, height: StripMotion.capsuleHeight)
            .surface(Capsule())
            .offset(x: StripMotion.capsuleX, y: StripMotion.capsuleY)
    }
}

/// Every tab and the selection, clipped to the capsule, with a fade at an end the tabs scroll past.
private struct TabsLayer: View {
    let motion: StripMotion

    var body: some View {
        let scroll = motion.scroll.value
        ZStack(alignment: .topLeading) {
            SelectionFill(motion: motion)
            ForEach(motion.slots) { slot in
                TabSlot(slot: slot, motion: motion)
            }
            PinnedHairline(motion: motion)
        }
        .offset(x: -scroll)
        .padding(StripMotion.inset)
        .frame(width: motion.capsuleWidth, height: StripMotion.capsuleHeight, alignment: .topLeading)
        .clipShape(Capsule())
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: scroll > 0.5 ? 16 : 0)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: scroll < motion.scrollLimit - 0.5 ? 16 : 0)
            }
        }
        .offset(x: StripMotion.capsuleX, y: StripMotion.capsuleY)
        .allowsHitTesting(false)
    }
}

/// The selected tab's brighter fill, washed with its tint, which glides between tabs. A window's only tab has none, and
/// it fades in as a second tab opens.
private struct SelectionFill: View {
    let motion: StripMotion

    var body: some View {
        let selected = motion.slots.first { $0.id == motion.selection }
        let hidden = motion.lifted != nil && motion.lifted == motion.selection
        TabFill(from: motion.washFrom, to: selected?.tab.tint, wash: motion.wash.value)
            .animation(.easeInOut(duration: 0.15)) { $0.opacity(motion.hasOneTab ? 0 : 1) }
            .frame(width: max(0, motion.selectionWidth.value), height: StripMotion.tabHeight)
            .offset(x: motion.selectionX.value)
            .opacity(selected == nil || hidden ? 0 : 1)
    }
}

/// The fill of a selected tab: white inside the glass, as a segmented control's selected segment, washed with a tint.
struct TabFill: View {
    var from: Tint?
    var to: Tint?
    var wash = 1.0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let strength = dark ? 0.16 : 0.10
        Capsule()
            .fill(.white.opacity(dark ? 0.17 : 0.92))
            .overlay(Capsule().fill((from?.color(scheme) ?? .clear).opacity(strength * (1 - wash))))
            .overlay(Capsule().fill((to?.color(scheme) ?? .clear).opacity(strength * wash)))
            .overlay(Capsule().strokeBorder(.black.opacity(dark ? 0 : 0.07), lineWidth: 0.5))
            .shadow(color: .black.opacity(dark ? 0.25 : 0.16), radius: dark ? 1.5 : 2, y: dark ? 0.5 : 1)
    }
}

/// One tab where the strip has it, with a faint fill under the pointer.
private struct TabSlot: View {
    let slot: StripMotion.Slot
    let motion: StripMotion

    var body: some View {
        let isSelected = motion.selection == slot.id
        let isHovered = motion.hover == slot.id
        TabLabel(tab: slot.tab, isPinned: slot.isPinned, isSelected: isSelected,
                 showsClose: isHovered && motion.canClose(slot))
            .frame(width: max(0, slot.fadeWidth ?? slot.width.value), height: StripMotion.tabHeight,
                   alignment: slot.isPinned ? .center : .leading)
            .background { if isHovered && !isSelected { Capsule().fill(.primary.opacity(0.07)) } }
            .clipShape(Capsule())
            .opacity(slot.ink.value * (motion.lifted == slot.id ? 0 : 1))
            .animation(.easeInOut(duration: 0.15)) { $0.opacity(motion.isUnderField(motion.frame(of: slot)) ? 0 : 1) }
            .offset(x: slot.x.value)
    }
}

/// The line between the pinned tabs and the rest.
private struct PinnedHairline: View {
    let motion: StripMotion

    var body: some View {
        let slots = motion.slots.filter { !$0.isClosing }
        if slots.first?.isPinned == true, let first = slots.first(where: { !$0.isPinned }) {
            Capsule()
                .fill(.primary.opacity(0.14))
                .frame(width: 1, height: 14)
                .offset(x: first.x.value - StripMotion.gap - (StripMotion.hairline + 1) / 2 + 0.5, y: 7)
        }
    }
}

/// A dragged tab, lifted over the strip.
private struct LiftedTab: View {
    let motion: StripMotion

    var body: some View {
        if let id = motion.lifted, let slot = motion.slots.first(where: { $0.id == id }) {
            let lift = motion.lift.value
            let x = motion.held == id ? motion.heldX : slot.x.value
            Chip(tint: slot.tab.tint, width: slot.width.value, alignment: slot.isPinned ? .center : .leading, lift: lift) {
                TabLabel(tab: slot.tab, isPinned: slot.isPinned, isSelected: true, showsClose: false)
            }
            .scaleEffect(Motion.reducesMotion ? 1 : 1 + 0.04 * lift)
            .offset(x: StripMotion.tabsX + x - motion.scroll.value, y: StripMotion.tabsY)
            .allowsHitTesting(false)
        }
    }
}

/// A tab or split in hand, lifted onto its own glass as it leaves its place, so what it passes doesn't show through.
struct Chip<Label: View>: View {
    let tint: Tint?
    var width = StripMotion.tabWidth
    var alignment = Alignment.leading
    /// How far it has lifted, from 0 in its place to 1 in hand.
    var lift = 1.0
    @ViewBuilder let label: Label

    var body: some View {
        label
            .frame(width: width, height: StripMotion.tabHeight, alignment: alignment)
            .background {
                ZStack {
                    Color.clear.surface(Capsule()).opacity(lift)
                    TabFill(to: tint)
                }
            }
            .shadow(color: .black.opacity(0.28 * lift), radius: 10, y: 5)
    }
}

/// What a tab shows: its icon or mark, and its title, which fades out at its end when it doesn't fit.
struct TabLabel: View {
    let tab: Tab
    let isPinned: Bool
    let isSelected: Bool
    let showsClose: Bool

    var body: some View {
        HStack(spacing: 6) {
            icon
            if !isPinned {
                title.fadesOut()
                if tab.isZoomed {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, isPinned ? 0 : 9)
    }

    private var title: some View {
        Text(tab.title)
            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
            .lineLimit(1)
            .foregroundStyle(isSelected ? .primary : .secondary)
    }

    @ViewBuilder private var icon: some View {
        if showsClose {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.primary.opacity(0.8))
                .frame(width: 16, height: 16)
                .background(Circle().fill(.primary.opacity(0.12)))
        } else {
            TabIcon(tab: tab)
        }
    }
}

/// A tab's icon, as the strip and the palette show it: a program's progress, a mark, or its focused split's kind with
/// a dot when output arrived unseen.
struct TabIcon: View {
    let tab: Tab
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if case .terminal(let client) = tab.focused.content, let progress = client.progress {
            ProgressRing(progress: progress, tint: tab.tint?.color(scheme) ?? .accentColor)
        } else {
            let unseen = tab.hasUnseenOutput
            let mark = tab.mark
            ZStack {
                if let mark {
                    MarkIcon(mark: mark).id(mark)
                } else {
                    SplitIcon(split: tab.focused, tint: tab.tint)
                        .overlay(alignment: .topTrailing) {
                            if unseen { ActivityDot(tint: tab.tint?.color(scheme) ?? .accentColor) }
                        }
                }
            }
            .animation(.easeOut(duration: 0.2), value: unseen)
            .animation(.easeOut(duration: 0.2), value: mark)
        }
    }
}

/// What happened in a tab nobody was looking at, in its icon's place: a failed command, the bell or a long command that
/// finished. It grows in as it arrives, and a bell swings twice. With Reduce Motion it fades in and the bell holds still.
private struct MarkIcon: View {
    let mark: Split.Mark
    @State private var swings = 0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let (symbol, tint, label): (String, Tint, String) = switch mark {
        case .failed: ("exclamationmark.circle.fill", .red, "Failed")
        case .bell: ("bell.fill", .yellow, "Bell")
        case .finished: ("checkmark.circle.fill", .green, "Finished")
        }
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint.color(scheme))
            .keyframeAnimator(initialValue: 0.0, trigger: swings) { view, angle in
                view.rotationEffect(.degrees(angle), anchor: .top)
            } keyframes: { _ in
                // 12° each way twice in 0.4 s.
                CubicKeyframe(12, duration: 0.08)
                CubicKeyframe(-12, duration: 0.08)
                CubicKeyframe(12, duration: 0.08)
                CubicKeyframe(-12, duration: 0.08)
                CubicKeyframe(0, duration: 0.08)
            }
            .frame(width: 16, height: 16)
            .accessibilityLabel(label)
            .transition(reducesMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            .onAppear { if mark == .bell, !reducesMotion { swings += 1 } }
    }
}

/// A split's kind: a prompt in its tab's tint for a terminal, or a globe for a page.
struct SplitIcon: View {
    let split: Split
    let tint: Tint?
    /// The icon's side, which its symbol scales with.
    var size: CGFloat = 16
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch split.content {
        case .terminal:
            Image(systemName: "chevron.right")
                .font(.system(size: 10.5 * size / 16, weight: .heavy))
                .foregroundStyle(tint.map { AnyShapeStyle($0.color(scheme)) } ?? AnyShapeStyle(.secondary))
                .frame(width: size, height: size)
        case .page(let page):
            PageIcon(page: page, size: size)
        }
    }
}

extension View {
    /// Shows a line of text whole, or fades it out at its end where it doesn't fit.
    func fadesOut() -> some View {
        ViewThatFits(in: .horizontal) {
            fixedSize()
            fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
        }
    }
}

/// The mark of output that arrived in a tab nobody was looking at, a dot at its icon's corner that grows in as it
/// arrives, or fades in with Reduce Motion.
private struct ActivityDot: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let theme = Gallery.shared.inUse.original(scheme)
        Circle()
            .fill(tint)
            .frame(width: 6, height: 6)
            .overlay(Circle().stroke(Color(theme.palette.background).opacity(0.9), lineWidth: 1.5))
            .offset(x: 2.5, y: -2)
            .transition(reducesMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
    }
}

/// A program's progress as a 12 pt ring that fills clockwise, red for an error and turning while indeterminate.
private struct ProgressRing: View {
    let progress: TerminalProgress
    let tint: Color
    @State private var turns = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let red = Tint.red.color(scheme)
        let indeterminate = progress.state == .indeterminate
        let spins = indeterminate && !reducesMotion
        ZStack {
            Circle().stroke(.primary.opacity(0.16), lineWidth: 2)
            Circle()
                .trim(from: 0, to: indeterminate ? 0.3 : Double(progress.percent) / 100)
                .stroke(progress.state == .error ? red : tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90 + (spins && turns ? 360 : 0)))
                .animation(spins ? .linear(duration: 1).repeatForever(autoreverses: false) : nil, value: turns)
        }
        .frame(width: 12, height: 12)
        .frame(width: 16, height: 16)
        .opacity(progress.state == .paused ? 0.5 : 1)
        // A ring that turns indeterminate after it appeared starts turning then.
        .onChange(of: spins, initial: true) { _, spins in turns = spins }
    }
}

/// New Tab, a glass circle that follows the capsule's trailing edge. A click opens a terminal, and holding it or a
/// secondary click shows what else a tab can be, as a toolbar button with a menu does.
private struct NewTabButton: View {
    let window: Window
    let motion: StripMotion

    var body: some View {
        let isCovered = motion.isUnderField(motion.newTabFrame)
        Menu {
            items
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .frame(width: StripMotion.newTabSize, height: StripMotion.newTabSize)
                .contentShape(Circle())
        } primaryAction: {
            Workspace.shared.newTab(in: window)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.primary.opacity(0.85))
        .surface(Circle(), interactive: true)
        .focusable(false)
        .accessibilityLabel("New Tab")
        .help("New Tab. Hold for more")
        .contextMenu { items }
        .animation(.easeInOut(duration: 0.15)) { $0.opacity(isCovered ? 0 : 1) }
        .allowsHitTesting(!isCovered)
        .offset(x: motion.newTabX, y: StripMotion.capsuleY)
    }

    @ViewBuilder private var items: some View {
        let workspace = Workspace.shared
        Button("New Terminal Tab", systemImage: Symbol.newTab) { workspace.newTab(in: window) }
        Button("Open Location", systemImage: Symbol.openLocation) { window.isLocating = true }
        ForEach([("Favorites", workspace.favorites), ("Recents", workspace.lastOpened)].filter { !$0.1.isEmpty },
                id: \.0) { title, locations in
            Section(title) {
                ForEach(locations, id: \.url) { location in
                    Button(location.text, systemImage: Symbol.of(location)) {
                        workspace.open(location, in: window)
                    }
                }
            }
        }
    }
}

/// A page's icon, or a globe until it has one.
struct PageIcon: View {
    let page: Page
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let icon = page.icon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "globe").font(.system(size: 12.5 * size / 16, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - The pointer
