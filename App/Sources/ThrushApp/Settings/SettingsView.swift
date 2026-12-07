import AppKit
import SwiftUI
import Thrush

/// Thrush for Mac's Settings window, whose changes every open terminal follows at once.
struct SettingsView: View {
    private var settings = TerminalSettings()
    @State private var families = TerminalSettings.monospacedFamilies()
    /// The shells /etc/shells lists besides the login shell, which the picker offers first.
    @State private var shells = TerminalSettings.listedShells().filter { $0 != TerminalSettings.loginShell }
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
            Section("General") {
                Picker(selection: shell) {
                    Text("Login Shell (\(URL(filePath: TerminalSettings.loginShell).lastPathComponent))").tag("")
                    Divider()
                    ForEach(shells, id: \.self) { Text($0).tag($0) }
                    if !settings.shell.isEmpty, !shells.contains(settings.shell) {
                        Text(settings.shell).tag(settings.shell)
                    }
                    Divider()
                    Text("Other…").tag(Self.other)
                } label: {
                    Text("Shell")
                    Text("The next terminal that opens starts it, and open ones keep theirs.")
                }
                Toggle("Ask before closing a running program", isOn: settings.$asksBeforeClosing)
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

    private static let other = "other"

    /// The shell the picker shows, which Other… keeps until the open panel picks another.
    private var shell: Binding<String> {
        Binding { settings.shell } set: { if $0 == Self.other { chooseShell() } else { settings.shell = $0 } }
    }

    /// Picks any shell that runs in the system's open panel, starting where Homebrew puts the shells it installs.
    private func chooseShell() {
        let panel = NSOpenPanel()
        panel.message = "Choose the shell new terminals start."
        panel.prompt = "Choose"
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        // A shell Homebrew links keeps its link's path, which an upgrade doesn't move.
        panel.resolvesAliases = false
        panel.delegate = ShellPanel.shared
        let folder = ["/opt/homebrew/bin", "/usr/local/bin"].first { FileManager.default.fileExists(atPath: $0) }
        panel.directoryURL = URL(filePath: folder ?? "/bin", directoryHint: .isDirectory)
        let chosen = { (response: NSApplication.ModalResponse) in
            if response == .OK, let url = panel.url { settings.shell = url.path(percentEncoded: false) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: chosen) }
        else { panel.begin(completionHandler: chosen) }
    }

    private var size: Binding<Double> {
        Binding { settings.size } set: { if $0.isFinite { settings.fontSize = $0.clamped(to: TerminalSettings.sizes) } }
    }
}

/// Lets the shell's open panel go into any folder and choose only a file that runs.
@MainActor private final class ShellPanel: NSObject, NSOpenSavePanelDelegate {
    static let shared = ShellPanel()

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        var isFolder: ObjCBool = false
        let path = url.path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            || TerminalSettings.runs(path)
    }
}
