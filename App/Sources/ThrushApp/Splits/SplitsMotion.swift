import AppKit
import SwiftUI

/// Where a tab's splits and the dividers between them are, and where they're going.
///
/// The tab's tree says where everything goes, and ``follow(_:in:animated:)`` sends it there whenever that changes.
/// Every edge rides a spring on the display link, as the strip's tabs do. The view draws where things are, while
/// clicks land where they're going.
@MainActor @Observable final class SplitsMotion {
    /// Where a split shows in its tab.
    struct Slot: Identifiable {
        let split: Split
        /// The part of the tab that shows the split.
        var canvas: SpringRect
        /// Where a new split's grid sits at its final size while its canvas grows to uncover it, until they meet.
        var grid: CGRect?
        /// How much of the split's text shows, which fades as it closes while its canvas stays.
        var ink = SpringValue(1)
        var isClosing = false

        var id: UUID { split.id }
    }

    /// What places the splits.
    private struct Layout: Equatable {
        let tree: SplitTree
        let zoomed: UUID?
        let bounds: CGRect
    }

    @ObservationIgnored private(set) var slots: [Slot] = []
    @ObservationIgnored private(set) var dividers: [SplitTree.Divider: SpringRect] = [:]
    /// The split drawn over the others: the zoomed one, and the one that was until it's back in its place.
    @ObservationIgnored private(set) var covering: UUID?
    /// Counts the frames the springs have moved, so a view that follows them draws each one.
    private var frames = 0
    @ObservationIgnored private var layout: Layout?
    @ObservationIgnored private var clock: FrameClock!

    init() {
        clock = FrameClock { [weak self] seconds in self?.step(seconds) ?? false }
    }

    /// Follows the display `view` is on, and stops for nil.
    func attach(to view: NSView?) {
        clock.attach(to: view)
    }

    private static var reducesMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Sends every split and divider to where the tab's tree puts them in `bounds` when that has changed, on Settle
    /// when `animated`. A view calls it as it draws, so a change moves in the frame that made it, where a change
    /// made from `onChange` would draw a frame later.
    ///
    /// A new split's divider uncovers it from its trailing or bottom edge at its final size, and a closing split's
    /// text fades while its canvas stays until its neighbors have crossed it. The first layout, a new size and Reduce
    /// Motion put everything in place at once, with nothing fading, since a canvas fading in or out would show the
    /// bare material behind it.
    func follow(_ tab: Tab, in bounds: CGRect, animated: Bool) {
        _ = frames
        let layout = Layout(tree: tab.tree, zoomed: tab.isZoomed ? tab.focus : nil, bounds: bounds)
        guard layout != self.layout else { return }
        var targets = tab.tree.frames(in: bounds, spacing: SplitsView.spacing)
        if let zoomed = layout.zoomed { targets.splits[zoomed] = bounds }
        let settles = animated && bounds == self.layout?.bounds && clock.isAttached && !Self.reducesMotion
        let spring = settles ? Motion.settle : nil
        self.layout = layout
        covering = layout.zoomed ?? (spring == nil ? nil : covering)

        var slots = slots
        for index in slots.indices {
            guard let frame = targets.splits[slots[index].id] else {
                slots[index].isClosing = true
                slots[index].ink.move(to: 0, on: Motion.fade(0.1))
                continue
            }
            if slots[index].isClosing {
                // ⇧⌘T brings back a split that's still fading.
                slots[index].isClosing = false
                if spring == nil { slots[index].ink = SpringValue(1) } else {
                    slots[index].ink.move(to: 1, on: Motion.fade(0.15))
                }
            }
            if slots[index].grid != nil { slots[index].grid = spring == nil ? nil : frame }
            slots[index].canvas.move(to: frame, on: spring)
        }
        if spring == nil { slots.removeAll(where: \.isClosing) }
        for split in tab.orderedSplits where !slots.contains(where: { $0.id == split.id }) {
            let frame = targets.splits[split.id] ?? .zero
            var slot = Slot(split: split, canvas: SpringRect(frame))
            if let spring, let axis = tab.tree.axis(of: split.id) {
                slot.canvas = SpringRect(axis == .horizontal
                    ? CGRect(x: frame.maxX, y: frame.minY, width: 0, height: frame.height)
                    : CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: 0))
                slot.canvas.move(to: frame, on: spring)
                slot.grid = frame
            }
            slots.append(slot)
        }
        self.slots = slots
        dividers = targets.dividers.reduce(into: [:]) { dividers, divider in
            var rect = self.dividers[divider.key] ?? SpringRect(entrance(of: divider.key, at: divider.value))
            rect.move(to: divider.value, on: spring)
            dividers[divider.key] = rect
        }
        if isMoving { clock.start() }
    }

    /// Where a new divider starts: against the canvas after it, so the two travel together.
    private func entrance(of divider: SplitTree.Divider, at frame: CGRect) -> CGRect {
        guard let canvas = slots.first(where: { $0.id == divider.next })?.canvas.value else { return frame }
        var start = frame
        if divider.axis == .horizontal { start.origin.x = canvas.minX - frame.width } else {
            start.origin.y = canvas.minY - frame.height
        }
        return start
    }

    /// The part of a closing split's canvas its neighbors haven't grown over yet, from whichever sides they come.
    func uncovered(_ slot: Slot) -> CGRect {
        let canvas = slot.canvas.value
        var minX = canvas.minX, maxX = canvas.maxX, minY = canvas.minY, maxY = canvas.maxY
        for neighbor in slots where !neighbor.isClosing && neighbor.canvas.value.intersects(canvas) {
            let edge = neighbor.canvas.value
            if edge.minX < canvas.minX { minX = max(minX, edge.maxX) }
            if edge.maxX > canvas.maxX { maxX = min(maxX, edge.minX) }
            if edge.minY < canvas.minY { minY = max(minY, edge.maxY) }
            if edge.maxY > canvas.maxY { maxY = min(maxY, edge.minY) }
        }
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    private var isMoving: Bool {
        slots.contains { $0.canvas.isMoving || $0.ink.isMoving } || dividers.values.contains(where: \.isMoving)
    }

    /// Moves everything on by a frame of `seconds`, and returns whether anything still moves.
    func step(_ seconds: Double) -> Bool {
        frames &+= 1
        var slots = slots
        for index in slots.indices {
            slots[index].canvas.step(seconds)
            slots[index].ink.step(seconds)
            if !slots[index].canvas.isMoving { slots[index].grid = nil }
        }
        // A closing split's canvas goes once its text has faded and its neighbors have settled over it.
        let isSettling = slots.contains { !$0.isClosing && $0.canvas.isMoving }
        slots.removeAll { $0.isClosing && !$0.ink.isMoving && !isSettling }
        self.slots = slots
        if covering != layout?.zoomed, slots.first(where: { $0.id == covering })?.canvas.isMoving != true {
            covering = nil
        }
        dividers = dividers.mapValues { rect in
            var rect = rect
            rect.step(seconds)
            return rect
        }
        return isMoving
    }
}
