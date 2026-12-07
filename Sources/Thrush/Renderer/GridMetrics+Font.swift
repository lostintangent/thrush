import CoreGraphics
import CoreText
import ThrushCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A view draws with the font family its app names, or the system's monospaced font, and Core Text measures the
/// numbers the grid's metrics take. Bounds arrive in points, and the grid's edges are pixels.
extension GridMetrics {
    /// The point size a view draws at until its app sets one, before Dynamic Type on iPhone.
    static let defaultPointSize: CGFloat = 13

    #if os(iOS)
    /// The default size scales with Dynamic Type the way body text does, up to the largest standard size.
    /// The accessibility sizes beyond it would leave too few columns to run a shell.
    static func defaultPointSize(for category: UIContentSizeCategory) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: min(category, .extraExtraExtraLarge))
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: defaultPointSize, compatibleWith: traits)
    }
    #endif

    init(scale: CGFloat, fontFamily family: String? = nil, pointSize size: CGFloat = defaultPointSize) {
        #if os(macOS)
        let padding = (top: 10.0, right: 12.0, bottom: 10.0, left: 12.0), lineHeight = 18.0 / 14
        #else
        let padding = (top: 8.0, right: 10.0, bottom: 8.0, left: 10.0), lineHeight = 18.0 / 13
        #endif
        let font = Self.font(family: family, size: size)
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
        self.init(scale: scale, fontFamily: family, pointSize: size, lineHeight: lineHeight, padding: padding,
                  advance: CTFontGetAdvancesForGlyphs(font, .horizontal, &digit, nil, 1),
                  ascent: CTFontGetAscent(font), xHeight: CTFontGetXHeight(font),
                  ascender: CTFontGetBoundingRectsForGlyphs(font, .horizontal, &letter, nil, 1).maxY,
                  underline: (position: Double(CTFontGetUnderlinePosition(font)),
                              thickness: Double(CTFontGetUnderlineThickness(font))),
                  boxStroke: CTFontGetGlyphsForCharacters(font, &bar, &stem, 1)
                      ? CTFontGetBoundingRectsForGlyphs(font, .horizontal, &stem, nil, 1).width : nil)
    }

    /// The family's regular or bold face. A family that's `nil`, isn't installed or can't draw the digit and letter
    /// the grid is measured by takes the system's monospaced font. Its bold is the font's bold weight, as Terminal.app
    /// and Safari draw it, rather than the semibold Core Text's bold trait picks for it.
    static func font(family: String?, size: CGFloat, bold: Bool = false) -> CTFont {
        if let family, let font = installedFont(family: family, size: size) {
            return bold ? CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitBold, .traitBold) ?? font : font
        }
        #if os(macOS)
        return NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
        #else
        return UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular) as CTFont
        #endif
    }

    /// Core Text answers a family it doesn't have with another font, so the family must be the one asked for.
    private static func installedFont(family: String, size: CGFloat) -> CTFont? {
        let attributes = [kCTFontFamilyNameAttribute: family] as CFDictionary
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes), size, nil)
        var characters: [UniChar] = [0x30, 0x6C], glyphs: [CGGlyph] = [0, 0]
        guard (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame,
              CTFontGetGlyphsForCharacters(font, &characters, &glyphs, 2) else { return nil }
        return font
    }

    /// The font in a style.
    func font(bold: Bool, italic: Bool) -> CTFont {
        let font = Self.font(family: fontFamily, size: pointSize, bold: bold)
        return italic ? CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .traitItalic, .traitItalic) ?? font : font
    }

    /// The grid that fits `bounds` above the `inset` that covers its bottom.
    func size(in bounds: CGSize, inset: CGFloat = 0) -> Terminal.Size {
        size(width: Int((bounds.width * scale).rounded()), height: Int((bounds.height * scale).rounded()),
             inset: Int((inset * scale).rounded()))
    }
}
