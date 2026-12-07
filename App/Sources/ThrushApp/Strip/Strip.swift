import AppKit
import SwiftUI
import Thrush
import WebKit

/// The window's one row of controls, on glass over the canvas: the window buttons, a capsule holding every tab, New
/// Tab, and at the trailing end what the selected tab offers and the palette's button. ``StripMotion`` says where
/// everything is, and an AppKit view over the row takes the pointer, so a press lands where tabs are going rather than
/// where they're drawn.
struct Strip: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController

    var body: some View {
        ZStack(alignment: .topLeading) {
            TabsCapsule(motion: motion)
            TabsLayer(motion: motion)
            LiftedTab(motion: motion)
            NewTabButton(window: window, motion: motion)
            PaletteButton(motion: motion, palette: controller.palette)
            StripControl(window: window, motion: motion)
            TrailingEnd(window: window, motion: motion, controller: controller)
        }
        // New Tab's list hangs below the row, so it's an overlay, which leaves the row's height as it is.
        .overlay(alignment: .topLeading) {
            if motion.showsNewTabList {
                NewTabList(window: window, motion: motion, controller: controller)
                    .padding(.leading, NewTabList.x(in: motion))
                    .padding(.top, NewTabList.y)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: motion.showsNewTabList)
        .coordinateSpace(.named(Strip.space))
        // The window's view gives the strip a new width before SwiftUI lays the window out for it, so this follows
        // only the window's tabs.
        .onChange(of: Layout(window: window), initial: true) { motion.sync(width: motion.width) }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: StripMotion.height)
    }

    nonisolated static let space = "Strip"

    /// What the strip lays out from, besides its width.
    private struct Layout: Equatable {
        let tabs: [UUID]
        let pinned: [Bool]
        let selection: UUID
        let isLocating: Bool

        @MainActor init(window: Window) {
            tabs = window.tabs.map(\.id)
            pinned = window.tabs.map(\.isPinned)
            selection = window.selection
            isLocating = window.isLocating
        }
    }
}

/// The glass the tabs sit in, which wraps them as they come and go. Narrower than its height, which only an emptied
/// capsule gets, it fades with its width, so its last frames show no stray rims.
private struct TabsCapsule: View {
    let motion: StripMotion

    var body: some View {
        Color.clear
            .frame(width: motion.capsuleWidth, height: StripMotion.capsuleHeight)
            .surface(Capsule())
            .opacity(min(1, motion.capsuleWidth / StripMotion.capsuleHeight))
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
        // The title field of a tab being renamed takes its own clicks, which the strip's control lets through.
        .allowsHitTesting(motion.window.renaming != nil)
    }
}

/// The selected tab's brighter fill, washed with its tint, which glides between tabs. A window's only tab has none, and
/// it fades in as a second tab opens.
private struct SelectionFill: View {
    let motion: StripMotion

    var body: some View {
        let selected = motion.slots.first { $0.id == motion.selection }
        let hidden = motion.lifted != nil && motion.lifted == motion.selection
        TabFill(from: motion.washFrom, to: selected?.tab.shownColor, wash: motion.wash.value)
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

/// One tab where the strip has it, with a faint fill under the pointer. While a person renames it, its title is a field
/// and an accent ring goes around it, as around the location field.
private struct TabSlot: View {
    let slot: StripMotion.Slot
    let motion: StripMotion

    var body: some View {
        let isSelected = motion.looksSelected(slot)
        let isHovered = motion.hover == slot.id
        let isRenaming = motion.window.renaming == slot.id && !slot.isPinned
        TabLabel(tab: slot.tab, isPinned: slot.isPinned, isSelected: isSelected,
                 showsClose: isHovered && motion.canClose(slot) && !isRenaming, isRenaming: isRenaming,
                 shortcut: motion.shortcut(slot))
            .frame(width: max(0, slot.fadeWidth ?? slot.width.value), height: StripMotion.tabHeight,
                   alignment: slot.isPinned ? .center : .leading)
            .background { if isHovered && !isSelected { Capsule().fill(.primary.opacity(0.07)) } }
            .clipShape(Capsule())
            .overlay {
                if isRenaming { Capsule().stroke(Color.accentColor.opacity(0.75), lineWidth: 3).padding(-1.5) }
            }
            .opacity(slot.ink.value * (motion.lifted == slot.id ? 0 : 1))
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
                .offset(x: first.x.value - StripMotion.tabSpacing - (StripMotion.hairline + 1) / 2 + 0.5, y: 7)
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
            Chip(tint: slot.tab.shownColor, width: slot.width.value, alignment: slot.isPinned ? .center : .leading, lift: lift) {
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

/// What a tab shows: its icon or mark, its title, which fades out at its end when it doesn't fit, and the number ⌘
/// selects it with at its trailing end, or the field that renames it.
struct TabLabel: View {
    let tab: Tab
    let isPinned: Bool
    let isSelected: Bool
    let showsClose: Bool
    var isRenaming = false
    var shortcut: Int?

    var body: some View {
        HStack(spacing: 6) {
            icon
            if isRenaming {
                TitleField(tab: tab)
            } else if !isPinned {
                title.fadesOut()
                    .frame(maxWidth: shortcut == nil ? nil : .infinity, alignment: .leading)
                if tab.isMaximized {
                    Image(systemName: Symbol.maximize)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if let shortcut {
                    // The menu bar reads it, so VoiceOver hears it there.
                    Text("⌘\(shortcut)")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, isPinned ? 0 : 9)
    }

    private var title: some View {
        Text(tab.shownTitle)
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

/// A tab's icon, as the strip and the palette show it: a program's progress, a mark, a dot when output arrived unseen,
/// or its focused split's kind.
struct TabIcon: View {
    let tab: Tab
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if case .terminal(let client) = tab.focused.content, let progress = client.progress {
            ProgressRing(progress: progress, tint: tab.shownColor?.color(scheme) ?? .accentColor)
        } else {
            let unseen = tab.hasUnseenOutput
            let mark = tab.mark
            ZStack {
                if let mark {
                    MarkIcon(mark: mark).id(mark)
                } else if unseen {
                    ActivityDot(tint: tab.shownColor?.color(scheme) ?? .accentColor)
                } else {
                    SplitIcon(split: tab.focused, tint: tab.shownColor)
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

/// The mark of output that arrived in a tab nobody was looking at, a plain dot in the tint in its icon's place, as an
/// unread message has. It grows in as it arrives, or fades in with Reduce Motion.
private struct ActivityDot: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        Circle()
            .fill(tint)
            .frame(width: 7, height: 7)
            .frame(width: 16, height: 16)
            .accessibilityLabel("Activity")
            .accessibilityAddTraits(.isImage)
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

/// New Tab, two buttons in one glass capsule that follows the tabs' trailing edge, as a toolbar button with an action
/// and a menu is: `plus` opens a terminal, and the chevron opens New Tab's list. Neither is a control or takes focus,
/// because any control in the strip has the window rebuild its key view loop on every frame of a resize. The strip's
/// control takes their clicks, and their actions do what a button's would.
private struct NewTabButton: View {
    let window: Window
    let motion: StripMotion

    var body: some View {
        let hovered = motion.hoveredButton
        HStack(spacing: 0) {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: StripMotion.capsuleHeight)
                .background { if hovered == .newTab { HoverFill() } }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .background { if hovered == .newTabList || motion.showsNewTabList { HoverFill() } }
        }
        .frame(width: StripMotion.newTabWidth, height: StripMotion.capsuleHeight)
        // The line after the pinned tabs, which says the halves do different things.
        .overlay(alignment: .leading) {
            Capsule()
                .fill(.primary.opacity(0.14))
                .frame(width: 1, height: 16)
                .offset(x: StripMotion.capsuleHeight - 0.5)
        }
        .surface(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New Tab")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Workspace.shared.newTab(in: window) }
        .accessibilityAction(.showMenu) { motion.showsNewTabList = true }
        .offset(x: motion.newTabX, y: StripMotion.capsuleY)
    }
}

/// The palette's button, a glass circle that holds the row's trailing corner on every tab, so the hand learns where it
/// is. It opens the palette and closes it, and holds a selected tab's fill while the palette is open. The strip's
/// control takes its clicks, as New Tab's.
private struct PaletteButton: View {
    let motion: StripMotion
    let palette: Palette

    var body: some View {
        Image(systemName: Symbol.palette)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .frame(width: StripMotion.capsuleHeight, height: StripMotion.capsuleHeight)
            .background {
                if palette.isOpen {
                    TabFill().padding(4)
                } else if motion.hoveredButton == .palette {
                    HoverFill()
                }
            }
            .surface(Circle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Command Palette")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { palette.toggle() }
            .padding(.trailing, StripMotion.spacing)
            .padding(.top, StripMotion.capsuleY)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// A hovered tab's faint fill, 4 pt inside one of the strip's buttons as a tab is inside the capsule.
private struct HoverFill: View {
    var body: some View { Capsule().fill(.primary.opacity(0.07)).padding(4) }
}

/// A page's icon with rounded corners, or a globe until it has one.
struct PageIcon: View {
    let page: Page
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let icon = page.icon {
                // A square favicon with a background of its own would read as a block on the glass.
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5 * size / 16, style: .continuous))
            } else {
                Image(systemName: "globe").font(.system(size: 12.5 * size / 16, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - The pointer
