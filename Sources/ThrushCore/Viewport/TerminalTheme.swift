/// The terminal's palette and the colors used to draw its cursor, selection and find's matches.
/// To customize the built-in themes, edit a copy of `dark` or `light` and pass it to the terminal view.
public struct TerminalTheme: Equatable, Sendable {
    /// The default text, background and ANSI colors. The terminal view uses this palette for OSC color replies.
    public var palette: Terminal.Palette
    /// The color of the block, underline or bar cursor.
    public var cursor: Terminal.RGB
    /// The text color inside a block cursor. Without one, the text takes black or white, whichever contrasts more
    /// with the cursor.
    public var cursorForeground: Terminal.RGB?
    /// The background color of selected cells.
    public var selection: Terminal.RGB
    /// The text color of selected cells. Without one, the text takes black or white, whichever contrasts more with
    /// the selection.
    public var selectionForeground: Terminal.RGB?
    /// The background color of find's matches. Without one, matches draw on the palette's yellow mixed 35% over its
    /// background. Their text takes black or white, whichever contrasts more.
    public var match: Terminal.RGB?
    /// The background color of find's current match. Without one, it draws on the palette's yellow. Its text takes
    /// black or white, whichever contrasts more.
    public var currentMatch: Terminal.RGB?
    /// How opaque the background draws, from 0 to 1. Below 1, what's behind the view shows through the background,
    /// such as a window's glass, while text, cell backgrounds, the selection, find's matches and the cursor stay
    /// opaque. A background the program sets draws opaque, and so does any under Reduce Transparency or Increase
    /// Contrast.
    public var backgroundOpacity: Double

    /// Creates a theme from a terminal palette and the cursor, selection and match colors.
    public init(palette: Terminal.Palette, cursor: Terminal.RGB, cursorForeground: Terminal.RGB? = nil,
                selection: Terminal.RGB, selectionForeground: Terminal.RGB? = nil, match: Terminal.RGB? = nil,
                currentMatch: Terminal.RGB? = nil, backgroundOpacity: Double = 1) {
        self.palette = palette
        self.cursor = cursor
        self.cursorForeground = cursorForeground
        self.selection = selection
        self.selectionForeground = selectionForeground
        self.match = match
        self.currentMatch = currentMatch
        self.backgroundOpacity = backgroundOpacity
    }

    /// The default terminal theme for a dark system appearance.
    public static let dark = TerminalTheme(
        palette: .init(foreground: rgb(0xe3eaf0), background: rgb(0x131d27), ansi: [
            0x0b1016, 0xff6f74, 0x74d392, 0xf0b73f, 0x6eb7ff, 0xc598f0, 0x33cbdc, 0xc1cdd4,
            0x8697a4, 0xff9793, 0x9ce7a3, 0xffd476, 0xa9cfff, 0xd8b6ff, 0x6ee8ef, 0xf4f7f9
        ].map(rgb)), cursor: rgb(0xfd9a01), selection: rgb(0x466b85)
    )

    /// The default terminal theme for a light system appearance.
    public static let light = TerminalTheme(
        palette: .init(foreground: rgb(0x233442), background: rgb(0xfbfdfe), ansi: [
            0x000000, 0xb40032, 0x00672c, 0x7a5d00, 0x005e9e, 0x823d93, 0x006971, 0x6d767c,
            0x586d7b, 0xc9003e, 0x007634, 0x856100, 0x0069a2, 0x982b9b, 0x007278, 0x757575
        ].map(rgb)), cursor: rgb(0x995500), selection: rgb(0x7391a6)
    )

    /// The color of selected text, for the controls drawn in the selection's colors too.
    package var resolvedSelectionForeground: Terminal.RGB { selectionForeground ?? selection.ink }

    /// What the controls beside the canvas draw on in place of glass under Reduce Transparency: the background lifted
    /// 7% toward the text, which reads on it nearly as well as on the canvas.
    package var opaqueBacking: Terminal.RGB { palette.foreground.mixed(7, over: palette.background) }

    /// How opaque the background draws under a program's colors. A background the program set is its own, so it
    /// draws opaque.
    package func backgroundOpacity(under program: Terminal.ProgramColors) -> Float {
        program[.background] == nil ? Float(min(max(backgroundOpacity, 0), 1)) : 1
    }
}

private func rgb(_ hex: UInt32) -> Terminal.RGB {
    Terminal.RGB(red: UInt8(hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8), blue: UInt8(truncatingIfNeeded: hex))
}

/// The first 256 entries hold indexed terminal colors. A direct RGB token bypasses this table.
package enum Paint {
    package static let foreground: UInt32 = 256
    package static let background: UInt32 = 257
    package static let cursor: UInt32 = 258
    package static let cursorForeground: UInt32 = 259
    package static let selection: UInt32 = 260
    package static let selectionForeground: UInt32 = 261
    /// Find's matches, then the current match, each with its text color after it.
    package static let match: UInt32 = 262
    package static let currentMatch: UInt32 = 264
    /// The theme's red, which marks a failed command beside its prompt, whatever red the program sets.
    package static let failed: UInt32 = 266

    package static func token(_ color: Terminal.Color, default fallback: UInt32) -> UInt32 {
        switch color {
        case .default: fallback
        case .indexed(let i): UInt32(i)
        case let .rgb(r, g, b): 0x80000000 | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
        }
    }

    /// Which colors are still the theme's under the program's: bit `i` for ANSI color `i`, then bits 16 and 17 for
    /// the default text and background, each set unless the program set that color. The 240 indexed colors past the
    /// ANSI ones are a standard set, so, like RGB, they're always the program's own.
    static func themeColors(under program: Terminal.ProgramColors) -> UInt32 {
        var colors: UInt32 = 0
        for index in 0..<16 where program[.indexed(UInt8(index))] == nil { colors |= 1 << index }
        if program[.foreground] == nil { colors |= 1 << 16 }
        if program[.background] == nil { colors |= 1 << 17 }
        return colors
    }

    /// Whether `token` names one of `themeColors`.
    static func isTheme(_ token: UInt32, _ themeColors: UInt32) -> Bool {
        let bit = token < 16 ? token : token == foreground ? 16 : token == background ? 17 : 32
        return bit < 32 && themeColors >> bit & 1 != 0
    }

    /// The ink text draws in on `paper` when the theme chose either color. Text that contrasts with its paper by less
    /// than WCAG's 4.5:1, the level for body text, takes black or white instead, whichever contrasts more. Text in its
    /// paper's own color stays hidden, as the program meant.
    package static func legible(_ ink: UInt32, on paper: UInt32, in table: [Terminal.RGB]) -> UInt32 {
        func color(_ token: UInt32) -> Terminal.RGB {
            guard token & 0x80000000 != 0 else { return table[Int(token)] }
            return Terminal.RGB(red: UInt8(truncatingIfNeeded: token >> 16),
                                green: UInt8(truncatingIfNeeded: token >> 8), blue: UInt8(truncatingIfNeeded: token))
        }
        let text = color(ink), back = color(paper)
        let a = text.luminance + 0.05, b = back.luminance + 0.05
        guard text != back, max(a, b) < 4.5 * min(a, b) else { return ink }
        return back.isDark ? 0x80ffffff : 0x80000000
    }

    /// The program's colors replace the theme's where it set them. Selection, find's matches and a failed command's mark
    /// stay on the theme.
    package static func table(_ theme: TerminalTheme, _ program: Terminal.ProgramColors) -> [Terminal.RGB] {
        func color(_ slot: Terminal.ColorSlot) -> Terminal.RGB {
            program.resolve(slot, palette: theme.palette, cursor: theme.cursor)
        }
        let cursor = color(.cursor)
        // The theme's cursor foreground suits only the theme's cursor, not one the program sets.
        let cursorForeground = program[.cursor] == nil ? theme.cursorForeground : nil
        var colors = (0...255).map { color(.indexed(UInt8($0))) }
        colors += [color(.foreground), color(.background), cursor, cursorForeground ?? cursor.ink, theme.selection,
                   theme.resolvedSelectionForeground]
        let yellow = theme.palette.ansi[3]
        let match = theme.match ?? yellow.mixed(35, over: theme.palette.background)
        let current = theme.currentMatch ?? yellow
        colors += [match, match.ink, current, current.ink, theme.palette.ansi[1]]
        return colors
    }
}

package extension Terminal.RGB {
    /// WCAG relative luminance.
    var luminance: Double {
    0.2126 * linear[Int(red)] + 0.7152 * linear[Int(green)] + 0.0722 * linear[Int(blue)]
    }

    /// This color at `percent` over another.
    func mixed(_ percent: Int, over other: Terminal.RGB) -> Terminal.RGB {
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Int(a) * percent + Int(b) * (100 - percent) + 50) / 100) }
        return .init(red: mix(red, other.red), green: mix(green, other.green), blue: mix(blue, other.blue))
    }

    /// Black or white, whichever contrasts more with this color, for text drawn on it.
    var ink: Terminal.RGB { isDark ? .init(red: 255, green: 255, blue: 255) : .init(red: 0, green: 0, blue: 0) }

    /// Whether white text contrasts more than black on this color. WCAG's contrast ratio with white, whose luminance
    /// is 1, is 1.05 over this color's luminance plus 0.05, and with black, whose luminance is 0, it's the color's
    /// luminance plus 0.05 over 0.05. Out of line, so the inks share one copy.
    var isDark: Bool {
        @inline(never) get {
            let level = luminance + 0.05
            return 1.05 / level > level / 0.05
        }
    }
}

/// Each 8-bit sRGB component's linear value, `c / 12.92` up to 0.04045 and `((c + 0.055) / 1.055)^2.4` above,
/// with `c` from 0 to 1. The standard library has no `pow`, so x^2.4 is x² times the fifth root of x². Newton's
/// method finds that root from above, each step closer, and stops once a step no longer comes down. The values are
/// within 3 units in the last place of `pow`'s, which give every color the same ink.
private let linear: [Double] = (0...255).map { (byte: Int) -> Double in
    let c = Double(byte) / 255
    guard c > 0.04045 else { return c / 12.92 }
    let x = (c + 0.055) / 1.055, square = x * x
    var root = 1.0
    while true {
        let next = (4 * root + square / (root * root * root * root)) / 5
        guard next < root else { return square * root }
        root = next
    }
}
