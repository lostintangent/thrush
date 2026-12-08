import AppKit
import SwiftUI
import Thrush
import WebKit

/// The window's one row of controls, on glass over the canvas: the window buttons, a capsule holding every tab, New
/// Tab, and at the trailing end what the selected tab offers and the corner's capsule of Settings and the palette.
/// ``StripMotion`` says where everything is, and an AppKit view over the row takes the pointer, so a press lands where
/// tabs are going rather than where they're drawn.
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
            CornerButton(motion: motion, controller: controller)
            StripControl(window: window, motion: motion)
            TrailingEnd(window: window, motion: motion, controller: controller)
        }
        // New Tab's list and Settings hang below the row, so they're overlays, which leave the row's height as it is.
        .overlay(alignment: .topLeading) {
            if motion.showsNewTabList {
                NewTabList(window: window, motion: motion, controller: controller)
                    .padding(.leading, NewTabList.x(in: motion))
                    .padding(.top, NewTabList.y)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topLeading) {
            if motion.showsSettings {
                SettingsList(motion: motion, controller: controller)
                    .padding(.leading, SettingsList.x(in: motion))
                    .padding(.top, NewTabList.y)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: motion.showsNewTabList)
        .animation(.easeOut(duration: 0.12), value: motion.showsSettings)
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
                 shortcut: motion.shortcut(slot), isHovered: isHovered, circlesSound: isHovered && motion.hoversSound)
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

/// What a tab shows: its icon or mark, its title, which fades out at its end when it doesn't fit, its sound, and the
/// number ⌘ selects it with at its trailing end, or the field that renames it. A pinned tab shows its icon alone, and
/// its sound in the icon's place when no mark has it.
struct TabLabel: View {
    let tab: Tab
    let isPinned: Bool
    let isSelected: Bool
    let showsClose: Bool
    var isRenaming = false
    var shortcut: Int?
    var isHovered = false
    /// Whether the pointer is on the sound button, which shows its circle.
    var circlesSound = false
    /// Whether the sound stopped under 2.4 s ago, which leaves the bars as dots, so the quiet between two songs never
    /// blinks them away.
    @State private var lingers = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let showsSound = tab.isPlayingSound || tab.isMuted || lingers
        HStack(spacing: 6) {
            icon(showsSound: isPinned && showsSound)
            if isRenaming {
                TitleField(tab: tab)
            } else if !isPinned {
                title.fadesOut()
                    .frame(maxWidth: shortcut == nil && !showsSound ? nil : .infinity, alignment: .leading)
                if tab.isMaximized {
                    Image(systemName: Symbol.maximize)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if showsSound {
                    SoundMark(tab: tab, isEmphasized: isSelected || isHovered)
                        .background {
                            if circlesSound { Circle().fill(.primary.opacity(0.12)).frame(width: 22, height: 22) }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tab.offersMute ? "Mute Tab" : "Unmute Tab")
                        .accessibilityValue(tab.soundState)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { Workspace.shared.toggleMute(tab) }
                        .transition(.opacity)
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
        // Muting and unmuting cross-fade, and a tab that plays nothing as it unmutes fades its symbol out alone.
        .animation(.easeOut(duration: 0.15), value: tab.isMuted)
        .onChange(of: tab.isPlayingSound) { played, plays in
            if played, !plays, !tab.isMuted { lingers = true }
        }
        .task(id: lingers && !tab.isPlayingSound) {
            guard lingers, !tab.isPlayingSound else { return }
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: reducesMotion ? 0.15 : 0.25)) { lingers = false }
        }
    }

    private var title: some View {
        Text(tab.shownTitle)
            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
            .lineLimit(1)
            .foregroundStyle(isSelected ? .primary : .secondary)
    }

    @ViewBuilder private func icon(showsSound: Bool) -> some View {
        if showsClose {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.primary.opacity(0.8))
                .frame(width: 16, height: 16)
                .background(Circle().fill(.primary.opacity(0.12)))
        } else {
            TabIcon(tab: tab, showsSound: showsSound, isEmphasized: isSelected || isHovered)
        }
    }
}

/// A tab's icon, as the strip and the palette show it: a program's progress, a mark, a dot when output arrived unseen,
/// a pinned tab's sound, or its focused split's kind.
struct TabIcon: View {
    let tab: Tab
    var showsSound = false
    /// Whether the muted symbol takes the label color, on the selected tab and under the pointer.
    var isEmphasized = false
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
                } else if showsSound {
                    SoundMark(tab: tab, isEmphasized: isEmphasized)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tab.soundState)
                        .accessibilityAddTraits(.isImage)
                } else {
                    SplitIcon(split: tab.focused, tint: tab.shownColor)
                }
            }
            .animation(.easeOut(duration: 0.2), value: unseen)
            .animation(.easeOut(duration: 0.2), value: mark)
            .animation(.easeOut(duration: 0.2), value: showsSound)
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

/// A tab's sound in a 16 pt square: four bars in its tint while a page in it plays, which ease down to dots as the
/// sound stops, or `speaker.slash.fill` while it's muted. The bars cross-fade with the symbol, and the square fades in
/// as it arrives.
private struct SoundMark: View {
    let tab: Tab
    /// Whether the muted symbol takes the label color, on the selected tab and under the pointer.
    let isEmphasized: Bool
    @State private var isShown = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let isPlaying = tab.isPlayingSound
        let isMuted = !isPlaying && tab.isMuted
        ZStack {
            SoundBars(isPlaying: isPlaying, isMuted: isMuted, color: tab.shownColor?.color(scheme) ?? .accentColor,
                      reducesMotion: reducesMotion)
                .frame(width: 16, height: 16)
                .opacity(isMuted ? 0 : 1)
            Image(systemName: "speaker.slash.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEmphasized ? AnyShapeStyle(.primary.opacity(0.85)) : AnyShapeStyle(.secondary))
                .opacity(isMuted ? 1 : 0)
        }
        .frame(width: 16, height: 16)
        .opacity(isShown ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: reducesMotion ? 0.15 : 0.2)) { isShown = true } }
    }
}

/// Four bars that Core Animation keeps moving while a tab's sound plays, so the app draws no frames of its own for as
/// long as the music lasts. Each grows from its middle and swings between a low and a high of its own, no two in the
/// same time, since WebKit says only whether a page plays, never how loud.
private struct SoundBars: NSViewRepresentable {
    let isPlaying: Bool
    /// Whether the sound stopped because the tab was muted, which drops the bars faster.
    let isMuted: Bool
    let color: Color
    let reducesMotion: Bool

    func makeNSView(context: Context) -> Bars { Bars() }

    func updateNSView(_ bars: Bars, context: Context) {
        bars.color = NSColor(color)
        bars.play(isPlaying, muted: isMuted, reducesMotion: reducesMotion)
    }

    final class Bars: NSView {
        /// Each bar's low and high in points, and how long it takes to swing from one to the other.
        private static let swings: [(low: Double, high: Double, duration: Double)] = [
            (5, 11, 0.36), (7, 14, 0.48), (5, 12, 0.42), (4, 9, 0.54),
        ]
        /// Where the bars stand with Reduce Motion.
        private static let still: [Double] = [7, 13, 9, 5]
        /// A bar's width, which is its height as a dot.
        private static let width = 2.5
        private static let gap = 1.5
        private let bars = (0..<4).map { _ in CALayer() }
        private var isPlaying: Bool?
        private var reducesMotion = false
        var color = NSColor.controlAccentColor {
            didSet { if color != oldValue { needsDisplay = true } }
        }

        init() {
            super.init(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
            wantsLayer = true
            for bar in bars {
                bar.bounds = CGRect(x: 0, y: 0, width: Self.width, height: Self.width)
                bar.cornerRadius = Self.width / 2
                layer?.addSublayer(bar)
            }
        }

        required init?(coder: NSCoder) { nil }

        override var wantsUpdateLayer: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateLayer() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in bars { bar.backgroundColor = color.cgColor }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let span = 4 * Self.width + 3 * Self.gap
            for (index, bar) in bars.enumerated() {
                bar.position = CGPoint(x: bounds.midX - span / 2 + Self.width / 2 + Double(index) * (Self.width + Self.gap),
                                       y: bounds.midY)
            }
            CATransaction.commit()
        }

        /// A layer that leaves its window can lose its animations, so the bars start swinging again from where they are.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, isPlaying == true, !reducesMotion, bars[0].animation(forKey: "swing") == nil else { return }
            isPlaying = nil
            play(true, muted: false, reducesMotion: false)
        }

        /// Raises the bars from where they are, each to its low in turn and from there swinging for as long as the sound
        /// plays, or eases them down to dots, faster as the tab mutes. With Reduce Motion they stand still.
        func play(_ playing: Bool, muted: Bool, reducesMotion: Bool) {
            guard playing != isPlaying || reducesMotion != self.reducesMotion else { return }
            let isFirst = isPlaying == nil
            isPlaying = playing
            self.reducesMotion = reducesMotion
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, bar) in bars.enumerated() {
                let height = bar.presentation()?.bounds.height ?? bar.bounds.height
                bar.removeAllAnimations()
                if reducesMotion {
                    bar.bounds.size.height = Self.still[index]
                } else if playing {
                    let swing = Self.swings[index]
                    bar.bounds.size.height = swing.low
                    let start = bar.convertTime(CACurrentMediaTime(), from: nil) + 0.06 * Double(index)
                    let rise = Self.animation(from: height, to: swing.low, duration: 0.25, .easeOut)
                    rise.beginTime = start
                    rise.fillMode = .backwards
                    bar.add(rise, forKey: "rise")
                    let swinging = Self.animation(from: swing.low, to: swing.high, duration: swing.duration, .easeInEaseOut)
                    swinging.beginTime = start + 0.25
                    swinging.autoreverses = true
                    swinging.repeatCount = .infinity
                    bar.add(swinging, forKey: "swing")
                } else {
                    bar.bounds.size.height = Self.width
                    if !isFirst {
                        bar.add(Self.animation(from: height, to: Self.width, duration: muted ? 0.12 : 0.4, .easeInEaseOut),
                                forKey: "fall")
                    }
                }
            }
            CATransaction.commit()
        }

        private static func animation(from: Double, to: Double, duration: Double,
                                      _ timing: CAMediaTimingFunctionName) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: "bounds.size.height")
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: timing)
            return animation
        }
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

/// The corner's capsule, two buttons in one as New Tab is, which holds the row's trailing corner on every tab, so the
/// hand learns where it is: `gearshape` opens Settings and closes it, and `command` opens the palette and closes it.
/// Each half holds a selected tab's fill while what it opens is open. The strip's control takes their clicks, as New
/// Tab's.
private struct CornerButton: View {
    let motion: StripMotion
    let controller: WindowController

    var body: some View {
        let hovered = motion.hoveredButton
        let palette = controller.palette
        HStack(spacing: 0) {
            half(Symbol.settings, size: 13.5, isOpen: motion.showsSettings, isHovered: hovered == .settings)
                .accessibilityLabel("Settings")
                .accessibilityAction { controller.toggleSettings(selectingFirst: true) }
            half(Symbol.palette, size: 13, isOpen: palette.isOpen, isHovered: hovered == .palette)
                .accessibilityLabel("Command Palette")
                .accessibilityAction { palette.toggle() }
        }
        .frame(width: StripMotion.cornerWidth, height: StripMotion.capsuleHeight)
        // The line between the halves, which says they do different things.
        .overlay {
            Capsule()
                .fill(.primary.opacity(0.14))
                .frame(width: 1, height: 16)
        }
        .surface(Capsule())
        .padding(.trailing, StripMotion.spacing)
        .padding(.top, StripMotion.capsuleY)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func half(_ symbol: String, size: CGFloat, isOpen: Bool, isHovered: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isOpen {
                    TabFill().padding(4)
                } else if isHovered {
                    HoverFill()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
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
