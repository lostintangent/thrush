import AppKit
import SwiftUI

/// The palette's panel over a window: one sheet of regular glass with the field, and the list under a hairline. It
/// grows from 96% as it fades in, and only fades with Reduce Motion. A click outside it closes the palette. Once the
/// palette is ready the panel stays in place while it's away, so opening it only shows it and fills its list.
struct PaletteView: View {
    let palette: Palette
    @State private var panel = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        if palette.isReady {
            GeometryReader { proxy in
                Panel(palette: palette, room: proxy.size.height - Palette.top - Palette.fieldHeight - 24)
                    .frame(width: min(Palette.width, proxy.size.width - 48))
                    .scaleEffect(scale)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { panel = $0 }
                    .padding(.top, Palette.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .coordinateSpace(.named(Self.space))
            // A click outside the panel closes the palette, and one on the panel between its rows stays with it.
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .named(Self.space)) { point in
                if !panel.contains(point) { palette.cancel() }
            }
            .opacity(palette.appearance.value)
            .allowsHitTesting(palette.isOpen)
            .accessibilityHidden(!palette.isShown)
            .ignoresSafeArea()
        }
    }

    private nonisolated static let space = "Palette"

    /// The panel grows as it comes in, and only fades as it leaves.
    private var scale: Double {
        palette.isOpen && !reducesMotion ? 0.96 + 0.04 * palette.appearance.value : 1
    }
}

private struct Panel: View {
    let palette: Palette
    /// The most height the list has below the field.
    let room: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
                Field(palette: palette)
            }
            .padding(.horizontal, 16)
            .frame(height: Palette.fieldHeight)
            if palette.isShown, palette.sections.isEmpty, !palette.typed.isEmpty {
                Divider()
                Text("No matches")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Palette.rowHeight)
                    .padding(Palette.inset)
            } else {
                // The list stays in place with no rows while the palette is away, whatever was typed last.
                Divider().opacity(palette.sections.isEmpty ? 0 : 1)
                Rows(palette: palette, room: room)
            }
        }
        .surface(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
    }
}

/// The list: every row under its header, showing up to nine rows before it scrolls, and scrolling to the selection as
/// it moves. The pointer never moves the selection, and a click runs a row.
private struct Rows: View {
    let palette: Palette
    let room: CGFloat

    /// A header or a row, in the list's order.
    private enum Item {
        case header(String)
        case row(Palette.Row)
    }

    var body: some View {
        let items = palette.sections.flatMap { section in
            (section.title.map { [Item.header($0)] } ?? []) + section.rows.map(Item.row)
        }
        ScrollViewReader { proxy in
            ScrollView {
                // Only the rows that show are made, and each is known by its place in the list, so typing changes what
                // a row says rather than making new ones.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items.indices, id: \.self) { index in
                        switch items[index] {
                        case .header(let title):
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 5)
                                .frame(height: Palette.headerHeight, alignment: .bottomLeading)
                                .accessibilityAddTraits(.isHeader)
                        case .row(let row):
                            RowView(row: row, isSelected: row.id == palette.selection,
                                    chosen: palette.list?.chosen.map { $0 == row.id })
                                .onTapGesture {
                                    palette.act(row, option: NSEvent.modifierFlags.contains(.option))
                                }
                                // VoiceOver and Full Keyboard Access press a row as a click does.
                                .accessibilityAction { palette.act(row) }
                        }
                    }
                }
                .padding(Palette.inset)
                // The rows read as one list, as the field names it.
                .accessibilityElement(children: .contain)
                .accessibilityLabel(palette.list?.placeholder ?? Palette.command)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The selection says where the list is, so it never draws a scroller, as a menu doesn't.
            .scrollIndicators(.never)
            .frame(height: min(height, max(room, Palette.rowHeight + 2 * Palette.inset)))
            .opacity(palette.sections.isEmpty ? 0 : 1)
            .onChange(of: palette.selection) { _, id in
                let place = items.firstIndex { item in
                    if case .row(let row) = item { row.id == id } else { false }
                }
                if let place { proxy.scrollTo(place) }
            }
        }
    }

    /// The height of the first nine rows with the headers above them, and none without rows.
    private var height: CGFloat {
        guard !palette.sections.isEmpty else { return 0 }
        var rows = 0, height = 2 * Palette.inset
        for section in palette.sections where rows < Palette.visibleRows {
            if section.title != nil { height += Palette.headerHeight }
            let shown = min(section.rows.count, Palette.visibleRows - rows)
            rows += shown
            height += CGFloat(shown) * Palette.rowHeight
        }
        return height
    }
}

/// A row: its icon, its title with the letters what's typed matched in bold, and a trailing detail in the secondary
/// label color, a toggle's checkmark or a theme's hues. A setting shows its value, a font draws in its own face with a
/// sample, and in a list of choices a slot at the end holds the checkmark of the one in use. The selected row sits on
/// a quiet fill of the label color, which keeps its text and icon as they are, so a tab's tint and mark and a theme's
/// hues still show. With Increase Contrast the fill is deeper and outlined.
private struct RowView: View {
    let row: Palette.Row
    let isSelected: Bool
    /// Whether the row is the one in use, in a list of choices.
    let chosen: Bool?

    var body: some View {
        Group {
            if let setting = row.setting {
                SettingRow(setting: setting, title: row.shownTitle(), inPalette: true)
                    .accessibility(of: setting)
            } else {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.title)
                    .accessibilityValue(row.isOn ? "On" : row.detail ?? "")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Palette.rowHeight)
        .selection(isSelected, cornerRadius: 7)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var content: some View {
        HStack(spacing: 8) {
            // A choice with no icon of its own, such as a font, starts at the row's edge.
            if row.icon != nil || chosen == nil {
                icon
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.secondary)
            }
            Text(row.shownTitle(in: face))
                .lineLimit(1)
                .foregroundStyle(.primary)
                .layoutPriority(1)
            Spacer(minLength: 12)
            if case .theme(let theme) = row.icon {
                Hues(theme: theme)
            } else if row.family != nil {
                Text(Palette.Row.sample)
                    .font(face)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            } else if row.isOn {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            } else if let detail = row.detail {
                Text(detail)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .foregroundStyle(.secondary)
            }
            if let chosen {
                Checkmark(isShown: chosen)
            }
        }
        .font(.system(size: 13))
    }

    private var face: Font { row.face(size: 13) }

    @ViewBuilder private var icon: some View {
        switch row.icon {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 13, weight: .medium))
        case .image(let image):
            Image(nsImage: image).renderingMode(image.isTemplate ? .template : .original)
        case .tab(let tab):
            TabIcon(tab: tab)
        case .theme(let theme):
            Image(nsImage: theme.swatch)
        case nil:
            Color.clear
        }
    }
}

extension Palette.Row {
    /// What a font's row shows after its name, so two families can be told apart before either is tried.
    static let sample = "0O 1lI {} ->"

    /// The face the row's title draws in: its family's, or the system's for any other row.
    func face(size: CGFloat) -> Font {
        guard let family else { return .system(size: size) }
        let font = family.isEmpty
            ? nil : NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
        return Font(font ?? .monospacedSystemFont(ofSize: size, weight: .regular))
    }

    /// The title, with the letters what's typed matched in bold, so a row shows why it's there.
    func shownTitle(in face: Font = .system(size: 13)) -> AttributedString {
        var title = AttributedString(self.title)
        guard !matched.isEmpty else { return title }
        let characters = title.characters
        for offset in matched where offset < characters.count {
            let start = characters.index(characters.startIndex, offsetBy: offset)
            title[start..<characters.index(after: start)].font = face.bold()
        }
        return title
    }
}

/// The 16 pt slot at the end of a choice's row, with `checkmark` on the one in use.
struct Checkmark: View {
    let isShown: Bool

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 16)
            .opacity(isShown ? 1 : 0)
    }
}

/// A theme's red, yellow, green, cyan, blue and magenta as 8 pt dots, in its colors for the panel's appearance.
struct Hues: View {
    let theme: Theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 4) {
            ForEach([Tint.red, .yellow, .green, .cyan, .blue, .magenta], id: \.self) { tint in
                Circle().fill(tint.color(scheme, in: theme)).frame(width: 8, height: 8)
            }
        }
    }
}

/// The field, which takes the keyboard as it lands in the window. ↑ and ↓ move the selection, Return runs it, ⌥Return
/// runs it as a split, and Esc closes the palette, as the keyboard leaving it does.
private struct Field: NSViewRepresentable {
    let palette: Palette

    func makeNSView(context: Context) -> Editor {
        let field = Editor()
        field.palette = palette
        field.font = .systemFont(ofSize: 17)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.setAccessibilityLabel(Palette.command)
        palette.field = field
        return field
    }

    func updateNSView(_ field: Editor, context: Context) {
        if field.stringValue != palette.typed { field.stringValue = palette.typed }
        if let placeholder = palette.list?.placeholder, field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(palette: palette) }

    final class Editor: NSTextField {
        weak var palette: Palette?

        // The field stays in the window while the palette is away, out of sight, where Tab mustn't reach it.
        override var canBecomeKeyView: Bool { palette?.isOpen == true && super.canBecomeKeyView }
        override var acceptsFirstResponder: Bool { palette?.isOpen == true && super.acceptsFirstResponder }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let palette, palette.isOpen else { return }
            window.makeFirstResponder(self)
            palette.tookKeyboard()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let palette: Palette

        init(palette: Palette) { self.palette = palette }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            // − and + step Font Size while its row is selected, rather than typing into the field.
            let change = field.stringValue.difference(from: palette.typed)
            if palette.selectedRow?.setting == .fontSize, change.removals.isEmpty, change.insertions.count == 1,
               case .insert(_, let key, _) = change.insertions[0], let step = Setting.steps[key] {
                Setting.fontSize.step(by: step)
                field.stringValue = palette.typed
                return
            }
            palette.typed = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): palette.move(by: -1)
            case #selector(NSResponder.moveDown(_:)): palette.move(by: 1)
            case #selector(NSResponder.insertNewline(_:)): palette.act()
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): palette.act(option: true)
            case #selector(NSResponder.cancelOperation(_:)): palette.cancel()
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) { palette.keyboardLeft() }
    }
}
