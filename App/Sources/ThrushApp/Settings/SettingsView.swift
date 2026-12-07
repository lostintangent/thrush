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
