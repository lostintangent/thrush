import AppKit
import SwiftUI

/// Where a window's tabs, selection and capsule are on the strip, and where they're going.
///
/// The window's tabs say what the strip holds, and ``sync(width:)`` lays it out again whenever they change. Every
/// place rides a spring, so the strip draws where things are while clicks land where they're going, which is what
/// lets a person close several tabs in a row without waiting for any of them. The model knows the strip's geometry,
/// and the view only draws it.
@MainActor @Observable package final class StripMotion {
    package static let height: CGFloat = 52
    static let capsuleX: CGFloat = 92
    static let capsuleY: CGFloat = 8
    static let capsuleHeight: CGFloat = 36
    /// How far the tabs sit inside their capsule.
    static let inset: CGFloat = 4
    static let tabsX = capsuleX + inset
    static let tabsY = capsuleY + inset
    static let tabHeight: CGFloat = 28
    static let tabWidth: CGFloat = 160
    static let leastTabWidth: CGFloat = 72
    /// The least width of a tab that shows its shortcut, which leaves its title room to read.
    static let shortcutWidth: CGFloat = 120
    static let pinnedWidth: CGFloat = 34
    static let tabSpacing: CGFloat = 2
    /// What the line after the pinned tabs adds to the gap there.
    static let hairline: CGFloat = 9
    /// The space between the capsule, New Tab, what the selected tab offers and the corner's capsule.
    static let spacing: CGFloat = 8
    static let newTabWidth: CGFloat = 60
    /// The corner's capsule, which holds Settings' button and the palette's.
    static let cornerWidth: CGFloat = 64
    /// The row's end the tabs and New Tab never enter: the corner's capsule, then what the selected tab offers.
    static let trailing: CGFloat = 200
    /// How far what the selected tab offers ends from the window's trailing edge, past the corner's capsule.
    static let offeredInset = spacing + cornerWidth + spacing
    /// The location field's width at the trailing end.
    static let fieldWidth: CGFloat = 300
    /// How far a pressed tab travels before it lifts.
    static let liftDistance: CGFloat = 4
    /// How far past the strip, above or below it or past the window's side, a dragged tab leaves the capsule.
    static let tearDistance: CGFloat = 24

    /// A tab's place on the strip.
    @MainActor @Observable package final class Slot: Identifiable {
        package let id: UUID
        let tab: Tab
        package var x: SpringValue
        package var width = SpringValue(0)
        /// How much of its icon and title show, which fade as it opens and closes.
        var ink: SpringValue
        var isPinned: Bool
        var isClosing = false
        /// The width a closing tab keeps while it fades in place, with Reduce Motion, as the rest move at once.
        package var fadeWidth: Double?

        init(_ tab: Tab, x: Double = 0, ink: Double = 1) {
            id = tab.id
            self.tab = tab
            self.x = SpringValue(x)
            self.ink = SpringValue(ink)
            isPinned = tab.isPinned
        }
    }

    /// The window whose tabs the strip shows.
    let window: Window
    package private(set) var slots: [Slot] = []
    private(set) var selection: UUID?
    package private(set) var selectionX = SpringValue(0)
    package private(set) var selectionWidth = SpringValue(0)
    /// Whether the window has one tab, which draws no fill, since the capsule around it already says it's the tab.
    private(set) var hasOneTab = true
    /// The tab the selection is leaving and its tint, and how far the wash has turned to the selected tab's.
    private(set) var selectionFrom: UUID?
    private(set) var washFrom: Tint?
    private(set) var wash = SpringValue(1)
    /// How wide the tabs are together, which the capsule wraps up to the room it has.
    private(set) var content = SpringValue(0)
    package private(set) var scroll = SpringValue(0)
    private(set) var width: Double = 0
    /// The tab under the pointer, which shows its close button.
    private(set) var hover: UUID?
    /// Whether the pointer is on the hovered tab's sound button, which shows its circle.
    private(set) var hoversSound = false
    /// The button under the pointer, which shows a hovered tab's fill.
    private(set) var hoveredButton: Button?
    /// Whether New Tab's list is open under it.
    var showsNewTabList = false
    /// Whether Settings' list is open under the corner's capsule, and whether it opened on its first row, as ⌘, opens
    /// it, rather than on none, as the gear does.
    var showsSettings = false
    var settingsSelectsFirst = false
    /// The tab a person is dragging, and where.
    private(set) var held: UUID?
    private(set) var heldX: Double = 0
    /// The tab that lifted last, and how far it's lifted, which falls back to nothing after a drop.
    private(set) var lifted: UUID?
    private(set) var lift = SpringValue(0)
    /// The tab pulled out of the strip, which keeps no width in it while it's in hand.
    private(set) var torn: UUID?
    /// The gap the strip opens for a tab in hand over it.
    @ObservationIgnored private(set) var gap: Gap?
    /// Whether the pointer is over the strip, or left it under half a second ago, which shows a page's controls.
    private(set) var isPointerNear = false
    /// How wide the location field draws, which is 0 while it's closed. It grows out of the trailing end on Glide as
    /// it opens and goes back into it as it closes, and the tabs make room for it on the same spring.
    private(set) var field = SpringValue(0)
    /// Counts the fields opened while the last was still closing, each a new field that takes the keyboard. The view
    /// mounts a field that opens from closed before the strip follows the window, so that one keeps its identity.
    private(set) var fieldOpenings = 0
    /// Where SwiftUI put the trailing end's controls, which take their own clicks.
    @ObservationIgnored var trailingFrame = CGRect.zero

    @ObservationIgnored private var pointer: CGPoint?
    /// Set when a tab arrives until the pointer moves, so a second click on New Tab can't close the new tab.
    @ObservationIgnored private var quiet = false
    @ObservationIgnored private var leaving: Task<Void, Never>?
    /// The pressed tab, where the press was, how far into the tab, and the tab the window showed before it.
    @ObservationIgnored private var press: (id: UUID, point: CGPoint, grab: Double, shown: UUID)?
    @ObservationIgnored private var clock: FrameClock!
    /// Called whenever the tabs' places change, for what follows them, such as tooltips.
    @ObservationIgnored var onLayout: (() -> Void)?

    /// What the strip's buttons do: New Tab's `plus` opens a terminal, its chevron opens New Tab's list, and the
    /// corner's `gearshape` and `command` open and close Settings and the palette.
    enum Button { case newTab, newTabList, settings, palette }

    /// A gap for a tab in hand, before the tab at `index` among the ones the strip shows, and where it's going.
    struct Gap {
        let index: Int
        let isPinned: Bool
        var place = (x: 0.0, width: 0.0)
    }

    init(window: Window) {
        self.window = window
        clock = FrameClock { [weak self] seconds in self?.step(seconds) ?? false }
    }

    /// Follows the display the strip is on, and stops once the strip leaves its window.
    func attach(to view: NSView) {
        clock.attach(to: view)
        if isMoving { clock.start() }
    }

    // MARK: Geometry

    /// The most width the tabs take before they scroll: the row less the window buttons, New Tab and the trailing end,
    /// which makes room for the location field while it's open.
    var room: Double { room(field: field.target) }

    private func room(field: Double) -> Double {
        let trailing = max(Self.trailing, Self.spacing + field + Self.offeredInset)
        return max(0, width - Self.capsuleX - 2 * Self.inset - Self.spacing - Self.newTabWidth - trailing)
    }

    /// How wide the capsule draws now, which leaves room for the field as wide as it draws.
    package var capsuleWidth: Double { Self.capsule(around: min(content.value, room(field: field.value))) }

    /// The capsule's width around tabs this wide, whose padding closes with them, so a window whose only tab is in
    /// hand keeps no sliver of glass.
    private static func capsule(around tabs: Double) -> Double { max(0, tabs) + min(max(0, tabs), 2 * inset) }
    /// How far the tabs can scroll now.
    var scrollLimit: Double { max(0, content.value - room(field: field.value)) }
    var newTabX: Double { Self.capsuleX + capsuleWidth + Self.spacing }

    /// Where a tab is going, in the strip's coordinates, which is where it takes clicks.
    package func frame(of slot: Slot) -> CGRect {
        CGRect(x: Self.tabsX + slot.x.target - scroll.target, y: Self.tabsY, width: slot.width.target, height: Self.tabHeight)
    }

    /// Where the tabs show, with the capsule's padding, where they're going.
    var capsuleFrame: CGRect {
        CGRect(x: Self.capsuleX, y: Self.capsuleY, width: Self.capsule(around: min(content.target, room)),
               height: Self.capsuleHeight)
    }

    /// Where the gap for a tab in hand is going.
    var gapFrame: CGRect? {
        guard let gap else { return nil }
        return CGRect(x: Self.tabsX + gap.place.x - scroll.target, y: Self.tabsY, width: gap.place.width,
                      height: Self.tabHeight)
    }

    var newTabFrame: CGRect {
        CGRect(x: capsuleFrame.maxX + Self.spacing, y: Self.capsuleY, width: Self.newTabWidth, height: Self.capsuleHeight)
    }

    /// The corner's capsule, which holds the row's trailing corner.
    var cornerFrame: CGRect {
        CGRect(x: width - Self.spacing - Self.cornerWidth, y: Self.capsuleY, width: Self.cornerWidth,
               height: Self.capsuleHeight)
    }

    /// The button under a point: New Tab's `plus` in its leading 36 pt and its chevron in the rest, or the palette's in
    /// the corner's leading half and Settings' in its trailing half.
    func button(at point: CGPoint) -> Button? {
        let corner = cornerFrame
        if corner.contains(point) { return point.x < corner.midX ? .palette : .settings }
        let frame = newTabFrame
        guard frame.contains(point) else { return nil }
        return point.x < frame.minX + Self.capsuleHeight ? .newTab : .newTabList
    }

    /// The tab under a point, by where tabs are going.
    func slot(at point: CGPoint) -> Slot? {
        let visible = capsuleFrame.insetBy(dx: Self.inset, dy: 0)
        guard visible.contains(point) else { return nil }
        return slots.first {
            let frame = frame(of: $0)
            return !$0.isClosing && frame.minX <= point.x && point.x < frame.maxX
        }
    }

    /// Where a tab's close button takes clicks, around the icon it replaces.
    package func closeFrame(of slot: Slot) -> CGRect {
        let frame = frame(of: slot)
        return CGRect(x: frame.minX + 3, y: frame.minY, width: 28, height: frame.height)
    }

    /// Whether a tab shows its sound button: while a page in it plays sound or is muted. A pinned tab has none, since a
    /// click on it selects it, and neither has a tab whose title is a field.
    func hasSoundButton(_ slot: Slot) -> Bool {
        !slot.isPinned && (slot.tab.isPlayingSound || slot.tab.isMuted) && window.renaming != slot.id
    }

    /// Where a tab's sound button takes clicks, whether or not it shows: the 22 pt circle around its 16 pt bars, which
    /// sit before its shortcut, inside the label's 9 pt padding with the label's 6 pt between them.
    func soundFrame(of slot: Slot) -> CGRect {
        let frame = frame(of: slot)
        let center = frame.maxX - 9 - (shortcut(slot) == nil ? 0 : Self.shortcutTextWidth + 6) - 8
        return CGRect(x: center - 11, y: frame.midY - 11, width: 22, height: 22)
    }

    /// How wide a tab's shortcut is, ⌘ and a digit, all of which are as wide as each other.
    private static let shortcutTextWidth = NSAttributedString(
        string: "⌘1", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).size().width

    /// Whether a tab's title looks selected. The tab the selection leaves keeps that look until the wash is halfway to
    /// the next, which by then has grown in if it's new, so every frame shows one selected tab.
    func looksSelected(_ slot: Slot) -> Bool {
        slot.id == (wash.value < 0.5 ? selectionFrom : selection)
    }

    /// The number ⌘ selects a tab with, 1 through 8 or 9 for the last, which the tab shows at its end while it's wide enough.
    /// A pinned tab and a window's only tab show none.
    func shortcut(_ slot: Slot) -> Int? {
        guard !slot.isPinned, !hasOneTab, slot.width.target >= Self.shortcutWidth,
              let index = window.tabs.firstIndex(where: { $0.id == slot.id }) else { return nil }
        return index < 8 ? index + 1 : index == window.tabs.count - 1 ? 9 : nil
    }

    /// Whether a tab shows a close button under the pointer. A pinned tab has none, and neither has a window's
    /// last tab.
    func canClose(_ slot: Slot) -> Bool {
        !slot.isPinned && slots.lazy.filter { !$0.isClosing }.count > 1
    }

    // MARK: Following the window

    /// Lays the strip out again for the window's tabs, selection and location field. New tabs grow from the tab before
    /// them, except the one `landing` in the gap, closed ones close up, and a new selection and the field glide. The
    /// tabs slide when they're `sliding`, as they do when one leaves the strip or comes back.
    func sync(width: Double, landing: UUID? = nil, sliding: Bool = false) {
        let reduces = Motion.reducesMotion
        let fieldWidth = window.isLocating ? Self.fieldWidth : 0
        let located = field.target != fieldWidth
        if located {
            // The field grows out of the trailing end's controls, or out of a circle where there are none. With Reduce
            // Motion it comes and goes at its own width.
            if window.isLocating {
                if field.isMoving {
                    fieldOpenings += 1
                } else {
                    field.jump(to: max(Self.capsuleHeight, trailingFrame.width))
                }
            }
            if reduces { field.jump(to: fieldWidth) } else { field.move(to: fieldWidth, on: Motion.glide) }
        }
        guard !slots.isEmpty else {
            slots = window.tabs.map { Slot($0) }
            selection = window.selection
            self.width = width
            return relayout(nil)
        }
        var changed = false
        let live = Set(window.tabs.map(\.id))
        for slot in slots where !slot.isClosing && !live.contains(slot.id) {
            slot.isClosing = true
            slot.ink.move(to: 0, on: Motion.fade(reduces ? 0.15 : 0.1))
            if reduces { slot.fadeWidth = slot.width.value }
            if slot.id == press?.id { press = nil }
            if slot.id == torn { torn = nil }
            if slot.id == held {
                // A tab that closes mid-drag fades where it was dragged, and the press is over.
                slot.x.start(at: heldX)
                held = nil
                lifted = nil
                lift.jump(to: 0)
            }
            changed = true
        }

        let existing = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, $0) })
        var ordered: [Slot] = []
        for tab in window.tabs {
            if let slot = existing[tab.id] {
                if slot.isClosing {
                    // ⇧⌘T brings back a tab that's still closing, which grows back from where it is.
                    slot.isClosing = false
                    slot.fadeWidth = nil
                    slot.ink.move(to: 1, on: Motion.fade(reduces ? 0.15 : 0.2))
                    changed = true
                }
                if slot.isPinned != tab.isPinned {
                    slot.isPinned = tab.isPinned
                    changed = true
                }
                ordered.append(slot)
            } else if let gap, tab.id == landing {
                // A tab dropped in the strip takes the gap opened for it.
                let slot = Slot(tab, x: gap.place.x)
                slot.width.jump(to: gap.place.width)
                self.gap = nil
                ordered.append(slot)
                changed = true
            } else {
                // A new tab grows from no width at the trailing edge of the one before it, moving as that edge does.
                let before = ordered.last
                let slot = Slot(tab, x: before.map { $0.x.value + $0.width.value + Self.tabSpacing } ?? 0, ink: 0)
                slot.x.start(at: slot.x.value, velocity: (before?.x.velocity ?? 0) + (before?.width.velocity ?? 0))
                slot.ink.move(to: 1, on: Motion.fade(reduces ? 0.15 : 0.2))
                quiet = true
                ordered.append(slot)
                changed = true
            }
        }
        // A closing tab keeps its place among the rest while it closes.
        var previous: UUID?
        for slot in slots {
            if slot.isClosing {
                let index = previous.flatMap { id in ordered.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
                ordered.insert(slot, at: index)
            }
            previous = slot.id
        }
        if !changed, ordered.map(\.id) != slots.map(\.id) { changed = true }
        if changed { slots = ordered }

        var selected = false
        if selection != window.selection {
            // The selection leaves the tab that looks selected, which is still the one it was leaving until halfway.
            if wash.value >= 0.5 {
                selectionFrom = selection
                washFrom = slots.first { $0.id == selection }?.tab.shownColor
            }
            wash.jump(to: 0)
            wash.move(to: 1, on: reduces ? Motion.fade(0.15) : Motion.glide)
            selection = window.selection
            selected = true
        }
        let resized = width != self.width
        if resized { self.width = width }
        if changed || sliding {
            relayout(Motion.slide)
        } else if selected || located {
            relayout(Motion.glide)
        } else if resized {
            relayout(nil)
        }
    }

    /// Sends every tab, the selection and the capsule to their places on `spring`, or puts them there for nil. A place
    /// that holds isn't written, so a resize reruns no tab that stays where it was.
    private func relayout(_ spring: Spring?) {
        let spring = Motion.reducesMotion ? nil : spring
        func go<Root: AnyObject>(_ root: Root, _ value: ReferenceWritableKeyPath<Root, SpringValue>, _ target: Double) {
            guard root[keyPath: value].isMoving || root[keyPath: value].target != target else { return }
            if let spring {
                root[keyPath: value].move(to: target, on: spring)
            } else {
                root[keyPath: value].jump(to: target)
            }
        }
        let live = slots.filter { !$0.isClosing && $0.id != torn }
        // The gap for a tab in hand counts as one more tab.
        let count = live.count + (gap == nil ? 0 : 1)
        let pinned = live.count { $0.isPinned } + (gap?.isPinned == true ? 1 : 0)
        let unpinned = count - pinned
        let separator = pinned > 0 && unpinned > 0 ? Self.hairline : 0
        let shared = (room - Double(pinned) * Self.pinnedWidth - Self.tabSpacing * Double(max(0, count - 1)) - separator)
            / Double(max(1, unpinned))
        let fitted = max(Self.leastTabWidth, min(Self.tabWidth, shared))

        var x = 0.0
        var afterPinned = false
        /// Takes the next place along the row, after the line that ends the pinned tabs.
        func next(isPinned: Bool) -> (x: Double, width: Double) {
            if afterPinned, !isPinned { x += separator }
            afterPinned = isPinned
            let place = (x: x, width: isPinned ? Self.pinnedWidth : fitted)
            x += place.width + Self.tabSpacing
            return place
        }
        var index = 0
        for slot in slots {
            if slot.isClosing || slot.id == torn {
                go(slot, \.x, x)
                go(slot, \.width, 0)
                continue
            }
            if let gap, gap.index == index { self.gap?.place = next(isPinned: gap.isPinned) }
            index += 1
            let place = next(isPinned: slot.isPinned)
            go(slot, \.x, place.x)
            go(slot, \.width, place.width)
            if slot.id == selection {
                // The fill a second tab brings fades in on the selected tab, so it starts there, not where it hid.
                if hasOneTab, count > 1 {
                    selectionX.jump(to: slot.x.value)
                    selectionWidth.jump(to: slot.width.value)
                }
                go(self, \.selectionX, place.x)
                go(self, \.selectionWidth, place.width)
            }
        }
        if let gap, gap.index >= index { self.gap?.place = next(isPinned: gap.isPinned) }
        if hasOneTab != (count < 2) { hasOneTab = count < 2 }
        let total = max(0, x - Self.tabSpacing)
        go(self, \.content, total)

        // The selected tab stays in view when the tabs scroll.
        let visible = min(content.target, room)
        var offset = scroll.target
        if let slot = live.first(where: { $0.id == selection }) {
            offset = min(offset, slot.x.target)
            offset = max(offset, slot.x.target + slot.width.target - visible)
        }
        go(self, \.scroll, min(max(0, offset), max(0, total - visible)))
        updateHover()
        onLayout?()
        clock.start()
    }

    // MARK: The pointer

    private var isPointerOnStrip: Bool {
        guard let pointer else { return false }
        return pointer.y >= 0 && pointer.y <= Self.height
    }

    /// Follows the pointer over the strip, or nil once it leaves.
    package func pointerMoved(to point: CGPoint?) {
        if let point, point != pointer { quiet = false }
        pointer = point
        if isPointerOnStrip {
            leaving?.cancel()
            leaving = nil
            if !isPointerNear { isPointerNear = true }
        } else if isPointerNear, leaving == nil {
            // Passing through the strip on the way to a tab doesn't flicker a page's controls.
            leaving = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled, let self else { return }
                self.isPointerNear = false
                self.leaving = nil
            }
        }
        updateHover()
    }

    private func updateHover() {
        var next: Slot?
        if let pointer, !quiet, held == nil, capsuleFrame.minY <= pointer.y, pointer.y < capsuleFrame.maxY {
            next = slot(at: pointer)
        }
        if next?.id != hover { hover = next?.id }
        let sound = next.flatMap { slot in pointer.map { hasSoundButton(slot) && soundFrame(of: slot).contains($0) } }
            ?? false
        if sound != hoversSound { hoversSound = sound }
        let button = held == nil ? pointer.flatMap(button(at:)) : nil
        if button != hoveredButton { hoveredButton = button }
    }

    /// Moves the tabs under a scroll of the wheel or trackpad, as far as they go.
    func scroll(by delta: Double) {
        let offset = min(max(0, scroll.target + delta), max(0, content.target - room))
        guard offset != scroll.target else { return }
        scroll.jump(to: offset)
        updateHover()
        onLayout?()
    }

    // MARK: Dragging

    /// A press on a tab, which selects it and may become a drag.
    func press(_ slot: Slot, at point: CGPoint) {
        press = (slot.id, point, point.x - (Self.tabsX + slot.x.value - scroll.value), window.selection)
        window.selection = slot.id
    }

    /// Lifts the pressed tab once it has traveled, then keeps it under the pointer, moving it in the window past each
    /// neighbor it covers half of, until it's pulled far enough above or below the strip, or past the window's side, to
    /// leave it. Then it returns the tab, its frame and scale as it left, and the point in it the pointer held.
    @discardableResult
    func drag(to point: CGPoint) -> (tab: Tab, frame: CGRect, scale: Double, grab: CGPoint)? {
        guard let press, torn == nil, let slot = slots.first(where: { $0.id == press.id }), !slot.isClosing else {
            return nil
        }
        if held == nil {
            guard hypot(point.x - press.point.x, point.y - press.point.y) >= Self.liftDistance else { return nil }
            held = slot.id
            lifted = slot.id
            lift.move(to: 1, on: Motion.reducesMotion ? Motion.fade(0.15) : Motion.lift)
            updateHover()
            clock.start()
        }
        // A tab stays among its own, pinned or not.
        let group = slots.filter { !$0.isClosing && $0.isPinned == slot.isPinned }
        guard let first = group.first, let last = group.last else { return nil }
        let width = slot.width.target
        heldX = min(max(first.x.target, point.x - Self.tabsX + scroll.value - press.grab),
                    last.x.target + last.width.target - width)
        // Past the window's side too, so a tab dragged straight across into a window beside it leaves its strip.
        if point.y < -Self.tearDistance || point.y > Self.height + Self.tearDistance || point.x < -Self.tearDistance
            || point.x > self.width + Self.tearDistance {
            return tear(slot, shown: press.shown)
        }
        for _ in 0..<window.tabs.count {
            let live = slots.filter { !$0.isClosing }
            guard let index = live.firstIndex(where: { $0.id == slot.id }) else { return nil }
            let next = index + 1 < live.count ? live[index + 1] : nil
            let previous = index > 0 ? live[index - 1] : nil
            let neighbor: Slot
            if let next, next.isPinned == slot.isPinned, heldX + width > next.x.target + next.width.target / 2 {
                neighbor = next
            } else if let previous, previous.isPinned == slot.isPinned,
                      heldX < previous.x.target + previous.width.target / 2 {
                neighbor = previous
            } else {
                return nil
            }
            guard let to = window.tabs.firstIndex(where: { $0.id == neighbor.id }) else { return nil }
            window.move(slot.tab, to: to)
            sync(width: self.width)
        }
        return nil
    }

    /// Takes the held tab out of the capsule, which closes up behind it, and shows the tab the window showed before
    /// the press. When that was this tab, the window shows the one that would take its place had it closed, and a
    /// window's only tab leaves it showing nothing.
    private func tear(_ slot: Slot, shown: UUID) -> (tab: Tab, frame: CGRect, scale: Double, grab: CGPoint) {
        let frame = CGRect(x: Self.tabsX + heldX - scroll.value, y: Self.tabsY, width: slot.width.value,
                           height: Self.tabHeight)
        let torn = (tab: slot.tab, frame: frame, scale: Motion.reducesMotion ? 1 : 1 + 0.04 * lift.value,
                    grab: CGPoint(x: frame.minX + (press?.grab ?? 0), y: press?.point.y ?? frame.midY))
        self.torn = slot.id
        held = nil
        lifted = nil
        lift.jump(to: 0)
        slot.ink.jump(to: 0)
        let tabs = window.tabs
        if shown != slot.id, tabs.contains(where: { $0.id == shown }) {
            window.selection = shown
        } else if tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == slot.id }) {
            window.selection = tabs[index + 1 < tabs.count ? index + 1 : index - 1].id
        }
        sync(width: width, sliding: true)
        return torn
    }

    /// Opens a gap for a tab in hand whose middle is at `x` in the strip, among its own, pinned or not.
    func openGap(isPinned: Bool, at x: Double) {
        let index = index(at: x, isPinned: isPinned)
        guard gap?.index != index || gap?.isPinned != isPinned else { return }
        gap = Gap(index: index, isPinned: isPinned)
        relayout(Motion.slide)
    }

    /// Closes the gap once the tab in hand has gone.
    func closeGap() {
        guard gap != nil else { return }
        gap = nil
        relayout(Motion.slide)
    }

    /// How many of the tabs the strip shows come before a tab in hand whose middle is at `x`.
    private func index(at x: Double, isPinned: Bool) -> Int {
        let shown = slots.filter { !$0.isClosing && $0.id != torn }
        // The tabs after the gap measure from where they'd be without it, so the gap doesn't run from the pointer.
        let opened = gap.map { $0.place.width + Self.tabSpacing } ?? 0
        let index = shown.indices.count { i in
            let shift = i >= (gap?.index ?? shown.count) ? opened : 0
            return Self.tabsX + shown[i].x.target - shift + shown[i].width.target / 2 - scroll.target < x
        }
        let pinned = shown.count { $0.isPinned }
        return isPinned ? min(index, pinned) : max(index, pinned)
    }

    /// Puts the torn off tab back in the strip, in the gap opened for it before the tab at `index`, or with nil where
    /// it was, and selects it. It shows once ``settled()`` says its chip has landed there, and this returns where.
    func putBack(at index: Int?) -> CGRect? {
        guard let id = torn, let slot = slots.first(where: { $0.id == id }) else { return nil }
        torn = nil
        press = nil
        if let index, let gap {
            slot.x.jump(to: gap.place.x)
            slot.width.jump(to: gap.place.width)
            window.move(slot.tab, to: index)
        }
        gap = nil
        window.selection = id
        sync(width: width, sliding: true)
        return frame(of: slot)
    }

    /// Shows a tab put back once its chip has landed in its place.
    func settled(_ id: UUID) {
        guard torn != id, let slot = slots.first(where: { $0.id == id }) else { return }
        if Motion.reducesMotion { slot.ink.move(to: 1, on: Motion.fade(0.15)) } else { slot.ink.jump(to: 1) }
        clock.start()
    }

    /// Ends a press, and returns whether it was a drag, whose tab settles into its place.
    @discardableResult func endPress() -> Bool {
        press = nil
        guard let id = held else { return false }
        held = nil
        if let slot = slots.first(where: { $0.id == id }) { slot.x.start(at: heldX) }
        if selection == id { selectionX.start(at: heldX) }
        lift.move(to: 0, on: Motion.reducesMotion ? Motion.fade(0.15) : Motion.lift)
        relayout(Motion.slide)
        return true
    }

    // MARK: Frames

    private var isMoving: Bool {
        selectionX.isMoving || selectionWidth.isMoving || wash.isMoving || content.isMoving || scroll.isMoving
            || field.isMoving || lift.isMoving
            || slots.contains { $0.x.isMoving || $0.width.isMoving || $0.ink.isMoving }
    }

    /// Moves everything one frame on, and returns whether anything still moves.
    func step(_ seconds: Double) -> Bool {
        for slot in slots {
            if slot.x.isMoving { slot.x.step(seconds) }
            if slot.width.isMoving { slot.width.step(seconds) }
            if slot.ink.isMoving { slot.ink.step(seconds) }
        }
        let closed: (Slot) -> Bool = { $0.isClosing && !$0.width.isMoving && !$0.ink.isMoving }
        if slots.contains(where: closed) { slots.removeAll(where: closed) }
        if selectionX.isMoving { selectionX.step(seconds) }
        if selectionWidth.isMoving { selectionWidth.step(seconds) }
        if wash.isMoving { wash.step(seconds) }
        if content.isMoving { content.step(seconds) }
        if scroll.isMoving { scroll.step(seconds) }
        if field.isMoving { field.step(seconds) }
        if lift.isMoving {
            lift.step(seconds)
            if !lift.isMoving, held == nil { lifted = nil }
        }
        return isMoving
    }
}
