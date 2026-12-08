import AppKit

/// One of Settings' rows, which the list under the gear shows and the palette finds: its name, its symbol, the value
/// it shows and what a click or Return does with it. Each change is saved as it's made, and every open terminal
/// follows it at once.
enum Setting: String, CaseIterable {
    case theme = "Theme"
    case font = "Font"
    case fontSize = "Font Size"
    case optionAsMeta = "Option as Meta"
    case hotkey = "Quick Terminal Hotkey"
    case shell = "Shell"
    case menuBarItem = "Show Quick Terminal in Menu Bar"
    case asksBeforeClosing = "Ask before closing a running program"
    case asksBeforePasting = "Ask before pasting several lines"

    var title: String { rawValue }

    /// What the row holds: a choice that opens a list of choices, a size between two buttons, the hotkey, which
    /// records, or a switch.
    enum Kind { case choice, size, hotkey, toggle }

    var kind: Kind {
        switch self {
        case .theme, .font, .optionAsMeta, .shell: .choice
        case .fontSize: .size
        case .hotkey: .hotkey
        case .menuBarItem, .asksBeforeClosing, .asksBeforePasting: .toggle
        }
    }

    var symbol: String {
        switch self {
        case .theme: Symbol.theme
        case .font: "textformat"
        case .fontSize: "textformat.size"
        case .optionAsMeta: "option"
        case .hotkey: "keyboard"
        case .shell: "terminal"
        case .menuBarItem: "menubar.rectangle"
        case .asksBeforeClosing: "xmark.circle"
        case .asksBeforePasting: "doc.on.clipboard"
        }
    }

    /// Whether a hairline comes before the row, dividing how the terminals look, the keyboard, and the rest.
    var startsGroup: Bool { self == .optionAsMeta || self == .shell }

    /// What a choice's list says under its choices.
    var note: String? {
        switch self {
        case .optionAsMeta:
            "A Meta key sends Escape and the key, for shortcuts such as ⌥B and ⌥F at the prompt and in Emacs. "
                + "An Option key that isn't Meta types characters such as é and ∂."
        case .shell: "The next terminal that opens starts it, and open ones keep theirs."
        default: nil
        }
    }

    var tooltip: String? { self == .hotkey ? "Works from any app. ⌃` is the usual choice." : nil }

    /// What the row shows at its trailing end, and VoiceOver reads after its name.
    @MainActor var value: String {
        let settings = TerminalSettings()
        switch self {
        case .theme: return Gallery.shared.chosen.name
        case .font: return Self.title(ofFamily: settings.fontFamily)
        case .fontSize: return settings.size.formatted()
        case .optionAsMeta:
            return TerminalSettings.metaChoices.first { $0.name == settings.metaChoice }?.title ?? "Off"
        case .hotkey:
            if QuickTerminal.shared.isRecordingHotkey { return "Type a hotkey" }
            let hotkey = UserDefaults.standard.string(forKey: QuickTerminal.hotkeyKey).flatMap(Hotkey.init(rawValue:))
            return hotkey?.description ?? "Record Hotkey"
        case .shell: return settings.shell.isEmpty ? Self.loginShellTitle : settings.shell
        case .menuBarItem, .asksBeforeClosing, .asksBeforePasting: return isOn ? "On" : "Off"
        }
    }

    /// What a click or Return on the row does: a choice shows its list with `show`, a switch flips, and the hotkey
    /// starts or stops recording what's typed in `window`. Any other row stops a recording.
    @MainActor func act(in window: NSWindow?, show: (Palette.List) -> Void) {
        let quick = QuickTerminal.shared
        if self != .hotkey { quick.stopRecordingHotkey() }
        switch kind {
        case .choice: if let choices { show(choices) }
        case .toggle: flip()
        case .hotkey: quick.isRecordingHotkey ? quick.stopRecordingHotkey() : quick.recordHotkey(in: window)
        case .size: break
        }
    }

    // MARK: Switches

    /// Whether a switch is on. Each is on until it's turned off.
    var isOn: Bool {
        guard let key = defaultsKey else { return false }
        return UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    func flip() {
        guard let key = defaultsKey else { return }
        UserDefaults.standard.set(!isOn, forKey: key)
    }

    private var defaultsKey: String? {
        switch self {
        case .menuBarItem: QuickTerminal.menuBarItemKey
        case .asksBeforeClosing: "asksBeforeClosing"
        case .asksBeforePasting: "asksBeforePasting"
        default: nil
        }
    }

    // MARK: Font Size

    /// The keys that step Font Size while its row is selected, and how far: − and +, and = for + without Shift.
    static let steps: [Character: Double] = ["-": -1, "+": 1, "=": 1]

    /// Steps the size a number of points, within the sizes a terminal draws.
    func step(by points: Double) {
        let settings = TerminalSettings()
        settings.fontSize = (settings.size + points).clamped(to: TerminalSettings.sizes)
    }

    // MARK: Choices

    /// A choice's list, which starts on the one in use. Theme's and Font's show the selected choice on every terminal
    /// as the selection moves, and put back the one in use if the list closes without choosing.
    @MainActor var choices: Palette.List? {
        switch self {
        case .theme: return Gallery.shared.list
        case .font: return Self.fonts
        case .optionAsMeta:
            let rows = TerminalSettings.metaChoices.map { choice in
                Palette.Row(id: choice.name, title: choice.title) { _ in TerminalSettings().metaChoice = choice.name }
            }
            return Self.list(title, rows, chosen: TerminalSettings().metaChoice)
        case .shell: return Self.shells
        case .fontSize, .hotkey, .menuBarItem, .asksBeforeClosing, .asksBeforePasting: return nil
        }
    }

    private static func list(_ placeholder: String, _ rows: [Palette.Row], chosen: Palette.Row.ID?,
                             preview: (@MainActor (Palette.Row) -> Void)? = nil,
                             cancel: (@MainActor () -> Void)? = nil) -> Palette.List {
        Palette.List(placeholder: placeholder, sections: { Palette.rank([.init(title: nil, rows: rows)], for: $0) },
                     chosen: chosen, preview: preview, cancel: cancel)
    }

    /// SF Mono, then the other monospaced families this Mac has, each drawn in its own face.
    @MainActor private static var fonts: Palette.List {
        let original = TerminalSettings().fontFamily
        let families = [""] + TerminalSettings.monospacedFamilies()
        let rows = families.map { family in
            Palette.Row(id: family, title: title(ofFamily: family), family: family) { _ in
                TerminalSettings().fontFamily = family
            }
        }
        return list(Setting.font.title, rows, chosen: families.contains(original) ? original : "",
                    preview: { TerminalSettings().fontFamily = $0.id },
                    cancel: { TerminalSettings().fontFamily = original })
    }

    /// The name of a family as the list shows it, with SF Mono for the system's font or one no longer installed.
    @MainActor private static func title(ofFamily family: String) -> String {
        family.isEmpty || NSFontManager.shared.availableMembers(ofFontFamily: family) == nil ? "SF Mono" : family
    }

    /// The login shell first, which is the default, then the others `/etc/shells` lists, the one chosen before if it's
    /// none of those, and Other, which picks one in the system's open panel.
    @MainActor private static var shells: Palette.List {
        let chosen = TerminalSettings().shell
        var shells = TerminalSettings.listedShells().filter { $0 != TerminalSettings.loginShell }
        if !chosen.isEmpty, !shells.contains(chosen) { shells.append(chosen) }
        let rows = [Palette.Row(id: "", title: loginShellTitle) { _ in TerminalSettings().shell = "" }]
            + shells.map { shell in Palette.Row(id: shell, title: shell) { _ in TerminalSettings().shell = shell } }
            + [Palette.Row(id: "other", title: "Other…") { _ in chooseShell() }]
        return list(Setting.shell.title, rows, chosen: chosen)
    }

    private static var loginShellTitle: String {
        "Login Shell (\(URL(filePath: TerminalSettings.loginShell).lastPathComponent))"
    }

    /// Picks any shell that runs in the system's open panel, as a sheet on the key window, starting where Homebrew puts
    /// the shells it installs.
    @MainActor private static func chooseShell() {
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
            if response == .OK, let url = panel.url { TerminalSettings().shell = url.path(percentEncoded: false) }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: chosen) }
        else { panel.begin(completionHandler: chosen) }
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
