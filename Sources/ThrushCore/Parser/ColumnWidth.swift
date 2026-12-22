/// Returns how many grid columns a scalar occupies: the pinned reference's Unicode 11 widths, with Unicode 18's
/// wide scalars in U+1F000 to U+1FFFF.
enum ColumnWidth {
    static func of(_ scalar: Unicode.Scalar) -> Int {
        let width = entry(scalar.value)
        return width == 3 ? (isSkinTone(scalar.value) ? 2 : 1) : width
    }

    /// The glyph the parser decodes a scalar to: the scalar with the flag for its width. A regional indicator or
    /// a skin tone modifier may join the character before it, so it carries the zero-width flag, which has it print on
    /// its own as a combining mark does, at the width `of` gives.
    static func glyph(_ scalar: Unicode.Scalar) -> UInt32 {
        let value = scalar.value
        let code = entry(value)
        if code == 3, isRegionalIndicator(value) || isSkinTone(value) {
            return value | Terminal.StoredCell.zeroWidth
        }
        return value | flags[code]
    }

    /// The flag a glyph carries for each of the table's codes. A narrow emoji is a plain narrow glyph.
    private static let flags: InlineArray<4, UInt32> = [Terminal.StoredCell.zeroWidth, 0, Terminal.StoredCell.wide, 0]

    /// A narrow emoji, such as ❤, © or the keycap base 1, takes one column on its own and two once a variation
    /// selector 16 asks for its emoji presentation.
    static func isNarrowEmoji(_ scalar: UInt32) -> Bool {
        entry(scalar) == 3 && !isRegionalIndicator(scalar) && !isSkinTone(scalar)
    }

    /// An emoji that can begin or continue a zero-width joiner sequence: a narrow emoji, or a wide character among
    /// the arrows, symbols and pictographs, apart from regional indicators and skin tone modifiers.
    static func isEmoji(_ scalar: UInt32) -> Bool {
        guard scalar >= 0x80, !isRegionalIndicator(scalar), !isSkinTone(scalar) else { return false }
        let width = entry(scalar)
        return width == 3 || width == 2 && (scalar &- 0x2190 < 0xa70 || scalar &- 0x1_f000 < 0x1000)
    }

    /// One of the 26 letters that pair into a flag.
    static func isRegionalIndicator(_ scalar: UInt32) -> Bool { scalar &- 0x1_f1e6 < 26 }

    /// One of the five skin tone modifiers.
    static func isSkinTone(_ scalar: UInt32) -> Bool { scalar &- 0x1_f3fb < 5 }

    /// The table's two bits for a scalar: its width, or 3 for a narrow emoji, a regional indicator or a skin tone
    /// modifier, whose width depends on its neighbors. Each page holds eight words, each containing 32 two-bit
    /// entries.
    private static func entry(_ scalar: UInt32) -> Int {
        let code = Int(scalar)
        let page = Int(pageIndices[code >> 8])
        let word = widthWords[page * 8 + (code & 255) / 32]
        return Int((word >> ((code & 31) * 2)) & 3)
    }
}
