import AppKit
import SwiftUI
import Thrush

/// The hue a tab takes from its project, one of six inks of the terminal's theme, so the chrome belongs to the
/// terminal's palette and follows its theme.
enum Tint: String, Codable, CaseIterable, Sendable {
    case blue, magenta, green, cyan, red, yellow

    /// The project's tint for a folder: its nearest folder with a `.git`, hashed over blue, magenta, green and cyan, so a
    /// project keeps its color across tabs, windows and launches. The home folder and anything outside it have none.
    @MainActor static func project(of folder: URL?) -> Tint? {
        guard let folder else { return nil }
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        if let tint = known[path] { return tint }
        let tint = root(of: path).map { root in projects[Int(fnv1a(root) % UInt64(projects.count))] }
        known[path] = tint
        return tint
    }

    var name: String { rawValue.capitalized }

    /// The hue in the theme in use, which follows it as the palette previews another.
    @MainActor func color(_ scheme: ColorScheme) -> Color { color(scheme, in: Gallery.shared.inUse) }

    /// The hue in a theme, as its authors made it.
    func color(_ scheme: ColorScheme, in theme: Theme) -> Color { Color(theme.original(scheme).palette.ansi[index]) }

    /// The color's place in the theme's 16 inks.
    private var index: Int {
        switch self {
        case .red: 1
        case .green: 2
        case .yellow: 3
        case .blue: 4
        case .magenta: 5
        case .cyan: 6
        }
    }

    /// The hues a project takes. Red and yellow mean Failed and Bell in the strip, so only Tab Color gives them.
    private static let projects: [Tint] = [.blue, .magenta, .green, .cyan]
    @MainActor private static var known: [String: Tint?] = [:]

    private static func root(of path: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path(percentEncoded: false)
        let homePrefix = home.hasSuffix("/") ? home : home + "/"
        var folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        while folder.hasPrefix(homePrefix) {
            if FileManager.default.fileExists(atPath: folder + "/.git") { return folder }
            guard let slash = folder.lastIndex(of: "/") else { return nil }
            folder = String(folder[..<slash])
        }
        return nil
    }

    /// A hash that stays the same from one launch to the next, unlike Swift's.
    private static func fnv1a(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}

extension Color {
    init(_ rgb: Terminal.RGB) {
        self.init(.sRGB, red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255)
    }
}
