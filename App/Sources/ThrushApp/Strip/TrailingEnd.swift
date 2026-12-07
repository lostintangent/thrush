import AppKit
import SwiftUI
import WebKit

/// What the selected tab offers at the strip's trailing end: the location field while it's open, and a page's
/// controls.
struct TrailingEnd: View {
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

/// The field ⌘L opens, which takes an address, a folder or a command. A page loads an address in place, and a
/// terminal opens what's typed in a tab beside it, or with ⌥Return in a split. A command runs in a new terminal in
/// the focused one's folder.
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
            field.placeholderString = "Address, folder or command"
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
        let terminal: Split
        switch Workspace.entry(text) {
        case nil: return close()
        case .folder(let folder): terminal = workspace.terminal(in: folder)
        case .command(let command): terminal = workspace.terminal(in: window.selectedTab.focused.folder, command: command)
        case .address(let url):
            if inSplit {
                workspace.openSplit(workspace.page(url), in: window)
            } else if case .page(let page) = window.selectedTab.focused.content {
                page.load(url)
                workspace.save()
            } else {
                workspace.openPage(url, in: window)
            }
            return close()
        }
        if inSplit { workspace.openSplit(terminal, in: window) } else {
            window.insert(Tab(terminal))
            workspace.save()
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
