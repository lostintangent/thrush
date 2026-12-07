import AppKit
import SwiftUI
import Thrush
import WebKit

/// The window's one row of controls, on glass over the canvas: the window buttons, a capsule holding every tab, New
/// Tab, and at the trailing end what the selected tab offers. ``StripMotion`` says where everything is, and an AppKit
/// view over the row takes the pointer, so a press lands where tabs are going rather than where they're drawn.
struct Strip: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                TabsCapsule(motion: motion)
                TabsLayer(motion: motion)
                LiftedTab(motion: motion)
                StripControl(window: window, motion: motion)
                NewTabButton(window: window, motion: motion)
                TrailingEnd(window: window, motion: motion, controller: controller)
            }
            .coordinateSpace(.named(Strip.space))
            .onChange(of: Layout(window: window, width: proxy.size.width), initial: true) { _, layout in
                motion.sync(window, width: layout.width)
            }
        }
        .frame(height: StripMotion.height)
    }

    nonisolated static let space = "Strip"

    /// What the strip lays out from.
    private struct Layout: Equatable {
        let tabs: [UUID]
        let pinned: [Bool]
        let selection: UUID
        let width: Double

        @MainActor init(window: Window, width: Double) {
            tabs = window.tabs.map(\.id)
            pinned = window.tabs.map(\.isPinned)
            selection = window.selection
            self.width = width
        }
    }
}

/// The glass the tabs sit in, which wraps them as they come and go.
private struct TabsCapsule: View {
    let motion: StripMotion

    var body: some View {
        Color.clear
            .frame(width: motion.capsuleWidth, height: StripMotion.capsuleHeight)
            .surface(Capsule())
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
            ForEach(motion.rows) { row in
                TabRow(row: row, motion: motion)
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
        .allowsHitTesting(false)
    }
}

/// The selected tab's brighter fill, washed with its tint, which glides between tabs.
private struct SelectionFill: View {
    let motion: StripMotion

    var body: some View {
        let selected = motion.rows.first { $0.id == motion.selection }
        let hidden = motion.lifted != nil && motion.lifted == motion.selection
        TabFill(from: motion.washFrom, to: selected?.tab.tint, wash: motion.wash.value)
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

/// One tab where the strip has it, with a faint fill under the pointer.
private struct TabRow: View {
    let row: StripMotion.Row
    let motion: StripMotion

    var body: some View {
        let isSelected = motion.selection == row.id
        let isHovered = motion.hover == row.id
        TabLabel(tab: row.tab, isPinned: row.isPinned, isSelected: isSelected,
                 showsClose: isHovered && motion.canClose(row))
            .frame(width: max(0, row.fadeWidth ?? row.width.value), height: StripMotion.tabHeight,
                   alignment: row.isPinned ? .center : .leading)
            .background { if isHovered && !isSelected { Capsule().fill(.primary.opacity(0.07)) } }
            .clipShape(Capsule())
            .opacity(row.ink.value * (motion.lifted == row.id ? 0 : 1))
            .animation(.easeInOut(duration: 0.15)) { $0.opacity(motion.isUnderField(motion.frame(of: row)) ? 0 : 1) }
            .offset(x: row.x.value)
    }
}

/// The line between the pinned tabs and the rest.
private struct PinnedHairline: View {
    let motion: StripMotion

    var body: some View {
        let rows = motion.rows.filter { !$0.isClosing }
        if rows.first?.isPinned == true, let first = rows.first(where: { !$0.isPinned }) {
            Capsule()
                .fill(.primary.opacity(0.14))
                .frame(width: 1, height: 14)
                .offset(x: first.x.value - StripMotion.gap - (StripMotion.hairline + 1) / 2 + 0.5, y: 7)
        }
    }
}

/// A dragged tab, lifted onto its own glass over the strip so the tabs it passes don't show through it.
private struct LiftedTab: View {
    let motion: StripMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let id = motion.lifted, let row = motion.rows.first(where: { $0.id == id }) {
            let lift = motion.lift.value
            let x = motion.held == id ? motion.heldX : row.x.value
            let reduces = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            TabLabel(tab: row.tab, isPinned: row.isPinned, isSelected: true, showsClose: false)
                .frame(width: row.width.value, height: StripMotion.tabHeight,
                       alignment: row.isPinned ? .center : .leading)
                .background {
                    ZStack {
                        Color.clear.surface(Capsule()).opacity(lift)
                        TabFill(to: row.tab.tint)
                    }
                }
                .shadow(color: .black.opacity(0.28 * lift), radius: 10, y: 5)
                .scaleEffect(reduces ? 1 : 1 + 0.04 * lift)
                .offset(x: StripMotion.tabsX + x - motion.scroll.value, y: StripMotion.tabsY)
                .allowsHitTesting(false)
        }
    }
}

/// What a tab shows: its icon or mark, and its title, which fades out at its end when it doesn't fit.
struct TabLabel: View {
    let tab: Tab
    let isPinned: Bool
    let isSelected: Bool
    let showsClose: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 6) {
            icon
            if !isPinned {
                title.fadesOut()
                if tab.isZoomed {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, isPinned ? 0 : 9)
    }

    private var title: some View {
        Text(tab.title)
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
        } else if case .terminal(let session) = tab.focused.content, let progress = session.progress {
            ProgressRing(progress: progress, tint: tab.tint?.color(scheme) ?? .accentColor)
        } else {
            let unseen = tab.hasUnseenOutput
            SplitIcon(split: tab.focused, tint: tab.tint)
                .overlay(alignment: .topTrailing) {
                    if unseen { ActivityDot(tint: tab.tint?.color(scheme) ?? .accentColor) }
                }
                .animation(.easeOut(duration: 0.2), value: unseen)
        }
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

/// The mark of output that arrived in a tab nobody was looking at, a dot at its icon's corner that grows in as it
/// arrives, or fades in with Reduce Motion.
private struct ActivityDot: View {
    let tint: Color
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let theme = scheme == .dark ? TerminalTheme.dark : TerminalTheme.light
        Circle()
            .fill(tint)
            .frame(width: 6, height: 6)
            .overlay(Circle().stroke(Color(theme.palette.background).opacity(0.9), lineWidth: 1.5))
            .offset(x: 2.5, y: -2)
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

/// New Tab, a glass circle that follows the capsule's trailing edge. A click opens a terminal, and holding it or a
/// secondary click shows what else a tab can be, as a toolbar button with a menu does.
private struct NewTabButton: View {
    let window: Window
    let motion: StripMotion

    var body: some View {
        let isCovered = motion.isUnderField(motion.newTabFrame)
        Menu {
            items
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .medium))
                .frame(width: StripMotion.newTabSize, height: StripMotion.newTabSize)
                .contentShape(Circle())
        } primaryAction: {
            Workspace.shared.newTab(in: window)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.primary.opacity(0.85))
        .surface(Circle(), interactive: true)
        .focusable(false)
        .accessibilityLabel("New Tab")
        .help("New Tab. Hold for more")
        .contextMenu { items }
        .animation(.easeInOut(duration: 0.15)) { $0.opacity(isCovered ? 0 : 1) }
        .allowsHitTesting(!isCovered)
        .offset(x: motion.newTabX, y: StripMotion.capsuleY)
    }

    @ViewBuilder private var items: some View {
        Button("New Terminal Tab") { Workspace.shared.newTab(in: window) }
        Button("Open Location") { motion.isLocating = true }
    }
}

/// What the selected tab offers at the strip's trailing end: the location field while it's open, and a page's
/// controls.
private struct TrailingEnd: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController

    var body: some View {
        let split = window.selectedTab.focused
        let room = motion.width - StripMotion.spacing - (motion.newTabFrame.maxX + StripMotion.spacing)
        ZStack(alignment: .trailing) {
            if motion.isLocating {
                LocationField(window: window, motion: motion, controller: controller)
                    .transition(.opacity)
            } else if case .page(let page) = split.content {
                // A page's controls stay out of sight until the pointer comes to the strip, or while it loads.
                PageControls(page: page, isCompact: room < PageControls.width) { motion.isLocating = true }
                    .opacity(motion.isPointerNear || page.web.isLoading ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: motion.isPointerNear || page.web.isLoading)
                    .transition(.opacity)
                    .id(split.id)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: motion.isLocating)
        .animation(.easeInOut(duration: 0.15), value: split.id)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Strip.space)) } action: { motion.trailingFrame = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, StripMotion.spacing)
    }
}

/// A page's icon, or a globe until it has one.
private struct PageIcon: View {
    let page: Page
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let icon = page.icon {
                Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "globe").font(.system(size: 12.5 * size / 16, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Back, forward, the page's icon and address and reload, in one glass capsule, with the page's loading along its
/// bottom.
private struct PageControls: View {
    let page: Page
    let isCompact: Bool
    let showsField: () -> Void

    static let width: CGFloat = 268

    var body: some View {
        HStack(spacing: 0) {
            let web = page.web
            control("Back", "chevron.left", enabled: !web.backForwardList.backList.isEmpty) { web.goBack() }
            control("Forward", "chevron.right", enabled: !web.backForwardList.forwardList.isEmpty) { web.goForward() }
            if !isCompact {
                Button(action: showsField) {
                    HStack(spacing: 6) {
                        PageIcon(page: page)
                        Text(page.address.host(percentEncoded: false) ?? "")
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(page.address.absoluteString)
            }
            if web.isLoading {
                control("Stop", "xmark", enabled: true) { web.stopLoading() }
            } else {
                control("Reload", "arrow.clockwise", enabled: true, action: page.reload)
            }
        }
        .padding(.horizontal, 6)
        .frame(width: isCompact ? nil : Self.width, height: StripMotion.capsuleHeight)
        .overlay(alignment: .bottomLeading) {
            GeometryReader { proxy in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: proxy.size.width * page.web.estimatedProgress, height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .opacity(page.web.isLoading ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: page.web.isLoading)
            }
        }
        .clipShape(Capsule())
        .surface(Capsule())
        .focusable(false)
    }

    private func control(_ name: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: StripMotion.capsuleHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AnyShapeStyle(.primary.opacity(0.85)) : AnyShapeStyle(.tertiary))
        .disabled(!enabled)
        .help(name)
    }
}

/// The field ⌘L opens, which takes an address or a folder. A page loads an address in place, and a terminal opens
/// what's typed in a tab beside it, or with ⌥Return in a split.
private struct LocationField: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController
    @State private var width: CGFloat

    init(window: Window, motion: StripMotion, controller: WindowController) {
        self.window = window
        self.motion = motion
        self.controller = controller
        // It grows from the trailing end's controls, or from a circle where there are none. With Reduce Motion it
        // only fades in, at its own width.
        let reduces = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        _width = State(initialValue: reduces ? StripMotion.fieldWidth
                                             : max(StripMotion.capsuleHeight, motion.trailingFrame.width))
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Field(text: address, open: open, close: close, begin: controller.cancelFocus) { motion.isLocating = false }
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: StripMotion.capsuleHeight, alignment: .leading)
        .clipShape(Capsule())
        .surface(Capsule())
        .overlay(Capsule().stroke(Color.accentColor.opacity(0.75), lineWidth: 3).padding(-1.5))
        .onAppear { withAnimation(Motion.animation(Motion.glide)) { width = StripMotion.fieldWidth } }
    }

    /// The field's text. It takes the keyboard as it lands in the window, with its text selected, ahead of a split the
    /// keyboard was on its way to. It opens what it holds on Return, or in a split on ⌥Return, and closes on Esc, or
    /// once the keyboard goes elsewhere and stays there.
    private struct Field: NSViewRepresentable {
        let text: String
        let open: (String, Bool) -> Void
        let close: () -> Void
        let begin: () -> Void
        let end: () -> Void

        func makeNSView(context: Context) -> Editor {
            let field = Editor(string: text)
            field.placeholderString = "Address or folder"
            field.font = .systemFont(ofSize: 13)
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.cell?.isScrollable = true
            field.delegate = context.coordinator
            field.begin = begin
            return field
        }

        func updateNSView(_ field: Editor, context: Context) { context.coordinator.field = self }

        func makeCoordinator() -> Coordinator { Coordinator(field: self) }

        final class Editor: NSTextField {
            var begin: () -> Void = {}

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                guard window != nil else { return }
                begin()
                window?.makeFirstResponder(self)
            }
        }

        final class Coordinator: NSObject, NSTextFieldDelegate {
            var field: Field

            init(field: Field) { self.field = field }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
                switch selector {
                case #selector(NSResponder.insertNewline(_:)): field.open(control.stringValue, false)
                case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): field.open(control.stringValue, true)
                case #selector(NSResponder.cancelOperation(_:)): field.close()
                default: return false
                }
                return true
            }

            func controlTextDidEndEditing(_ notification: Notification) { field.end() }
        }
    }

    /// What the field starts with, a page's address or nothing.
    private var address: String {
        guard case .page(let page) = window.selectedTab.focused.content else { return "" }
        return page.address.absoluteString
    }

    private func open(_ text: String, inSplit: Bool) {
        let workspace = Workspace.shared
        let entry = text.trimmingCharacters(in: .whitespaces)
        if let folder = Workspace.folder(from: entry) {
            let split = workspace.terminal(in: folder)
            if inSplit { workspace.openSplit(split, in: window) } else {
                window.insert(Tab(split))
                workspace.save()
            }
        } else if let url = Workspace.address(from: entry) {
            if inSplit {
                workspace.openSplit(workspace.page(url), in: window)
            } else if case .page(let page) = window.selectedTab.focused.content {
                page.load(url)
                workspace.save()
            } else {
                workspace.openPage(url, in: window)
            }
        }
        close()
    }

    /// Gives the keyboard back to the focused split, or to the one the field just opened. The field fades out after
    /// it closes, so it lets the keyboard go now, and what's typed until the split takes it waits for the split.
    private func close() {
        guard motion.isLocating else { return }
        motion.isLocating = false
        controller.focus(window.selectedTab.focus)
        controller.window?.makeFirstResponder(nil)
    }
}

extension View {
    /// Regular glass, or with Reduce Transparency or Increase Contrast the theme's opaque backing with an outline.
    func surface<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        modifier(Surface(shape: shape, interactive: interactive))
    }
}

private struct Surface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if reducesTransparency || contrast == .increased {
            let theme = scheme == .dark ? TerminalTheme.dark : TerminalTheme.light
            content
                .background(shape.fill(scheme == .dark ? Color(red: 0x1D / 255, green: 0x29 / 255, blue: 0x34 / 255)
                                                      : Color(red: 0xE8 / 255, green: 0xEE / 255, blue: 0xF1 / 255)))
                .overlay(shape.stroke(Color(theme.palette.ansi[8]).opacity(0.55), lineWidth: 1))
        } else {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}

// MARK: - The pointer

/// The AppKit view over the strip that takes the pointer: hover, a press on a tab or its close button, dragging a tab,
/// its menu and tooltip, scrolling the tabs, and dragging or zooming the window from the empty row. New Tab and the
/// trailing end take their own clicks.
private struct StripControl: NSViewRepresentable {
    let window: Window
    let motion: StripMotion

    func makeNSView(context: Context) -> Control { Control(window: window, motion: motion) }
    func updateNSView(_ view: Control, context: Context) {}

    final class Control: NSView, NSViewToolTipOwner {
        let model: Window
        let motion: StripMotion
        /// The tab whose close button is pressed, which closes if the press ends on it.
        private var closing: UUID?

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
            guard bounds.contains(local), !motion.newTabFrame.contains(local),
                  !motion.trailingFrame.contains(local) else { return nil }
            return self
        }

        private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseEntered(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseMoved(with event: NSEvent) { motion.pointerMoved(to: location(event)) }
        override func mouseExited(with event: NSEvent) { motion.pointerMoved(to: nil) }

        override func mouseDown(with event: NSEvent) {
            let point = location(event)
            motion.pointerMoved(to: point)
            if let row = motion.row(at: point) {
                // A click on a close button doesn't select its tab first.
                if motion.hover == row.id, motion.canClose(row), motion.closeFrame(of: row).contains(point) {
                    closing = row.id
                    return
                }
                model.selection = row.id
                motion.press(row, at: point)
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
            motion.drag(to: location(event), in: model)
        }

        override func mouseUp(with event: NSEvent) {
            let point = location(event)
            if let id = closing {
                closing = nil
                if let row = motion.rows.first(where: { $0.id == id && !$0.isClosing }),
                   motion.closeFrame(of: row).contains(point) {
                    motion.holdForClose()
                    Workspace.shared.close(row.tab, in: model)
                }
                return
            }
            if motion.endPress() { Workspace.shared.save() }
        }

        // MARK: Menu and tooltips

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let row = motion.row(at: location(event)) else { return nil }
            return menu(for: row.tab)
        }

        private func menu(for tab: Tab) -> NSMenu {
            let workspace = Workspace.shared
            let model = model
            let menu = NSMenu()
            menu.addItem(Item("New Tab After") { workspace.newTab(after: tab, in: model) })
            menu.addItem(.separator())
            menu.addItem(Item("Split Right") {
                model.selection = tab.id
                withAnimation(Motion.animation(Motion.settle)) { workspace.split(model, on: .horizontal) }
            })
            menu.addItem(Item("Split Down") {
                model.selection = tab.id
                withAnimation(Motion.animation(Motion.settle)) { workspace.split(model, on: .vertical) }
            })
            menu.addItem(.separator())
            menu.addItem(Item(tab.isPinned ? "Unpin Tab" : "Pin Tab") { workspace.pin(tab, in: model) })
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
            color.submenu = colors
            menu.addItem(color)
            menu.addItem(.separator())
            let move = Item("Move Tab to New Window") { workspace.moveToNewWindow(tab, from: model) }
            move.isEnabled = model.tabs.count > 1
            menu.addItem(move)
            menu.addItem(.separator())
            let close = Item("Close Tab") { workspace.close(tab, in: model) }
            close.isEnabled = model.tabs.count > 1
            menu.addItem(close)
            let others = Item("Close Other Tabs") { workspace.closeOthers(tab, in: model) }
            others.isEnabled = model.tabs.contains { $0.id != tab.id && !$0.isPinned }
            menu.addItem(others)
            menu.autoenablesItems = false
            return menu
        }

        private static func swatch(_ color: NSColor) -> NSImage {
            NSImage(size: CGSize(width: 12, height: 12), flipped: false) { rect in
                color.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
                return true
            }
        }

        private func updateToolTips() {
            removeAllToolTips()
            let visible = motion.capsuleFrame
            for row in motion.rows where !row.isClosing {
                let frame = motion.frame(of: row).intersection(visible)
                if !frame.isEmpty { addToolTip(frame, owner: self, userData: nil) }
            }
        }

        func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                  userData: UnsafeMutableRawPointer?) -> String {
            guard let tab = motion.row(at: point)?.tab else { return "" }
            switch tab.focused.content {
            case .terminal:
                guard let folder = tab.focused.folder?.path(percentEncoded: false) else { return tab.title }
                let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
                let path = folder.hasPrefix(home) ? "~/" + folder.dropFirst(home.count) : folder
                return tab.title + "\n" + (path.hasSuffix("/") && path.count > 2 ? String(path.dropLast()) : path)
            case .page(let page):
                return tab.title + "\n" + page.address.absoluteString
            }
        }
    }

    /// A menu item that runs a closure.
    private final class Item: NSMenuItem {
        private let handler: () -> Void

        init(_ title: String, _ handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError() }

        @objc private func run() { handler() }
    }
}

/// The system's material behind the window, which lights the canvas with whatever is behind it.
struct WindowMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
