import AppKit

/// A tab pulled out of its strip, which the pointer carries as the chip over every window. A drop lands it in the strip
/// under the pointer, in a window of its own off every window, or anywhere else back where it was, as Esc does.
@MainActor final class Move {
    /// Where a drop lands.
    private enum Drop: Equatable {
        /// In the strip of the window with this controller, in the gap it opens for the tab.
        case strip(WindowController)
        /// In a window of its own.
        case window
    }

    let tab: Tab
    private let source: WindowController
    private var drop: Drop?
    private let chip = ChipPanel.shared

    /// Takes the tab torn off a window's strip in hand, where it left the strip.
    init?(from source: WindowController) {
        guard let id = source.strip.torn, let tab = source.model.tabs.first(where: { $0.id == id }),
              let window = source.window else { return nil }
        self.tab = tab
        self.source = source
        chip.pickUp(tab, split: nil, from: Self.screen(source.strip.tornFrame, in: window),
                    at: Self.screen(CGRect(origin: source.strip.tornGrab, size: .zero), in: window).origin)
    }

    /// Carries the chip to a point on the screen, and opens a gap for the tab in the strip under it.
    func drag(to pointer: CGPoint) {
        // The app's windows, front to back.
        let window = NSApp.orderedWindows.first { $0.isVisible && $0.frame.contains(pointer) }
        chip.move(to: pointer, offWindows: window == nil)
        var next: Drop?
        if let window {
            if let controller = window.windowController as? WindowController,
               Self.strip(pointer, in: window).y < StripMotion.height {
                next = .strip(controller)
                controller.strip.openGap(for: tab, at: chip.chipFrame.midX - window.frame.minX)
            }
        } else {
            next = .window
        }
        if case .strip(let over) = drop, next != drop { over.strip.closeGap() }
        drop = next
    }

    /// Lands the tab where the pointer let it go.
    func end() {
        switch drop {
        case .strip(let target) where target === source:
            putBack(at: source.strip.gap?.index)
        case .strip(let target):
            guard let index = target.strip.gap?.index, let gap = target.strip.gapFrame, let window = target.window else {
                return cancel()
            }
            let (tab, source) = (tab, source)
            chip.settle(into: Self.screen(gap, in: window), sliding: true) {
                Workspace.shared.move(tab, from: source.model, to: target.model, at: index)
                target.strip.sync(width: target.strip.width)
                window.makeKeyAndOrderFront(nil)
            }
        case .window:
            guard let window = source.window else { return cancel() }
            let (tab, source) = (tab, source)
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

    /// Puts the tab back where it was, selected, as Esc does.
    func cancel() {
        if case .strip(let over) = drop, over !== source { over.strip.closeGap() }
        putBack(at: nil)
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
