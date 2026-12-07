import AppKit
import SwiftUI
import Thrush

/// A theme the terminals draw in, Thrush's own or one of the gallery's, in its authors' colors. A theme with a light
/// and a dark follows the system, and one with a dark alone gives its windows a dark appearance while it's in use.
struct Theme: Identifiable, Equatable, Sendable {
    let name: String
    /// The theme as its authors made it, for a dark appearance and, where it has one, a light one.
    let dark: TerminalTheme
    let light: TerminalTheme?
    /// The same as they draw over the window's glass, which glass's rule gives them as the theme loads.
    private let darkOnGlass: TerminalTheme
    private let lightOnGlass: TerminalTheme?
    /// The opaque backing the strip's glass becomes with Reduce Transparency or Increase Contrast.
    private let darkBacking: Terminal.RGB
    private let lightBacking: Terminal.RGB?

    /// A theme with its backing, or with none given, its background lifted 7% toward its text, about where a theme's
    /// own surfaces sit.
    init(_ name: String, dark: TerminalTheme, light: TerminalTheme? = nil,
         backing: (dark: Terminal.RGB, light: Terminal.RGB)? = nil) {
        func lifted(_ theme: TerminalTheme) -> Terminal.RGB {
            let (from, to) = (theme.palette.background, theme.palette.foreground)
            func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + 0.07 * (Double(b) - Double(a))).rounded()) }
            return Terminal.RGB(red: mix(from.red, to.red), green: mix(from.green, to.green),
                                blue: mix(from.blue, to.blue))
        }
        self.name = name
        self.dark = dark
        self.light = light
        darkOnGlass = dark.deepenedForGlass()
        lightOnGlass = light?.deepenedForGlass()
        darkBacking = backing?.dark ?? lifted(dark)
        lightBacking = backing?.light ?? light.map(lifted)
    }

    var id: String { name }

    static func == (a: Theme, b: Theme) -> Bool { a.name == b.name }

    /// The appearance a theme with only one gives its windows while it's in use, or nil for one that follows the
    /// system.
    var appearance: NSAppearance? { light == nil ? NSAppearance(named: .darkAqua) : nil }

    /// The theme as its authors made it, in an appearance, or in its own where it has only one.
    func original(_ scheme: ColorScheme) -> TerminalTheme { scheme == .light ? light ?? dark : dark }

    /// The theme as it draws over the window's glass, in an appearance, or in its own where it has only one.
    func onGlass(_ scheme: ColorScheme) -> TerminalTheme {
        scheme == .light ? lightOnGlass ?? darkOnGlass : darkOnGlass
    }

    /// The opaque backing the strip's glass becomes with Reduce Transparency or Increase Contrast.
    func backing(_ scheme: ColorScheme) -> Terminal.RGB { scheme == .light ? lightBacking ?? darkBacking : darkBacking }

    /// A 16 pt square of the theme's background, cut corner to corner with its light above its dark, as the palette's
    /// rows and Settings show it.
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { [dark, light] bounds in
            let square = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            NSColor(dark.palette.background).setFill()
            square.fill()
            if let light {
                NSGraphicsContext.saveGraphicsState()
                square.addClip()
                let above = NSBezierPath()
                above.move(to: .zero)
                above.line(to: NSPoint(x: bounds.maxX, y: 0))
                above.line(to: NSPoint(x: 0, y: bounds.maxY))
                above.close()
                NSColor(light.palette.background).setFill()
                above.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            // A gray rim, so a background as light or dark as the list's still shows its edge.
            NSColor(white: 0.5, alpha: 0.6).setStroke()
            square.lineWidth = 0.5
            square.stroke()
            return true
        }
        image.accessibilityDescription = name
        return image
    }
}

// MARK: - The themes

extension Theme {
    /// Thrush's own, which a new install shows, with the backing Glass in Thrush gives Latest.
    static let thrush = Theme("Thrush", dark: .dark, light: .light,
                              backing: (dark: rgb(0x1d2934), light: rgb(0xe8eef1)))

    // The gallery's, in their authors' colors. Resources/Themes names the source of each and holds its license.

    /// Mocha and Latte, from Catppuccin's port for Ghostty.
    static let catppuccin = Theme("Catppuccin",
        dark: terminal(0xcdd6f4, on: 0x1e1e2e, ansi: [
            0x45475a, 0xf38ba8, 0xa6e3a1, 0xf9e2af, 0x89b4fa, 0xf5c2e7, 0x94e2d5, 0xa6adc8,
            0x585b70, 0xf37799, 0x89d88b, 0xebd391, 0x74a8fc, 0xf2aede, 0x6bd7ca, 0xbac2de
        ], cursor: 0xf5e0dc, cursorForeground: 0x11111b, selection: 0x353749, selectionForeground: 0xcdd6f4),
        light: terminal(0x4c4f69, on: 0xeff1f5, ansi: [
            0x5c5f77, 0xd20f39, 0x40a02b, 0xdf8e1d, 0x1e66f5, 0xea76cb, 0x179299, 0xacb0be,
            0x6c6f85, 0xde293e, 0x49af3d, 0xeea02d, 0x456eff, 0xfe85d8, 0x2d9fa8, 0xbcc0cc
        ], cursor: 0xdc8a78, cursorForeground: 0xeff1f5, selection: 0xd8dae1, selectionForeground: 0x4c4f69))

    /// Dark Default and Light Default, from GitHub's theme for VS Code, whose selection is its accent at 20% over the
    /// background, as the theme's source gives it.
    static let github = Theme("GitHub",
        dark: terminal(0xe6edf3, on: 0x0d1117, ansi: [
            0x484f58, 0xff7b72, 0x3fb950, 0xd29922, 0x58a6ff, 0xbc8cff, 0x39c5cf, 0xb1bac4,
            0x6e7681, 0xffa198, 0x56d364, 0xe3b341, 0x79c0ff, 0xd2a8ff, 0x56d4dd, 0xffffff
        ], cursor: 0x2f81f7, selection: 0x142744),
        light: terminal(0x1f2328, on: 0xffffff, ansi: [
            0x24292f, 0xcf222e, 0x116329, 0x4d2d00, 0x0969da, 0x8250df, 0x1b7c83, 0x6e7781,
            0x57606a, 0xa40e26, 0x1a7f37, 0x633c01, 0x218bff, 0xa475f9, 0x3192aa, 0x8c959f
        ], cursor: 0x0969da, selection: 0xcee1f8))

    /// Pavel Pertsev's medium contrast, from his theme for Vim, whose selection is its text and background swapped.
    static let gruvbox = Theme("Gruvbox",
        dark: terminal(0xebdbb2, on: 0x282828, ansi: [
            0x282828, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0xa89984,
            0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xebdbb2
        ], cursor: 0xebdbb2, cursorForeground: 0x282828, selection: 0xebdbb2, selectionForeground: 0x665c54),
        light: terminal(0x3c3836, on: 0xfbf1c7, ansi: [
            0xfbf1c7, 0xcc241d, 0x98971a, 0xd79921, 0x458588, 0xb16286, 0x689d6a, 0x7c6f64,
            0x928374, 0x9d0006, 0x79740e, 0xb57614, 0x076678, 0x8f3f71, 0x427b58, 0x3c3836
        ], cursor: 0x3c3836, cursorForeground: 0xfbf1c7, selection: 0x3c3836, selectionForeground: 0xbdae93))

    /// One Dark and One Light, from Zed's One themes, which carry Atom's.
    static let one = Theme("One",
        dark: terminal(0xabb2bf, on: 0x282c34, ansi: [
            0x282c34, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xabb2bf,
            0x636d83, 0xea858b, 0xaad581, 0xffd885, 0x85c1ff, 0xd398eb, 0x6ed5de, 0xfafafa
        ], cursor: 0x74ade8, selection: 0x3a4b5f),
        light: terminal(0x2a2c33, on: 0xfafafa, ansi: [
            0x000000, 0xde3e35, 0x3f953a, 0xd2b67c, 0x2f5af3, 0x950095, 0x0997b3, 0xbbbbbb,
            0x000000, 0xde3e35, 0x3f953a, 0xd2b67c, 0x2f5af3, 0xa00095, 0x0bbcd6, 0xffffff
        ], cursor: 0x5c78e2, selection: 0xd4dbf4))

    /// Rosé Pine and its Dawn, from Rosé Pine's port for Ghostty.
    static let rosePine = Theme("Rosé Pine",
        dark: terminal(0xe0def4, on: 0x191724, ansi: [
            0x26233a, 0xeb6f92, 0x31748f, 0xf6c177, 0x9ccfd8, 0xc4a7e7, 0xebbcba, 0xe0def4,
            0x6e6a86, 0xeb6f92, 0x31748f, 0xf6c177, 0x9ccfd8, 0xc4a7e7, 0xebbcba, 0xe0def4
        ], cursor: 0xe0def4, cursorForeground: 0x191724, selection: 0x403d52, selectionForeground: 0xe0def4),
        light: terminal(0x575279, on: 0xfaf4ed, ansi: [
            0xf2e9e1, 0xb4637a, 0x286983, 0xea9d34, 0x56949f, 0x907aa9, 0xd7827e, 0x575279,
            0x9893a5, 0xb4637a, 0x286983, 0xea9d34, 0x56949f, 0x907aa9, 0xd7827e, 0x575279
        ], cursor: 0x575279, cursorForeground: 0xfaf4ed, selection: 0xdfdad9, selectionForeground: 0x575279))

    /// Ethan Schoonover's, from his Xresources and the selection his README pairs.
    static let solarized = Theme("Solarized",
        dark: terminal(0x839496, on: 0x002b36, ansi: [
            0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
            0x002b36, 0xcb4b16, 0x586e75, 0x657b83, 0x839496, 0x6c71c4, 0x93a1a1, 0xfdf6e3
        ], cursor: 0x839496, cursorForeground: 0x073642, selection: 0x073642, selectionForeground: 0x93a1a1),
        light: terminal(0x657b83, on: 0xfdf6e3, ansi: [
            0x073642, 0xdc322f, 0x859900, 0xb58900, 0x268bd2, 0xd33682, 0x2aa198, 0xeee8d5,
            0x002b36, 0xcb4b16, 0x586e75, 0x657b83, 0x839496, 0x6c71c4, 0x93a1a1, 0xfdf6e3
        ], cursor: 0x657b83, cursorForeground: 0xeee8d5, selection: 0xeee8d5, selectionForeground: 0x586e75))

    /// Night and Day, from Folke Lemaitre's ports for Ghostty.
    static let tokyoNight = Theme("Tokyo Night",
        dark: terminal(0xc0caf5, on: 0x1a1b26, ansi: [
            0x15161e, 0xf7768e, 0x9ece6a, 0xe0af68, 0x7aa2f7, 0xbb9af7, 0x7dcfff, 0xa9b1d6,
            0x414868, 0xff899d, 0x9fe044, 0xfaba4a, 0x8db0ff, 0xc7a9ff, 0xa4daff, 0xc0caf5
        ], cursor: 0xc0caf5, selection: 0x283457, selectionForeground: 0xc0caf5),
        light: terminal(0x3760bf, on: 0xe1e2e7, ansi: [
            0xb4b5b9, 0xf52a65, 0x587539, 0x8c6c3e, 0x2e7de9, 0x9854f1, 0x007197, 0x6172b0,
            0xa1a6c5, 0xff4774, 0x5c8524, 0xa27629, 0x358aff, 0xa463ff, 0x007ea8, 0x3760bf
        ], cursor: 0x3760bf, selection: 0xb7c1e3, selectionForeground: 0x3760bf))

    /// From Dracula's port for Alacritty, which follows its specification.
    static let dracula = Theme("Dracula",
        dark: terminal(0xf8f8f2, on: 0x282a36, ansi: [
            0x21222c, 0xff5555, 0x50fa7b, 0xf1fa8c, 0xbd93f9, 0xff79c6, 0x8be9fd, 0xf8f8f2,
            0x6272a4, 0xff6e6e, 0x69ff94, 0xffffa5, 0xd6acff, 0xff92df, 0xa4ffff, 0xffffff
        ], cursor: 0xf8f8f2, cursorForeground: 0x282a36, selection: 0x44475a))

    /// From Nord's port for Alacritty.
    static let nord = Theme("Nord",
        dark: terminal(0xd8dee9, on: 0x2e3440, ansi: [
            0x3b4252, 0xbf616a, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x88c0d0, 0xe5e9f0,
            0x4c566a, 0xbf616a, 0xa3be8c, 0xebcb8b, 0x81a1c1, 0xb48ead, 0x8fbcbb, 0xeceff4
        ], cursor: 0xd8dee9, cursorForeground: 0x2e3440, selection: 0x4c566a))

    private static func terminal(_ foreground: UInt32, on background: UInt32, ansi: [UInt32], cursor: UInt32,
                                 cursorForeground: UInt32? = nil, selection: UInt32,
                                 selectionForeground: UInt32? = nil) -> TerminalTheme {
        TerminalTheme(palette: .init(foreground: rgb(foreground), background: rgb(background), ansi: ansi.map(rgb)),
                      cursor: rgb(cursor), cursorForeground: cursorForeground.map(rgb), selection: rgb(selection),
                      selectionForeground: selectionForeground.map(rgb))
    }

    private static func rgb(_ hex: UInt32) -> Terminal.RGB {
        Terminal.RGB(red: UInt8(hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8),
                     blue: UInt8(truncatingIfNeeded: hex))
    }
}

extension NSColor {
    convenience init(_ rgb: Terminal.RGB) {
        self.init(srgbRed: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255,
                  alpha: 1)
    }
}
