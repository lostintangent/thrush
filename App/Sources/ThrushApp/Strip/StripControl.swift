import AppKit
import SwiftUI

/// The AppKit view over the strip that takes the pointer: hover, a press on a tab or its close button, dragging a tab,
/// its menu and tooltip, scrolling the tabs, and dragging or zooming the window from the empty row. New Tab takes its
/// own clicks and holds, and this view shows its menu for them and for a secondary click on it. The trailing end takes
/// its own clicks.
struct StripControl: NSViewRepresentable {
    let window: Window
    let motion: StripMotion

    func makeNSView(context: Context) -> Control { Control(window: window, motion: motion) }
    func updateNSView(_ view: Control, context: Context) {}

    final class Control: NSView, NSViewToolTipOwner {
        let model: Window
        let motion: StripMotion
        /// The tab whose close button is pressed, which closes if the press ends on it.
        private var closing: UUID?
        /// Where the pointer and the window were at a press on the empty row, which moves the window once the pointer
        /// moves, and whether the window server has been offered the drag. On some Macs it takes a drag it's handed
        /// from a drag event, and on others it declines at once, so the strip moves the window itself.
        private var windowMove: (mouse: CGPoint, origin: CGPoint, isOffered: Bool)?
        /// Where the tabs' tooltips are.
        private var tips: [CGRect] = []

        init(window: Window, motion: StripMotion) {
            model = window
            self.motion = motion
            super.init(frame: .zero)
            motion.onLayout = { [weak self] in self?.updateToolTips() }
            motion.showNewTabMenu = { [weak self] in self?.showNewTabMenu() }
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            motion.attach(to: self)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways,
                                                                  .inVisibleRect], owner: self))
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local), !motion.trailingFrame.contains(local) else { return nil }
            // The title field of a tab being renamed takes its own clicks.
            if let renaming = model.renaming, let slot = motion.slots.first(where: { $0.id == renaming }),
               motion.frame(of: slot).contains(local) {
                return nil
            }
            guard motion.newTabFrame.contains(local) else { return self }
            // New Tab, under this view, takes its own clicks, and this view only a secondary one, to show its menu.
            guard let event = NSApp.currentEvent else { return nil }
            let secondary = event.type == .rightMouseDown
                || event.type == .leftMouseDown && event.modifierFlags.contains(.control)
            return secondary ? self : nil
        }

        private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseEntered(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseMoved(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseExited(with event: NSEvent) { motion.pointerMoved(to: nil) }

        override func mouseDown(with event: NSEvent) {
            windowMove = nil
            let point = location(event)
            motion.pointerMoved(to: point)
            // A click away from a tab being renamed keeps its title, and gives the keyboard back to the split.
            if model.renaming != nil, let controller = Workspace.shared.controller(of: model) {
                controller.focus(model.selectedTab.focus)
            }
            if let slot = motion.slot(at: point) {
                // A click on a close button doesn't select its tab first.
                if motion.hover == slot.id, motion.canClose(slot), motion.closeFrame(of: slot).contains(point) {
                    closing = slot.id
                    return
                }
                // A double-click on the selected tab's title renames the tab.
                if event.clickCount == 2, !slot.isPinned, model.selection == slot.id {
                    model.renaming = slot.id
                    return
                }
                motion.press(slot, at: point)
                return
            }
            guard !motion.capsuleFrame.contains(point), let window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                windowMove = (NSEvent.mouseLocation, window.frame.origin, false)
            }
        }

        override func scrollWheel(with event: NSEvent) {
            guard motion.capsuleFrame.contains(location(event)) else { return super.scrollWheel(with: event) }
            // Down and right both go toward the last tab, and a mouse's wheel turns by lines of 10 points, as a scroll
            // view's do.
            let across = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            let delta = -(across ? event.scrollingDeltaX : event.scrollingDeltaY)
            motion.scroll(by: event.hasPreciseScrollingDeltas ? delta : delta * 10)
        }

        override func mouseDragged(with event: NSEvent) {
            if let move = windowMove, let window {
                if !move.isOffered {
                    windowMove?.isOffered = true
                    window.performDrag(with: event)
                    // Once the window server has moved the window, the drag is over.
                    guard window.frame.origin == move.origin else {
                        windowMove = nil
                        return
                    }
                }
                // The window follows the pointer, and its top stays below the menu bar of the screen the pointer is on.
                let mouse = NSEvent.mouseLocation
                let frame = CGRect(origin: CGPoint(x: move.origin.x + mouse.x - move.mouse.x,
                                                   y: move.origin.y + mouse.y - move.mouse.y), size: window.frame.size)
                let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? window.screen
                window.setFrameOrigin(window.constrainFrameRect(frame, to: screen).origin)
                return
            }
            guard closing == nil else { return }
            let controller = Workspace.shared.controller(of: model)
            if let move = controller?.move { return move.drag(to: NSEvent.mouseLocation) }
            guard let torn = motion.drag(to: location(event)), let controller, let move = Move(torn, from: controller) else {
                return
            }
            controller.move = move
            move.drag(to: NSEvent.mouseLocation)
        }

        override func mouseUp(with event: NSEvent) {
            windowMove = nil
            let point = location(event)
            if let id = closing {
                closing = nil
                if let slot = motion.slots.first(where: { $0.id == id && !$0.isClosing }),
                   motion.closeFrame(of: slot).contains(point) {
                    close(slot.tab)
                }
                return
            }
            if let controller = Workspace.shared.controller(of: model), let move = controller.move {
                controller.move = nil
                return move.end()
            }
            if motion.endPress() { Workspace.shared.save() }
        }

        // MARK: Menu and tooltips

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = location(event)
            if motion.newTabFrame.contains(point) { return newTabMenu() }
            guard let slot = motion.slot(at: point) else { return nil }
            return menu(for: slot.tab)
        }

        /// Shows New Tab's menu below it, as a toolbar button's menu opens.
        private func showNewTabMenu() {
            let frame = motion.newTabFrame
            newTabMenu().popUp(positioning: nil, at: CGPoint(x: frame.minX, y: frame.maxY + 4), in: self)
        }

        /// What else a new tab can be: a page, or a favorite or recent location.
        private func newTabMenu() -> NSMenu {
            let workspace = Workspace.shared
            let model = model
            let menu = NSMenu()
            menu.addItem(Item("New Terminal Tab", Symbol.newTab) { workspace.newTab(in: model) })
            menu.addItem(Item("New Web Tab", Symbol.page) { workspace.newPage(in: model) })
            for (title, locations) in [("Favorites", workspace.favorites), ("Recents", workspace.lastOpened)]
            where !locations.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: title))
                for location in locations {
                    menu.addItem(Item(location.text, Symbol.of(location)) { workspace.open(location, in: model) })
                }
            }
            return menu
        }

        private func menu(for tab: Tab) -> NSMenu {
            let workspace = Workspace.shared
            let model = model
            let menu = NSMenu()
            menu.addItem(Item("New Tab After", Symbol.newTab) { workspace.newTab(in: model, after: tab) })
            menu.addItem(.separator())
            menu.addItem(Item("Split Right", Symbol.splitRight) {
                model.selection = tab.id
                workspace.split(model, on: .horizontal)
            })
            menu.addItem(Item("Split Down", Symbol.splitDown) {
                model.selection = tab.id
                workspace.split(model, on: .vertical)
            })
            menu.addItem(.separator())
            // A pinned tab shows no title to rename.
            if !tab.isPinned {
                menu.addItem(Item("Rename Tab", Symbol.renameTab) {
                    model.selection = tab.id
                    model.renaming = tab.id
                })
            }
            menu.addItem(Item(tab.isPinned ? "Unpin Tab" : "Pin Tab", tab.isPinned ? Symbol.unpin : Symbol.pin) {
                workspace.pin(tab, in: model)
            })
            let colors = NSMenu()
            let project = Item("Project") { workspace.color(tab, nil) }
            project.state = tab.color == nil ? .on : .off
            colors.addItem(project)
            colors.addItem(.separator())
            let scheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
            for tint in Tint.allCases {
                let item = Item(tint.name) { workspace.color(tab, tint) }
                item.image = Self.swatch(NSColor(tint.color(scheme)))
                item.state = tab.color == tint ? .on : .off
                colors.addItem(item)
            }
            let color = NSMenuItem(title: "Tab Color", action: nil, keyEquivalent: "")
            color.image = Symbol.image(Symbol.tabColor)
            color.submenu = colors
            menu.addItem(color)
            if let location = tab.focused.location {
                let isFavorite = workspace.isFavorite(location.url)
                menu.addItem(Item(isFavorite ? "Remove from Favorites" : "Add to Favorites",
                                  isFavorite ? Symbol.unfavorite : Symbol.favorite) {
                    workspace.toggleFavorite(location)
                })
            }
            menu.addItem(.separator())
            let move = Item("Move Tab to New Window", Symbol.moveToNewWindow) { workspace.moveToNewWindow(tab, from: model) }
            move.isEnabled = model.tabs.count > 1
            menu.addItem(move)
            menu.addItem(.separator())
            let close = Item("Close Tab", Symbol.close) { [weak self] in self?.close(tab) }
            close.isEnabled = model.tabs.count > 1
            menu.addItem(close)
            let closing = model.tabs.filter { $0.id != tab.id && !$0.isPinned }
            // Close Tab's symbol stands for both.
            let others = Item("Close Other Tabs") {
                let title = closing.count == 1 ? WindowController.closing(closing[0].shownTitle) : "Close \(closing.count) tabs?"
                workspace.controller(of: model)?.close(closing.flatMap(\.orderedSplits), titled: title) {
                    // The tab may have closed on its own while the sheet asked.
                    if model.tabs.contains(where: { $0 === tab }) { workspace.closeOthers(tab, in: model) }
                }
            }
            others.isEnabled = !closing.isEmpty
            menu.addItem(others)
            menu.autoenablesItems = false
            return menu
        }

        /// Closes a tab, once its window has asked when a program in it is running.
        private func close(_ tab: Tab) {
            let workspace = Workspace.shared
            workspace.controller(of: model)?.close(tab.orderedSplits, titled: WindowController.closing(tab.shownTitle)) {
                workspace.close(tab, in: self.model)
            }
        }

        private static func swatch(_ color: NSColor) -> NSImage {
            NSImage(size: CGSize(width: 12, height: 12), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }

        private func updateToolTips() {
            let visible = motion.capsuleFrame
            let tips = motion.slots.filter { !$0.isClosing }.map { motion.frame(of: $0).intersection(visible) }
                .filter { !$0.isEmpty }
            // A resize that leaves every tab in place leaves their tooltips alone.
            guard tips != self.tips else { return }
            self.tips = tips
            removeAllToolTips()
            for frame in tips { addToolTip(frame, owner: self, userData: nil) }
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData: UnsafeMutableRawPointer?) -> String {
            guard let tab = motion.slot(at: point)?.tab else { return "" }
            switch tab.focused.content {
            case .terminal:
                guard let folder = tab.focused.folder?.path(percentEncoded: false) else { return tab.shownTitle }
                let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
                let path = folder.hasPrefix(home) ? "~/" + folder.dropFirst(home.count) : folder
                return tab.shownTitle + "\n" + (path.hasSuffix("/") && path.count > 2 ? String(path.dropLast()) : path)
            case .page(let page):
                return tab.shownTitle + "\n" + page.address.absoluteString
            }
        }
    }

    /// A menu item that runs a closure, with its action's symbol. A contextual menu shows no shortcuts.
    final class Item: NSMenuItem {
        private let handler: () -> Void

        init(_ title: String, _ symbol: String? = nil, _ handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            image = symbol.flatMap(Symbol.image)
            target = self
        }

        required init(coder: NSCoder) { fatalError() }

        @objc private func run() { handler() }
    }
}
