import AppKit
import SwiftUI

/// A tab pulled out of its strip, or a split by its handle, which the pointer carries as the chip over every window. A
/// drop lands it in the strip under the pointer, on the edge of a split under it, in a window of its own off every
/// window, or anywhere else back where it was, as Esc does.
@MainActor final class Move {
    /// Where a drop lands.
    private enum Drop: Equatable {
        /// In the strip of the window with this controller, in the gap it opens.
        case strip(WindowController)
        /// On the edge of a split in the tab the window with this controller shows, taking half its space.
        case edge(WindowController, UUID, SplitTree.Direction)
        /// In a window of its own.
        case window
    }

    let tab: Tab
    /// The split in hand, or nil when it's the whole tab.
    let split: Split?
    /// Whether it has landed or gone back, after which the rest of the drag does nothing.
    private(set) var isDone = false
    private let source: WindowController
    /// The tab a drop in a strip lands as, which is a new one for a split.
    private let landing: UUID
    private var drop: Drop?
    private let chip = ChipPanel.shared

    private init(_ tab: Tab, split: Split?, from source: WindowController) {
        self.tab = tab
        self.split = split
        self.source = source
        landing = split == nil ? tab.id : UUID()
    }

    /// Takes the tab torn off a window's strip in hand, where it left the strip.
    convenience init?(from source: WindowController) {
        guard let id = source.strip.torn, let tab = source.model.tabs.first(where: { $0.id == id }),
              let window = source.window else { return nil }
        self.init(tab, split: nil, from: source)
        chip.pickUp(tab, split: nil, from: Self.screen(source.strip.tornFrame, in: window),
                    at: Self.screen(CGRect(origin: source.strip.tornGrab, size: .zero), in: window).origin)
    }

    /// Takes a split in hand by its handle.
    convenience init?(_ split: Split, of tab: Tab, from source: WindowController) {
        self.init(tab, split: split, from: source)
        guard let handle, let window = source.window else { return nil }
        chip.pickUp(tab, split: split, from: Self.screen(handle, in: window), at: NSEvent.mouseLocation)
        withAnimation(Motion.animation(Motion.lift)) { source.motion(of: tab).held = split.id }
    }

    /// Carries the chip to a point on the screen, and shows what a drop there would do: a gap in the strip under it, a
    /// slab over the edge of a split, or the small window off every window.
    func drag(to pointer: CGPoint) {
        guard !isDone else { return }
        // The app's windows, front to back.
        let window = NSApp.orderedWindows.first { $0.isVisible && $0.frame.contains(pointer) }
        chip.move(to: pointer, offWindows: window == nil)
        var next: Drop?
        if let window {
            if let target = window.windowController as? WindowController {
                let point = Self.strip(pointer, in: window)
                if point.y < StripMotion.height {
                    next = .strip(target)
                } else if let (split, edge) = edge(at: point, in: target) {
                    next = .edge(target, split, edge)
                }
            }
        } else {
            next = .window
        }
        leave(for: next)
        switch next {
        case .strip(let target):
            target.strip.openGap(for: landing, isPinned: split == nil && tab.isPinned,
                                 at: chip.chipFrame.midX - (target.window?.frame.minX ?? 0))
        case .edge(let target, let id, let edge):
            target.motion(of: target.model.selectedTab).showSlab(split ?? tab.focused, onto: id, at: edge)
        default:
            break
        }
        drop = next
    }

    /// Lands what's in hand where the pointer let it go.
    func end() {
        guard !isDone else { return }
        switch drop {
        case .strip(let target) where target === source && split == nil:
            isDone = true
            putBack(at: source.strip.gap?.index)
        case .strip(let target):
            guard let index = target.strip.gap?.index, let gap = target.strip.gapFrame, let window = target.window else {
                return cancel()
            }
            isDone = true
            let (tab, split, source, landing) = (tab, split, source, landing)
            chip.settle(into: Self.screen(gap, in: window), sliding: true) {
                if let split {
                    source.motion(of: tab).held = nil
                    Workspace.shared.moveToNewTab(split.id, from: tab, in: target.model, at: index, as: landing)
                } else {
                    Workspace.shared.move(tab, from: source.model, to: target.model, at: index)
                }
                target.strip.sync(width: target.strip.width)
                window.makeKeyAndOrderFront(nil)
            }
        case .edge(let target, let id, let edge):
            let over = target.model.selectedTab
            guard over.tree.contains(id) else { return cancel() }
            isDone = true
            chip.fade()
            target.motion(of: over).landSlab()
            if let split {
                withAnimation(.easeOut(duration: 0.1)) { source.motion(of: tab).held = nil }
                if over === tab {
                    tab.move(split.id, onto: id, at: edge)
                    Workspace.shared.save()
                } else {
                    Workspace.shared.move(split.id, from: tab, onto: id, at: edge, in: over)
                }
            } else {
                Workspace.shared.move(tab, from: source.model, onto: id, at: edge, in: over)
            }
            target.window?.makeKeyAndOrderFront(nil)
        case .window:
            guard let window = source.window else { return cancel() }
            isDone = true
            let (tab, split, source) = (tab, split, source)
            if let split {
                return chip.open(splitSize) { frame in
                    source.motion(of: tab).held = nil
                    Workspace.shared.moveToNewWindow(split.id, from: tab, frame: frame)
                }
            }
            // A window's only tab takes its window along, which opens where the tab was dropped.
            chip.open(window.frame.size) { frame in
                if source.model.tabs.count > 1 {
                    Workspace.shared.moveToNewWindow(tab, from: source.model, frame: frame)
                } else {
                    window.setFrame(frame, display: false)
                    _ = source.strip.putBack(at: nil)
                    source.strip.settled(tab.id)
                }
            }
        case nil:
            cancel()
        }
    }

    /// Puts what's in hand back where it was, as Esc does: a split flies back into its handle, and a tab into its place
    /// in the strip, selected.
    func cancel() {
        guard !isDone else { return }
        isDone = true
        leave(for: nil)
        guard split != nil else { return putBack(at: nil) }
        withAnimation(Motion.reducesMotion ? .easeOut(duration: 0.15) : .spring(Motion.settle)) {
            source.motion(of: tab).held = nil
        }
        guard let handle, let window = source.window else { return chip.hide() }
        chip.settle(into: Self.screen(handle, in: window), sliding: false) {}
    }

    /// Takes away what showed a drop that `next` no longer makes: a gap in another strip, or a slab in another window.
    private func leave(for next: Drop?) {
        switch drop {
        case .strip(let over) where next != drop:
            over.strip.closeGap()
        case .edge(let over, _, _):
            if case .edge(over, _, _) = next { return }
            over.motion(of: over.model.selectedTab).hideSlab()
        default:
            break
        }
    }

    /// The edge of a split in the tab a window shows whose third holds a point in its strip, where a drop would put
    /// what's in hand. A tab can't drop into itself, nor anything into a zoomed tab.
    private func edge(at point: CGPoint, in target: WindowController) -> (split: UUID, edge: SplitTree.Direction)? {
        let over = target.model.selectedTab
        guard split != nil || over !== tab, !over.isZoomed, let size = target.motion(of: over).size else { return nil }
        return SplitsView.edge(for: split.map { SplitTree($0.id) } ?? tab.tree, at: point, in: over.tree,
                               bounds: CGRect(origin: .zero, size: size))
    }

    /// Where the split in hand's handle is in its window.
    private var handle: CGRect? {
        guard let split, let canvas = source.motion(of: tab).canvases.first(where: { $0.id == split.id }) else {
            return nil
        }
        return SplitsView.handle(on: canvas.frame.target)
    }

    /// The size of a window for the split in hand: the split's, with a strip of its own.
    private var splitSize: CGSize {
        let frame = split.flatMap { split in source.motion(of: tab).canvases.first { $0.id == split.id } }
            .map { SplitsView.belowStrip($0.frame.target) } ?? .zero
        return CGSize(width: max(frame.width, 420), height: max(frame.height + StripMotion.height, 200))
    }

    private func putBack(at index: Int?) {
        guard let frame = source.strip.putBack(at: index), let window = source.window else { return chip.hide() }
        let (id, strip) = (tab.id, source.strip)
        chip.settle(into: Self.screen(frame, in: window), sliding: true) { strip.settled(id) }
    }

    /// A frame in a window's strip, which runs down from the top of its content, on the screen.
    private static func screen(_ rect: CGRect, in window: NSWindow) -> CGRect {
        let height = window.contentView?.bounds.height ?? window.frame.height
        return window.convertToScreen(CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width,
                                             height: rect.height))
    }

    /// A point on the screen in a window's strip.
    private static func strip(_ point: CGPoint, in window: NSWindow) -> CGPoint {
        let height = window.contentView?.bounds.height ?? window.frame.height
        let local = window.convertPoint(fromScreen: point)
        return CGPoint(x: local.x, y: height - local.y)
    }
}
