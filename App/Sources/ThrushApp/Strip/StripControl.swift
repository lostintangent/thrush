import AppKit
import SwiftUI

/// The AppKit view over the strip that takes the pointer: hover, a press on a tab or its close or sound button, dragging
/// a tab, its menu and tooltip, scrolling the tabs, New Tab and the corner's capsule, and dragging or zooming the
/// window from the empty row. What the selected tab offers at the trailing end takes its own clicks.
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
        /// The tab whose sound button is pressed and where, which mutes or unmutes the tab if the press ends on it, or
        /// picks the tab up once it travels.
        private var muting: (id: UUID, point: CGPoint)?
        /// The button pressed, which acts if the press ends on it.
        private var pressed: StripMotion.Button?
        /// Where the pointer and the window were at a press on the empty row, which moves the window once the pointer
        /// moves, and whether the window server has been offered the drag. On some Macs it takes a drag it's handed
        /// from a drag event, and on others it declines at once, so the strip moves the window itself.
        private var windowMove: (mouse: CGPoint, origin: CGPoint, isOffered: Bool)?
        /// Where the tabs' and New Tab's tooltips are, and the corner's halves', which follow the trailing edge.
        private var tips: [CGRect] = []
        private var cornerTips: [(frame: CGRect, tag: NSView.ToolTipTag)] = []

        init(window: Window, motion: StripMotion) {
            model = window
            self.motion = motion
            super.init(frame: .zero)
            motion.onLayout = { [weak self] in self?.updateToolTips() }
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
            return self
        }

        private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseEntered(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseMoved(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseExited(with event: NSEvent) { motion.pointerMoved(to: nil) }

        override func mouseDown(with event: NSEvent) {
            windowMove = nil
            pressed = nil
            muting = nil
            let point = location(event)
            motion.pointerMoved(to: point)
            if let button = motion.button(at: point) {
                // The chevron opens New Tab's list as it's pressed, as a menu's button does, and so does a
                // Control-click on New Tab, as a secondary click does.
                if button == .newTabList || button == .newTab && event.modifierFlags.contains(.control) {
                    motion.showsNewTabList = true
                } else {
                    pressed = button
                }
                return
            }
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
                // Nor does a click on its sound button.
                if motion.hasSoundButton(slot), motion.soundFrame(of: slot).contains(point) {
                    muting = (slot.id, point)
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
            // A press on a sound button that travels picks its tab up, as a press anywhere on a tab does.
            if let muting {
                let point = location(event)
                guard hypot(point.x - muting.point.x, point.y - muting.point.y) >= StripMotion.liftDistance,
                      let slot = motion.slots.first(where: { $0.id == muting.id && !$0.isClosing }) else { return }
                self.muting = nil
                motion.press(slot, at: muting.point)
            }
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
            if let button = pressed {
                pressed = nil
                guard motion.button(at: point) == button else { return }
                let controller = Workspace.shared.controller(of: model)
                switch button {
                case .settings: controller?.toggleSettings(selectingFirst: false)
                case .palette: controller?.palette.toggle()
                case .newTab, .newTabList: Workspace.shared.newTab(in: model)
                }
                return
            }
            if let id = closing {
                closing = nil
                if let slot = motion.slots.first(where: { $0.id == id && !$0.isClosing }),
                   motion.closeFrame(of: slot).contains(point) {
                    close(slot.tab)
                }
                return
            }
            if let muting {
                self.muting = nil
                if let slot = motion.slots.first(where: { $0.id == muting.id && !$0.isClosing }),
                   motion.hasSoundButton(slot), motion.soundFrame(of: slot).contains(point) {
                    Workspace.shared.toggleMute(slot.tab)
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

        /// A secondary click on New Tab opens its list, as its chevron does.
        override func rightMouseDown(with event: NSEvent) {
            guard let button = motion.button(at: location(event)), button == .newTab || button == .newTabList else {
                return super.rightMouseDown(with: event)
            }
            motion.showsNewTabList = true
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let point = location(event)
            guard let slot = motion.slot(at: point) else { return nil }
            return menu(for: slot.tab)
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
            if tab.isPlayingSound || tab.isMuted {
                menu.addItem(Item(tab.offersMute ? "Mute Tab" : "Unmute Tab", tab.offersMute ? Symbol.mute : Symbol.unmute) {
                    workspace.toggleMute(tab)
                })
            }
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
            let (plus, chevron) = motion.newTabFrame.divided(atDistance: StripMotion.capsuleHeight, from: .minXEdge)
            let tips = motion.slots.filter { !$0.isClosing }.flatMap { slot in
                let frame = motion.frame(of: slot).intersection(visible)
                guard !slot.isPinned else { return [frame] }
                // Where a sound button would be is a rect apart, so its tooltip shows as the pointer comes onto it.
                let button = motion.soundFrame(of: slot)
                let (before, rest) = frame.divided(atDistance: max(0, button.minX - frame.minX), from: .minXEdge)
                let (column, after) = rest.divided(atDistance: button.width, from: .minXEdge)
                return [before, column, after]
            }.filter { !$0.isEmpty } + [plus, chevron]
            // A resize that leaves every tab in place leaves their tooltips alone, and moves only the corner's.
            if tips != self.tips {
                self.tips = tips
                removeAllToolTips()
                cornerTips = []
                for frame in tips { addToolTip(frame, owner: self, userData: nil) }
            }
            let corner = motion.cornerFrame
            let (settings, palette) = corner.divided(atDistance: corner.width / 2, from: .minXEdge)
            guard [settings, palette] != cornerTips.map(\.frame) else { return }
            for tip in cornerTips { removeToolTip(tip.tag) }
            cornerTips = [settings, palette].map { ($0, addToolTip($0, owner: self, userData: nil)) }
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData: UnsafeMutableRawPointer?) -> String {
            switch motion.button(at: point) {
            case .newTab: return "New Tab"
            case .newTabList: return "More ways to open a tab"
            case .settings: return "Settings"
            case .palette: return "Command Palette"
            case nil: break
            }
            guard let slot = motion.slot(at: point) else { return "" }
            let button = motion.soundFrame(of: slot)
            if motion.hasSoundButton(slot), button.minX <= point.x, point.x < button.maxX {
                return slot.tab.offersMute ? "Mute Tab" : "Unmute Tab"
            }
            let tab = slot.tab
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
