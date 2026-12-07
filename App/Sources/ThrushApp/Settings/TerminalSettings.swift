import AppKit
import SwiftUI
import Thrush

/// The settings every terminal draws and types with, and whether closing one that's running a program or pasting
/// several lines into one asks first, saved in the app's defaults like any Mac app's. A launch argument such as
/// `-optionAsMeta left` sets one for a single run.
struct TerminalSettings: DynamicProperty {
    @AppStorage("fontFamily") var fontFamily = ""
    @AppStorage("fontSize") var fontSize = 13.0
    /// The name of the choice of Option keys that are Meta.
    @AppStorage("optionAsMeta") var metaChoice = "off"
    /// The path of the shell new terminals start, or empty for the login shell.
    @AppStorage("shell") var shell = ""
    @AppStorage("asksBeforeClosing") var asksBeforeClosing = true
    @AppStorage("asksBeforePasting") var asksBeforePasting = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reducesTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// The sizes a terminal view draws, in points.
    static let sizes = 6.0...96.0

    /// The family to draw with, or `nil` for SF Mono, the system's monospaced font.
    var family: String? { fontFamily.isEmpty ? nil : fontFamily }

    /// The size in points, within the sizes a terminal draws whatever the defaults hold.
    var size: Double { fontSize.isFinite ? fontSize.clamped(to: Self.sizes) : 13 }

    /// The size a split shows, zoomed `zoom` points from the chosen one.
    func size(zoom: Double) -> Double { (size + zoom).clamped(to: Self.sizes) }

    /// The size of a terminal's cell zoomed `zoom` points from the Settings size on a screen of `scale`, as the
    /// terminal measures it: as wide as a digit, and as tall as its row on whole pixels.
    static func cell(zoom: Double, scale: CGFloat) -> CGSize {
        let settings = TerminalSettings()
        let size = settings.size(zoom: zoom)
        let font = settings.family.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: size) }
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        let width = ("0" as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: width, height: (size * 18 / 14 * scale).rounded() / scale)
    }

    /// The choices of Option keys that are Meta, each with the name the defaults hold and the one Settings shows.
    static let metaChoices: [(keys: TerminalView.OptionKeys, name: String, title: String)] = [
        ([], "off", "Off"), (.left, "left", "Left Option Key"), (.right, "right", "Right Option Key"),
        (.both, "both", "Both Option Keys"),
    ]

    /// The Option keys that are Meta.
    var optionAsMeta: TerminalView.OptionKeys { Self.metaChoices.first { $0.name == metaChoice }?.keys ?? [] }

    /// The zoom that steps a split's size by `step` points from the size it shows.
    func zoom(_ zoom: Double, steppedBy step: Double) -> Double {
        (size(zoom: zoom) + step).clamped(to: Self.sizes) - size
    }

    /// The shell Settings names for new terminals, or `nil` for the login shell.
    static var namedShell: String? {
        let shell = (UserDefaults.standard.string(forKey: "shell") ?? "").trimmingCharacters(in: .whitespaces)
        return shell.isEmpty ? nil : shell
    }

    /// The name of the shell new terminals start, such as bash, which a paste at its prompt goes to.
    static var shellName: String { URL(filePath: namedShell ?? loginShell).lastPathComponent }

    /// The user's login shell, which new terminals start unless Settings names another, or zsh as the server takes it.
    static var loginShell: String {
        let shell = getpwuid(getuid()).map { String(cString: $0.pointee.pw_shell) } ?? ""
        return runs(shell) ? shell : "/bin/zsh"
    }

    /// The shells /etc/shells lists that can run, which the system offers as login shells.
    static func listedShells() -> [String] {
        let list = (try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? ""
        let shells = list.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter(runs)
        return shells.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Whether the server would start the shell at `path`, which needs an absolute path to a file that runs.
    static func runs(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            && !isFolder.boolValue && FileManager.default.isExecutableFile(atPath: path)
    }

    /// The theme in use as a terminal draws it over the window's material, focused or stepped back, or with Reduce
    /// Transparency or Increase Contrast, opaque with its original inks.
    @MainActor func theme(focused: Bool) -> TerminalTheme {
        let inUse = Gallery.shared.inUse
        guard !reducesTransparency, contrast != .increased else { return inUse.original(scheme) }
        var theme = inUse.onGlass(scheme)
        theme.backgroundOpacity = focused ? TerminalTheme.focusedOpacity : TerminalTheme.unfocusedOpacity
        return theme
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

extension TerminalView {
    /// A terminal drawn and typed as Settings say, zoomed `zoom` points from the Settings size, over the window's
    /// material as the split that takes keys or one stepped back. A paste that would press Return asks first, in a
    /// sheet on the window `window` finds, unless Settings say not to. Every terminal the app shows, in a split or the
    /// quick terminal, is made here, so they all look and type alike.
    init(_ client: TerminalClient, isActive: Bool = true, isFocused: Bool = true, settings: TerminalSettings,
         zoom: Double = 0, window: @escaping @MainActor () -> NSWindow?) {
        let family = settings.family
        var confirmPaste: (@MainActor (String) async -> Bool)?
        if settings.asksBeforePasting {
            confirmPaste = { text in
                await Pasting.ask(text, into: client.program ?? TerminalSettings.shellName, fontFamily: family,
                                  on: window())
            }
        }
        self.init(client, isActive: isActive, theme: settings.theme(focused: isFocused), fontFamily: family,
                  fontSize: settings.size(zoom: zoom), confirmPaste: confirmPaste,
                  optionAsMeta: settings.optionAsMeta)
    }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
