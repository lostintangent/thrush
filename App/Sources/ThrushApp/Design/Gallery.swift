import AppKit
import Observation

/// The themes the terminals can draw in, the one you chose, which the app keeps in its defaults, and the one the
/// palette's list of themes previews while it's open. A launch argument such as `-theme Nord` chooses one for a single
/// run.
@MainActor @Observable final class Gallery {
    static let shared = Gallery()

    /// Thrush first, then the themes with both appearances, then the rest, each group by name.
    static let themes: [Theme] = [
        .thrush, .catppuccin, .github, .gruvbox, .one, .rosePine, .solarized, .tokyoNight, .dracula, .nord,
    ]

    /// The theme you chose, which ends any preview, so a theme Settings chooses shows at once.
    var chosen: Theme {
        didSet {
            defaults.set(chosen.name, forKey: "theme")
            previewed = nil
            showAppearance()
        }
    }

    /// The theme the list's selection shows in place of the chosen one, until the list closes.
    var previewed: Theme? {
        didSet { showAppearance() }
    }

    /// The theme every terminal draws in now.
    var inUse: Theme { previewed ?? chosen }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chosen = Self.theme(named: defaults.string(forKey: "theme")) ?? .thrush
    }

    static func theme(named name: String?) -> Theme? { themes.first { $0.name == name } }

    /// Gives the app the appearance of a theme with only one while it's in use, or the system's.
    func showAppearance() {
        guard let app = NSApp, app.appearance?.name != inUse.appearance?.name else { return }
        app.appearance = inUse.appearance
    }

    /// The list of themes, which starts on the chosen theme and shows the one the selection is on. Return chooses it,
    /// and closing the list any other way puts back the one you had.
    var list: Palette.List {
        let rows = Self.themes.map { theme in
            Palette.Row(id: theme.name, icon: .theme(theme), title: theme.name) { [self] _ in chosen = theme }
        }
        return Palette.List(placeholder: Setting.theme.title,
                            sections: { Palette.rank([.init(title: nil, rows: rows)], for: $0) },
                            chosen: chosen.name, preview: { [self] row in previewed = Self.theme(named: row.id) },
                            cancel: { [self] in previewed = nil })
    }
}
