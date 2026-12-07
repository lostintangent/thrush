import AppKit
import SwiftUI

/// What's in hand as a tab or split moves: the chip, and off every window the small window of glass that holds it, on
/// one borderless panel over every window and the desktop that follows the pointer. A chip drawn in a window would stop
/// at its edge, so the chip rides the panel from pick up to drop, the same glass at the same size wherever it is. The
/// panel plays the chip's own motions, and its points are the screen's.
@MainActor final class ChipPanel {
    static let shared = ChipPanel()

    /// The small window's size and corners, and how far its chip sits from its top leading corner.
    static let windowSize = CGSize(width: 240, height: 150)
    static let windowCorner: CGFloat = 12
    static let windowInset: CGFloat = 6
    /// A split's chip, as wide as a tab in a strip.
    static let splitSize = CGSize(width: StripMotion.tabWidth, height: StripMotion.tabHeight)
    /// A lifted tab's scale, which a torn off tab keeps as its chip.
    private static let lift = 1.04
    /// Room around what's drawn for the shadows.
    private static let margin: CGFloat = 32

    /// The chip's size, as a tab in a strip would take it.
    private(set) var size = splitSize
    private let panel: NSPanel
    private let state = State()
    /// Where the chip's top leading corner sits from the pointer.
    private var grab = CGSize.zero
    /// Counts each pick up, so a motion that ends after the next pick up leaves it alone.
    private var pickUps = 0

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                        defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // The chip is what's being dragged, so it floats where a drag's image does, over the Dock and the menu bar.
        panel.level = NSWindow.Level(Int(CGWindowLevelForKey(.draggingWindow)))
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: Content(state: state))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Whether something is in hand.
    var isShown: Bool { state.tab != nil }

    /// The chip's frame on screen.
    var chipFrame: CGRect { screen(state.chip) }

    /// Takes a tab, or one of its splits, in hand. A split's handle, at `from`, grows into its chip centered under
    /// the pointer. A torn off tab's chip starts as the lifted tab it replaces, at `from`, and keeps the pointer where
    /// it was in it.
    func pickUp(_ tab: Tab, split: Split?, from: CGRect, at pointer: CGPoint) {
        pickUps += 1
        let reduces = Motion.reducesMotion
        let scale = split == nil && !reduces ? Self.lift : 1
        size = split == nil ? CGSize(width: from.width / scale, height: StripMotion.tabHeight) : Self.splitSize
        let chip = split == nil ? from
            : CGRect(x: pointer.x - size.width / 2, y: pointer.y - size.height / 2, width: size.width,
                     height: size.height)
        grab = CGSize(width: chip.minX - pointer.x, height: chip.maxY - pointer.y)
        withTransaction(Transaction(animation: nil)) {
            state.tab = tab
            state.split = split
            state.scale = scale
            state.showsWindow = false
            state.opacity = split == nil ? 1 : 0
            state.grow = split == nil || reduces ? 1 : 0.25
        }
        place(chip)
        panel.orderFrontRegardless()
        if split != nil {
            withAnimation(reduces ? .easeInOut(duration: 0.15) : .spring(Motion.lift)) {
                state.opacity = 1
                state.grow = 1
            }
        }
    }

    /// Keeps the chip under the pointer, with the small window under it while it's off every window.
    func move(to pointer: CGPoint, offWindows: Bool) {
        guard isShown else { return }
        place(CGRect(origin: CGPoint(x: pointer.x + grab.width, y: pointer.y + grab.height - size.height * state.scale),
                     size: CGSize(width: size.width * state.scale, height: size.height * state.scale)))
        guard state.showsWindow != offWindows else { return }
        withAnimation(Motion.reducesMotion ? .easeInOut(duration: 0.15) : .spring(Motion.lift)) {
            state.showsWindow = offWindows
        }
    }

    /// Flies the chip into a frame on screen and lets it go, then calls `then` as it hides. Sliding, it lands as a
    /// tab in a strip's gap. Otherwise it flies back into its split's handle and shrinks away into it, as a cancel
    /// does. With Reduce Motion it fades out where it is.
    func settle(into frame: CGRect, sliding: Bool, then: @escaping @MainActor () -> Void) {
        guard isShown else { return then() }
        let current = pickUps
        let reduces = Motion.reducesMotion
        // Back to its handle, the chip keeps its size until it's shrunk away.
        let target = sliding ? frame
            : CGRect(x: frame.midX - chipFrame.width / 2, y: frame.midY - chipFrame.height / 2,
                     width: chipFrame.width, height: chipFrame.height)
        cover([target])
        let animation: Animation = reduces ? .easeOut(duration: 0.15) : .spring(sliding ? Motion.slide : Motion.settle)
        withAnimation(animation) {
            state.showsWindow = false
            if reduces {
                state.opacity = 0
            } else {
                state.chip = local(target)
                if sliding {
                    state.scale = 1
                } else {
                    state.grow = 0.25
                    state.opacity = 0
                }
            }
        } completion: { [weak self] in
            guard let self, self.pickUps == current else { return }
            hide()
            then()
        }
    }

    /// Fades the chip out in 0.1 s, as a drop on an edge does.
    func fade() {
        guard isShown else { return }
        let current = pickUps
        withAnimation(.easeOut(duration: 0.1)) {
            state.opacity = 0
            state.showsWindow = false
        } completion: { [weak self] in
            if self?.pickUps == current { self?.hide() }
        }
    }

    /// Grows the small window into a window of `size`, as `windowFrame(_:)` places it, in 0.4 s with 0.10 bounce, as
    /// the chip settles into its first tab, then calls `then` with the window's frame, where the window takes its
    /// place. With Reduce Motion the window fades in at once.
    func open(_ size: CGSize, then: @escaping @MainActor (CGRect) -> Void) {
        let chip = chipFrame
        let frame = windowFrame(size)
        guard isShown, !Motion.reducesMotion else {
            hide()
            return then(frame)
        }
        let current = pickUps
        let tab = CGRect(x: frame.minX + StripMotion.tabsX, y: frame.maxY - StripMotion.tabsY - self.size.height,
                         width: self.size.width, height: self.size.height)
        cover([screen(state.window), chip, frame, tab])
        withAnimation(.spring(duration: 0.4, bounce: 0.1)) {
            state.showsWindow = true
            state.window = local(frame)
            state.corner = 16
            state.chip = local(tab)
            state.scale = 1
        } completion: { [weak self] in
            guard let self, self.pickUps == current else { return }
            then(frame)
            // The window is in place once its first frame draws, and the glass goes then.
            DispatchQueue.main.async { if self.pickUps == current { self.hide() } }
        }
    }

    /// Lets go of what's in hand at once.
    func hide() {
        panel.orderOut(nil)
        state.tab = nil
        state.split = nil
        state.corner = Self.windowCorner
    }

    // MARK: Where things are

    /// A window of `size` whose first tab is where the chip is, so the chip becomes that tab without moving, unless
    /// the screen's edge would cut the window, which then moves inside it as any window opening there does.
    func windowFrame(_ size: CGSize) -> CGRect {
        let chip = chipFrame
        return WindowController.onScreen(CGRect(x: chip.minX - StripMotion.tabsX,
                                                y: chip.maxY + StripMotion.tabsY - size.height,
                                                width: size.width, height: size.height))
    }

    /// The small window under a chip, which holds the chip at its top leading corner.
    private func windowFrame(around chip: CGRect) -> CGRect {
        CGRect(x: chip.minX - Self.windowInset, y: chip.maxY + Self.windowInset - Self.windowSize.height,
               width: Self.windowSize.width, height: Self.windowSize.height)
    }

    /// Moves the panel so the chip is at `chip`, with room for the small window under it. While something is in hand
    /// only the panel moves, so a pointer's move lays out nothing.
    private func place(_ chip: CGRect) {
        let window = windowFrame(around: chip)
        let frame = chip.union(window).insetBy(dx: -Self.margin, dy: -Self.margin)
        let local = (chip: local(chip, in: frame), window: local(window, in: frame))
        if panel.frame.size == frame.size, state.chip == local.chip, state.window == local.window {
            panel.setFrameOrigin(frame.origin)
        } else {
            panel.setFrame(frame, display: false)
            withTransaction(Transaction(animation: nil)) {
                state.chip = local.chip
                state.window = local.window
            }
        }
    }

    /// Grows the panel to hold every frame on screen, keeping what it draws where it is.
    private func cover(_ frames: [CGRect]) {
        let chip = chipFrame, window = screen(state.window)
        let frame = frames.reduce(chip.union(window)) { $0.union($1) }.insetBy(dx: -Self.margin, dy: -Self.margin)
        panel.setFrame(frame, display: false)
        withTransaction(Transaction(animation: nil)) {
            state.chip = local(chip)
            state.window = local(window)
        }
    }

    /// A frame on screen in the panel's points, from its top leading corner.
    private func local(_ rect: CGRect, in frame: CGRect? = nil) -> CGRect {
        let frame = frame ?? panel.frame
        return CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A frame in the panel's points on screen.
    private func screen(_ rect: CGRect) -> CGRect {
        let frame = panel.frame
        return CGRect(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: What it draws

    @Observable @MainActor fileprivate final class State {
        var tab: Tab?
        var split: Split?
        /// The chip's frame at its scale, and the small window's, in the panel's points.
        var chip = CGRect.zero
        var window = CGRect.zero
        var scale = 1.0
        /// How far the chip has grown out of its handle, or shrunk back into it.
        var grow = 1.0
        var opacity = 1.0
        var showsWindow = false
        var corner = ChipPanel.windowCorner
    }

    private struct Content: View {
        let state: State

        var body: some View {
            ZStack(alignment: .topLeading) {
                if let tab = state.tab {
                    // The small window grows out from under the chip, or with Reduce Motion fades in at its size.
                    let window = state.showsWindow || Motion.reducesMotion ? state.window
                        : state.chip.insetBy(dx: -4, dy: -4)
                    Color.clear
                        .surface(RoundedRectangle(cornerRadius: state.corner, style: .continuous))
                        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
                        .frame(width: window.width, height: window.height)
                        .offset(x: window.minX, y: window.minY)
                        .opacity(state.showsWindow ? 1 : 0)
                    Chip(tint: tab.tint, width: state.chip.width / state.scale,
                         alignment: tab.isPinned && state.split == nil ? .center : .leading) {
                        if let split = state.split {
                            HStack(spacing: 6) {
                                SplitIcon(split: split, tint: tab.tint)
                                Text(split.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .fadesOut()
                            }
                            .padding(.horizontal, 9)
                        } else {
                            TabLabel(tab: tab, isPinned: tab.isPinned, isSelected: true, showsClose: false)
                        }
                    }
                    .scaleEffect(state.scale, anchor: .topLeading)
                    .frame(width: state.chip.width, height: state.chip.height, alignment: .topLeading)
                    .scaleEffect(state.grow)
                    .offset(x: state.chip.minX, y: state.chip.minY)
                    .opacity(state.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
