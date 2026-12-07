import AppKit
import SwiftUI
import Thrush

/// Thrush for Mac's Settings window, whose changes every open terminal follows at once.
struct SettingsView: View {
    private var settings = TerminalSettings()
    @State private var families = TerminalSettings.monospacedFamilies()
    @FocusState private var editingSize: Bool

    var body: some View {
        Form {
            Section("Font") {
                Picker("Family", selection: family) {
                    Text("SF Mono").tag("")
                    Divider()
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                LabeledContent("Size") {
                    HStack(spacing: 4) {
                        TextField("Size", value: size, format: .number)
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 44)
                            .focused($editingSize)
                        Stepper("Size", value: size, in: TerminalSettings.sizes).labelsHidden()
                    }
                }
            }
            Section {
                Picker("Option as Meta", selection: settings.$optionAsMeta) {
                    ForEach(OptionAsMeta.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            } header: {
                Text("Keyboard")
            } footer: {
                Text("A Meta key sends Escape and the key, for shortcuts such as ⌥B and ⌥F at the prompt and in Emacs. "
                     + "An Option key that isn't Meta types characters such as é and ∂.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        // The form takes the window's focus itself, so Settings opens with nothing a stray key would change, and
        // closing it ends an edit so it opens that way again.
        .focusable()
        .focusEffectDisabled()
        .onDisappear { editingSize = false }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The chosen family, or SF Mono when the chosen one is no longer installed, as the terminals draw it.
    private var family: Binding<String> {
        Binding { families.contains(settings.fontFamily) ? settings.fontFamily : "" } set: { settings.fontFamily = $0 }
    }

    private var size: Binding<Double> {
        Binding { settings.size } set: { if $0.isFinite { settings.fontSize = $0.clamped(to: TerminalSettings.sizes) } }
    }
}

/// The settings every terminal draws and types with, saved in the app's defaults like any Mac app's. A launch argument
/// such as `-optionAsMeta left` sets one for a single run.
struct TerminalSettings: DynamicProperty {
    @AppStorage("fontFamily") var fontFamily = ""
    @AppStorage("fontSize") var fontSize = 13.0
    @AppStorage("optionAsMeta") var optionAsMeta = OptionAsMeta.off

    /// The sizes a terminal view draws, in points.
    static let sizes = 6.0...96.0

    /// The family to draw with, or `nil` for SF Mono, the system's monospaced font.
    var family: String? { fontFamily.isEmpty ? nil : fontFamily }

    /// The size in points, within the sizes a terminal draws whatever the defaults hold.
    var size: Double { fontSize.isFinite ? fontSize.clamped(to: Self.sizes) : 13 }

    /// The size a split shows, `offset` points from the chosen one.
    func size(offset: Double) -> Double { (size + offset).clamped(to: Self.sizes) }

    /// The offset that steps a split's size by `step` points from the size it shows.
    func offset(_ offset: Double, steppedBy step: Double) -> Double {
        (size(offset: offset) + step).clamped(to: Self.sizes) - size
    }

    /// The installed families whose fonts are monospaced and have Latin letters, which leaves out symbol fonts such as
    /// the app's own Nerd Font icons. SF Mono comes first in the picker as the system's font, so it isn't listed again.
    @MainActor static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let letters = CharacterSet(charactersIn: "a"..."z")
        return manager.availableFontFamilies.filter { family in
            guard family != "SF Mono", let regular = manager.availableMembers(ofFontFamily: family)?.first,
                  let name = regular.first as? String, let traits = (regular.last as? NSNumber)?.uintValue,
                  NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask) else { return false }
            return NSFont(name: name, size: 13)?.coveredCharacterSet.isSuperset(of: letters) == true
        }
    }
}

/// The Option keys that are Meta, which the Settings window and the defaults name.
enum OptionAsMeta: String, CaseIterable {
    case off, left, right, both

    var name: String {
        switch self {
        case .off: "Off"
        case .left: "Left Option Key"
        case .right: "Right Option Key"
        case .both: "Both Option Keys"
        }
    }

    var keys: TerminalView.OptionKeys {
        switch self {
        case .off: []
        case .left: .left
        case .right: .right
        case .both: .both
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
