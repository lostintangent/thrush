import AppKit
import SwiftUI

/// A tab's title as a field in its place in the strip, while a person renames the tab. It takes the keyboard as it
/// lands, with the title selected, so typing replaces it. Return or the keyboard going elsewhere keeps what's typed,
/// and Escape puts the title back. An empty field gives the tab back its focused split's title, which the field shows
/// as its placeholder.
struct TitleField: NSViewRepresentable {
    let tab: Tab

    func makeNSView(context: Context) -> Editor {
        let field = Editor(string: tab.shownTitle)
        field.placeholderString = tab.focused.title
        field.font = .systemFont(ofSize: 13, weight: .medium)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Tab Title")
        field.delegate = context.coordinator
        field.coordinator = context.coordinator
        return field
    }

    func updateNSView(_ field: Editor, context: Context) {}

    /// A field that goes before it's done, as when its tab closes or is pinned, keeps what was typed.
    static func dismantleNSView(_ field: Editor, coordinator: Coordinator) {
        let text = field.stringValue
        Task { @MainActor in coordinator.finish(keeping: text) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(tab: tab) }

    final class Editor: NSTextField {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let controller = window.windowController as? WindowController else { return }
            coordinator?.controller = controller
            // Ahead of a split the keyboard was on its way to.
            controller.cancelFocus()
            window.makeFirstResponder(self)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let tab: Tab
        /// What the field started with, which leaves the tab as it was.
        private let original: String
        weak var controller: WindowController?
        private var isDone = false

        init(tab: Tab) {
            self.tab = tab
            original = tab.shownTitle
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): finish(keeping: control.stringValue, givingBackKeyboard: true)
            case #selector(NSResponder.cancelOperation(_:)): finish(keeping: nil, givingBackKeyboard: true)
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            finish(keeping: (notification.object as? NSTextField)?.stringValue)
        }

        /// Ends the renaming once, giving the tab `text` as its title unless that's what the field started with. A key
        /// that ends it gives the keyboard back to the tab's focused split.
        func finish(keeping text: String?, givingBackKeyboard: Bool = false) {
            guard !isDone else { return }
            isDone = true
            if let text, text != original { Workspace.shared.rename(tab, text) }
            guard let controller else { return }
            if controller.model.renaming == tab.id { controller.model.renaming = nil }
            if givingBackKeyboard {
                controller.focus(controller.model.selectedTab.focus)
                controller.window?.makeFirstResponder(nil)
            }
        }
    }
}
