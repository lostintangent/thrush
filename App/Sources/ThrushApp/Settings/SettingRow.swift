import AppKit
import SwiftUI

/// A setting's row, in the list under the gear and in the palette: its symbol, its name and its value. A choice shows
/// the one in use and a chevron, a switch shows the system's mini switch, Font Size sits between − and +, and the
/// hotkey shows a chip that records the next hotkey typed. In the palette the symbol is medium and the name regular,
/// as the palette's other rows are.
struct SettingRow: View {
    let setting: Setting
    var title: AttributedString
    var inPalette = false
    // A change to any setting, from this row or anywhere else, draws the row again.
    private var settings = TerminalSettings()
    @AppStorage(QuickTerminal.hotkeyKey) private var hotkey: String?
    @AppStorage(QuickTerminal.menuBarItemKey) private var showsMenuBarItem = true

    init(setting: Setting, title: AttributedString? = nil, inPalette: Bool = false) {
        self.setting = setting
        self.title = title ?? AttributedString(setting.title)
        self.inPalette = inPalette
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: setting.symbol)
                .font(.system(size: 13, weight: inPalette ? .medium : .regular))
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 13, weight: inPalette ? .regular : .medium))
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: inPalette ? 12 : 4)
            value
        }
        .help(setting.tooltip.map { Text($0) } ?? Text(verbatim: ""))
    }

    @ViewBuilder private var value: some View {
        switch setting.kind {
        case .choice:
            HStack(spacing: 6) {
                Text(setting.value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        case .toggle:
            Toggle(setting.title, isOn: .constant(setting.isOn))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .allowsHitTesting(false)
        case .size:
            HStack(spacing: 6) {
                step("minus", by: -1)
                Text(settings.size.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 18)
                step("plus", by: 1)
            }
        case .hotkey:
            HotkeyChip(hotkey: hotkey.flatMap(Hotkey.init(rawValue:)))
        }
    }

    private func step(_ symbol: String, by points: Double) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 18, height: 18)
            .background(.primary.opacity(0.10), in: Circle())
            .contentShape(Circle())
            .onTapGesture { setting.step(by: points) }
    }
}

/// The hotkey, or Record Hotkey when there's none, which reads Type a hotkey in an accent ring while it records.
private struct HotkeyChip: View {
    let hotkey: Hotkey?

    var body: some View {
        let isRecording = QuickTerminal.shared.isRecordingHotkey
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(isRecording ? "Type a hotkey" : hotkey?.description ?? "Record Hotkey")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isRecording ? .primary : .secondary)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background {
                if isRecording {
                    shape.fill(Color.accentColor.opacity(0.18))
                        .overlay(shape.stroke(Color.accentColor.opacity(0.75), lineWidth: 3).padding(-1.5))
                } else {
                    shape.fill(.primary.opacity(0.10))
                }
            }
            // Recording ends with the row, so the hotkey works again once the list or the palette closes.
            .onDisappear { QuickTerminal.shared.stopRecordingHotkey() }
    }
}

extension View {
    /// Reads a setting's row to VoiceOver as one element, its name and its value, which a switch reads as on or off and
    /// Font Size steps as an adjustable value.
    func accessibility(of setting: Setting) -> some View {
        modifier(SettingAccessibility(setting: setting))
    }
}

private struct SettingAccessibility: ViewModifier {
    let setting: Setting

    func body(content: Content) -> some View {
        let element = content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(setting.title)
            .accessibilityValue(setting.value)
            .accessibilityAddTraits(setting.kind == .toggle ? .isToggle : [])
        if setting.kind == .size {
            element.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: setting.step(by: 1)
                case .decrement: setting.step(by: -1)
                @unknown default: break
                }
            }
        } else {
            element
        }
    }
}
