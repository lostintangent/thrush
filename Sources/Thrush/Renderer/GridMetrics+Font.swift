import CoreGraphics
import CoreText
import ThrushCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Every view draws with the system's monospaced font, and Core Text measures the numbers the grid's
/// metrics take. Bounds arrive in points, and the grid's edges are pixels.
extension GridMetrics {
    /// The point size a view draws at until its app sets one, before Dynamic Type on iPhone.
    static let defaultPointSize: CGFloat = 13
    /// Each row's height as a multiple of the point size.
    #if os(macOS)
    static let lineHeightMultiple: CGFloat = 18 / 14
    #else
    static let lineHeightMultiple: CGFloat = 18 / 13
    #endif

    #if os(iOS)
    /// The default size scales with Dynamic Type the way body text does, up to the largest standard size.
    /// The accessibility sizes beyond it would leave too few columns to run a shell.
    static func defaultPointSize(for category: UIContentSizeCategory) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: min(category, .extraExtraExtraLarge))
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: defaultPointSize, compatibleWith: traits)
    }
    #endif

    init(scale: CGFloat, pointSize size: CGFloat = defaultPointSize) {
        #if os(macOS)
        let padding = (top: 10.0, right: 12.0, bottom: 10.0, left: 12.0)
        #else
        let padding = (top: 8.0, right: 10.0, bottom: 8.0, left: 10.0)
        #endif
        let font = Self.font(ofSize: size)
        func glyph(_ character: Character) -> CGGlyph {
            var unit = UniChar(character.asciiValue!)
            var glyph: CGGlyph = 0
            precondition(CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1))
            return glyph
        }
        var digit = glyph("0")
        var letter = glyph("l")
        var bar: UniChar = 0x2502
        var stem: CGGlyph = 0
        self.init(scale: scale, pointSize: size, lineHeight: Self.lineHeightMultiple, padding: padding,
                  advance: CTFontGetAdvancesForGlyphs(font, .horizontal, &digit, nil, 1),
                  ascent: CTFontGetAscent(font), xHeight: CTFontGetXHeight(font),
                  ascender: CTFontGetBoundingRectsForGlyphs(font, .horizontal, &letter, nil, 1).maxY,
                  underline: (position: Double(CTFontGetUnderlinePosition(font)),
                              thickness: Double(CTFontGetUnderlineThickness(font))),
                  boxStroke: CTFontGetGlyphsForCharacters(font, &bar, &stem, 1)
                      ? CTFontGetBoundingRectsForGlyphs(font, .horizontal, &stem, nil, 1).width : nil)
    }

    static func font(ofSize size: CGFloat, bold: Bool = false) -> CTFont {
        #if os(macOS)
        NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
        #else
        UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
        #endif
    }

    var font: CTFont { Self.font(ofSize: pointSize) }

    /// The font in a style. Bold is the font's bold weight, as Terminal.app and Safari draw it, rather than the
    /// semibold Core Text's bold trait picks for the system's monospaced font.
    func font(bold: Bool, italic: Bool) -> CTFont {
        let font = Self.font(ofSize: pointSize, bold: bold)
        return italic ? CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitItalic, .traitItalic) ?? font : font
    }

    /// The grid that fits `bounds` above the `inset` that covers its bottom.
    func size(in bounds: CGSize, inset: CGFloat = 0) -> Terminal.Size {
        size(width: Int((bounds.width * scale).rounded()), height: Int((bounds.height * scale).rounded()),
             inset: Int((inset * scale).rounded()))
    }
}
