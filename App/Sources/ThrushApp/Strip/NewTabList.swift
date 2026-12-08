import AppKit
import SwiftUI

/// New Tab's list, the location field's glass list without the field: New Terminal Tab and New Web Tab, the favorites
/// and the pages and folders opened last, and Clear Recents. It's a list rather than a menu so a recent's row can hold
/// the xmark that forgets it. The row under the pointer is the selected row, as in a menu, and the list holds the
/// keyboard while it's open, so a terminal's cursor goes hollow.
struct NewTabList: View {
    let window: Window
    let motion: StripMotion
    let controller: WindowController
    @State fileprivate var selection: Row?

    enum Row: Hashable {
        case terminal, page, location(URL), clearRecents
    }

    var body: some View {
        let workspace = Workspace.shared
        let locations = workspace.favorites + workspace.lastOpened
        VStack(spacing: 0) {
            command(.terminal, "New Terminal Tab", Symbol.newTab, shortcut: "⌘T")
            command(.page, "New Web Tab", Symbol.page)
            if !locations.isEmpty {
                Hairline()
                ForEach(locations, id: \.url) { location in
                    let row = Row.location(location.url)
                    LocationRow(location: location, showsButtons: selection == row) { location in
                        workspace.toggleFavorite(location)
                    } forget: { location in
                        forget(location, at: rows.firstIndex(of: row))
                    }
                    .modifier(Selectable(row: row, selection: $selection) { open(row) })
                }
            }
            if !workspace.recents.isEmpty {
                Hairline()
                command(.clearRecents, "Clear Recents", Symbol.clearRecents)
            }
        }
        .glassList()
        .background(Keyboard(list: self))
    }

    /// Every row, in order.
    private var rows: [Row] {
        let workspace = Workspace.shared
        let locations = (workspace.favorites + workspace.lastOpened).map { Row.location($0.url) }
        return [.terminal, .page] + locations + (workspace.recents.isEmpty ? [] : [.clearRecents])
    }

    private func command(_ row: Row, _ title: String, _ symbol: String, shortcut: String? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: 4)
            if let shortcut {
                Text(shortcut).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .modifier(Selectable(row: row, selection: $selection) { open(row) })
    }

    /// Forgets a recent, and selects the row that closes up under the pointer, so its xmark lands there.
    private func forget(_ location: Location, at index: Int?) {
        Workspace.shared.forget(location)
        let rows = rows
        if let index, rows.indices.contains(index), case .location = rows[index] {
            selection = rows[index]
        } else {
            selection = nil
        }
    }

    /// Moves the selection up or down, stopping at the ends. With nothing selected, Down starts at the top and Up at
    /// the bottom.
    fileprivate func move(_ step: Int) {
        let rows = rows
        guard let current = selection.flatMap(rows.firstIndex) else {
            selection = step > 0 ? rows.first : rows.last
            return
        }
        selection = rows[min(max(current + step, 0), rows.count - 1)]
    }

    /// Opens a row in a tab, or a location in a split beside the focused one with ⌥.
    fileprivate func open(_ row: Row?, inSplit: Bool = NSEvent.modifierFlags.contains(.option)) {
        guard let row else { return }
        let workspace = Workspace.shared
        controller.closeNewTabList(refocus: true)
        switch row {
        case .terminal: workspace.newTab(in: window)
        case .page: workspace.newPage(in: window)
        case .location(let url):
            guard let location = (workspace.favorites + workspace.lastOpened).first(where: { $0.url == url }) else { return }
            workspace.open(location, in: window, inSplit: inSplit)
        case .clearRecents: workspace.clearRecents()
        }
    }

    /// Where the list's leading edge is in the strip: under New Tab's, and 8 pt inside the window.
    static func x(in motion: StripMotion) -> CGFloat {
        min(max(motion.newTabFrame.minX, StripMotion.spacing), motion.width - StripMotion.spacing - StripMotion.fieldWidth)
    }

    /// Where the list's top is in the strip, 6 pt under New Tab.
    static let y = StripMotion.capsuleY + StripMotion.capsuleHeight + 6
}

/// A row that's selected under the pointer, and opens on a click.
private struct Selectable: ViewModifier {
    let row: NewTabList.Row
    @Binding var selection: NewTabList.Row?
    let open: () -> Void

    func body(content: Content) -> some View {
        content
            .selection(selection == row, cornerRadius: 10)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .onHover { selection = $0 ? row : (selection == row ? nil : selection) }
    }
}

/// The line between a glass list's groups.
struct Hairline: View {
    /// The line and the room above and below it.
    static let height: CGFloat = 11

    var body: some View {
        Capsule()
            .fill(.primary.opacity(0.14))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, (Self.height - 1) / 2)
    }
}

/// Holds the keyboard while the list is open, for Up, Down, Return and Esc, and closes the list on a click outside it
/// or once something else takes the keyboard. A click on New Tab only closes it, so the chevron opens and closes it.
private struct Keyboard: NSViewRepresentable {
    let list: NewTabList

    func makeNSView(context: Context) -> Responder { Responder(list: list) }

    func updateNSView(_ view: Responder, context: Context) { view.list = list }

    final class Responder: NSView {
        var list: NewTabList
        private var monitor: Any?

        init(list: NewTabList) {
            self.list = list
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard let window else { return }
            list.controller.cancelFocus()
            window.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] event in
                let consumed = MainActor.assumeIsolated { self?.consumes(event) ?? false }
                return consumed ? nil : event
            }
        }

        /// Closes the list on a press outside it, and keeps the press when it's on New Tab.
        private func consumes(_ event: NSEvent) -> Bool {
            guard event.window === window, list.motion.showsNewTabList else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard !bounds.contains(point) else { return false }
            list.controller.closeNewTabList(refocus: true)
            let motion = list.motion
            let button = motion.button(at: CGPoint(x: NewTabList.x(in: motion) + point.x, y: NewTabList.y + point.y))
            return button == .newTab || button == .newTabList
        }

        override func mouseDown(with event: NSEvent) {}

        override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

        override func insertText(_ insertString: Any) {}

        override func doCommand(by selector: Selector) {
            switch selector {
            case #selector(moveUp(_:)): list.move(-1)
            case #selector(moveDown(_:)): list.move(1)
            case #selector(insertNewline(_:)): list.open(list.selection, inSplit: false)
            case #selector(insertNewlineIgnoringFieldEditor(_:)): list.open(list.selection, inSplit: true)
            case #selector(cancelOperation(_:)): list.controller.closeNewTabList(refocus: true)
            default: break
            }
        }

        override func resignFirstResponder() -> Bool {
            list.controller.closeNewTabList(refocus: false)
            return super.resignFirstResponder()
        }
    }
}
