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
                window.performDrag(with: event)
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
            let point = location(event)
            if let id = closing {
                closing = nil
                if let slot = motion.slots.first(where: { $0.id == id && !$0.isClosing }),
                   motion.closeFrame(of: slot).contains(point) {
                    close(slot.tab, holding: true)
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

        /// What else a new tab can be: a location to open, or a favorite or recent one.
        private func newTabMenu() -> NSMenu {
            let workspace = Workspace.shared
            let model = model
            let menu = NSMenu()
            menu.addItem(Item("New Terminal Tab", Symbol.newTab) { workspace.newTab(in: model) })
            menu.addItem(Item("Open Location", Symbol.openLocation) { model.isLocating = true })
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

        /// Closes a tab, once its window has asked when a program in it is running. A click on its close button holds
        /// the strip for the next click when the tab closes at once, and not after a sheet has taken the click.
        private func close(_ tab: Tab, holding: Bool = false) {
            let workspace = Workspace.shared
            var asked = false
            workspace.controller(of: model)?.close(tab.orderedSplits, titled: WindowController.closing(tab.shownTitle)) {
                if holding, !asked { self.motion.holdForClose() }
                workspace.close(tab, in: self.model)
            }
            // The tab closed already unless the window is asking.
            asked = true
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
            motion.slot(at: point).map { tip(for: $0.tab) } ?? ""
        }

        /// A tab's title, and under it the folder or address its focused split shows.
        private func tip(for tab: Tab) -> String {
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

        // MARK: Accessibility

        /// Each tab's element, kept by tab, so VoiceOver stays on a tab as the strip changes around it.
        private var elements: [UUID: TabElement] = [:]

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
        override func accessibilityLabel() -> String? { "Tabs" }
        override func accessibilityFrame() -> NSRect { screenFrame(motion.capsuleFrame) }
        override func accessibilityChildren() -> [Any]? { tabElements() }
        override func accessibilityTabs() -> [Any]? { tabElements() }

        override func accessibilityHitTest(_ point: NSPoint) -> Any? {
            // AppKit hit-tests on the main thread and keeps the element there.
            nonisolated(unsafe) var element: Any?
            MainActor.assumeIsolated { element = self.element(at: point) }
            return element
        }

        /// The close button or tab at a point on the screen, the strip between tabs, or nil outside the capsule.
        private func element(at point: NSPoint) -> Any? {
            guard let window else { return nil }
            let local = convert(window.convertPoint(fromScreen: point), from: nil)
            guard motion.capsuleFrame.contains(local) else { return nil }
            guard let slot = motion.slot(at: local), let element = tabElements().first(where: { $0.id == slot.id }) else {
                return self
            }
            return motion.canClose(slot) && motion.closeFrame(of: slot).contains(local) ? element.closeButton : element
        }

        private func tabElements() -> [TabElement] {
            let slots = motion.slots.filter { !$0.isClosing }
            elements = Dictionary(uniqueKeysWithValues: slots.map { ($0.id, elements[$0.id] ?? TabElement(self, $0.id)) })
            return slots.compactMap { elements[$0.id] }
        }

        private func screenFrame(_ rect: CGRect) -> NSRect {
            window?.convertToScreen(convert(rect, to: nil)) ?? .zero
        }

        /// A tab's title, then what its icon shows and whether a split fills it, as VoiceOver reads them.
        private static func label(of tab: Tab) -> String {
            var words = [tab.shownTitle]
            if case .terminal(let client) = tab.focused.content, let progress = client.progress {
                switch progress.state {
                case .normal: words.append("\(progress.percent)%")
                case .error: words += ["\(progress.percent)%", "Failed"]
                case .paused: words += ["\(progress.percent)%", "Paused"]
                case .indeterminate: words.append("In progress")
                }
            } else if let mark = tab.mark {
                words.append(mark.name)
            } else if tab.hasUnseenOutput {
                words.append("Activity")
            }
            if tab.isMaximized { words.append("Maximized") }
            return words.joined(separator: ", ")
        }

        /// Reads a tab on the main actor, where AppKit asks its elements, or gives nil once it's closing or gone.
        nonisolated fileprivate func read<T: Sendable>(_ id: UUID, _ body: @MainActor (Control, StripMotion.Slot) -> T?) -> T? {
            MainActor.assumeIsolated {
                motion.slots.first { $0.id == id && !$0.isClosing }.flatMap { body(self, $0) }
            }
        }

        /// A tab as VoiceOver and Full Keyboard Access find it: a tab button named by its title, selected or not, that a
        /// press selects, with the menu a right-click shows and, unless it's pinned or the window's last, a button that
        /// closes it.
        final class TabElement: NSAccessibilityElement {
            private unowned let control: Control
            fileprivate let id: UUID
            fileprivate let closeButton: CloseButton

            init(_ control: Control, _ id: UUID) {
                self.control = control
                self.id = id
                closeButton = CloseButton(control, id)
                super.init()
                closeButton.setAccessibilityParent(self)
            }

            override func isAccessibilityElement() -> Bool { true }
            override func isAccessibilityEnabled() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
            override func accessibilitySubrole() -> NSAccessibility.Subrole? { .tabButtonSubrole }
            override func accessibilityLabel() -> String? { control.read(id) { Control.label(of: $1.tab) } }
            override func accessibilityHelp() -> String? {
                control.read(id) { $0.tip(for: $1.tab).split(separator: "\n").dropFirst().joined() }
            }
            override func accessibilityValue() -> Any? { NSNumber(value: isAccessibilitySelected()) }
            override func isAccessibilitySelected() -> Bool { control.read(id) { $0.model.selection == $1.id } ?? false }
            override func accessibilityParent() -> Any? { control }
            override func accessibilityFrame() -> NSRect {
                control.read(id) { $0.screenFrame($0.motion.frame(of: $1)) } ?? .zero
            }
            override func accessibilityChildren() -> [Any]? {
                control.read(id) { $0.motion.canClose($1) } == true ? [closeButton] : []
            }

            override func accessibilityPerformPress() -> Bool {
                control.read(id) { control, slot in
                    control.model.selection = slot.id
                    return true
                } ?? false
            }

            override func accessibilityPerformShowMenu() -> Bool {
                control.read(id) { control, slot in
                    let frame = control.motion.frame(of: slot)
                    control.menu(for: slot.tab).popUp(positioning: nil, at: CGPoint(x: frame.minX, y: frame.maxY), in: control)
                    return true
                } ?? false
            }
        }

        final class CloseButton: NSAccessibilityElement {
            private unowned let control: Control
            private let id: UUID

            init(_ control: Control, _ id: UUID) {
                self.control = control
                self.id = id
                super.init()
            }

            override func isAccessibilityElement() -> Bool { true }
            override func isAccessibilityEnabled() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .button }
            override func accessibilitySubrole() -> NSAccessibility.Subrole? { .closeButton }
            override func accessibilityLabel() -> String? { "Close Tab" }
            override func accessibilityFrame() -> NSRect {
                control.read(id) { $0.screenFrame($0.motion.closeFrame(of: $1)) } ?? .zero
            }

            override func accessibilityPerformPress() -> Bool {
                control.read(id) { control, slot in
                    guard control.motion.canClose(slot) else { return false }
                    control.close(slot.tab)
                    return true
                } ?? false
            }
        }
    }

    /// A menu item that runs a closure, with its action's symbol. A contextual menu shows no shortcuts.
    private final class Item: NSMenuItem {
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
