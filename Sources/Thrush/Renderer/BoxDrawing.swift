import CoreGraphics
import CoreText

/// Box-drawing characters, the lines of U+2500–257F and the block elements of U+2580–259F, drawn from the cell's own
/// pixels rather than the font. A font draws them inside its own line height and advance, so in a taller row or at a
/// fractional advance its bars, bands and boxes break at every cell. Each one here fills its cell exactly, so it
/// meets its neighbors on every side, and every line sits at the same thickness and center in every cell.
struct BoxDrawing {
    /// A light line's width in whole pixels, from the font's own vertical line. A heavy line is twice it, and a
    /// double line is two light lines a light line apart.
    let light: Int

    init(font: CTFont, scale: CGFloat) {
        var bar: UniChar = 0x2502
        var glyph: CGGlyph = 0
        let stem = CTFontGetGlyphsForCharacters(font, &bar, &glyph, 1)
            ? CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, nil, 1).width
            : CTFontGetUnderlineThickness(font)
        light = max(1, Int((stem * scale).rounded()))
    }

    /// The box-drawing character a cell's text holds, if it holds just one. Each is three UTF-8 bytes starting with
    /// E2, so other text leaves at its length or first byte.
    static func character(_ text: String) -> Unicode.Scalar? {
        let bytes = text.utf8
        guard bytes.count == 3, bytes.first == 0xE2, let scalar = text.unicodeScalars.first,
              (0x2500...0x259F).contains(scalar.value) else { return nil }
        return scalar
    }

    /// Draws `character` in white over a cleared context `width` × `height` pixels, with y running down from the
    /// cell's top.
    func draw(_ character: Unicode.Scalar, in context: CGContext, width: Int, height: Int) {
        let code = Int(character.value)
        var canvas = Canvas(context: context, width: width, height: height)
        switch code {
        case 0x2580...0x259F: block(code, on: &canvas)
        case 0x2504...0x250B, 0x254C...0x254F: dashes(code, on: &canvas)
        case 0x256D...0x2570: arc(Self.arms(code), on: canvas)
        case 0x2571...0x2573: diagonals(code, on: canvas)
        default: lines(Self.arms(code), on: &canvas)
        }
    }

    enum Weight { case none, light, heavy, double }

    /// The weights of a line character's four arms, from the cell's center to each of its edges.
    struct Arms {
        var up = Weight.none, right = Weight.none, down = Weight.none, left = Weight.none
    }

    /// Each line character's arms as up, right, down and left: "l" light, "h" heavy, "d" double and a space for
    /// none. The dashed lines and arcs list the arms they follow, and the diagonals list none.
    private static let table = [
        " l l", " h h", "l l ", "h h ", " l l", " h h", "l l ", "h h ",  // ─━│┃┄┅┆┇
        " l l", " h h", "l l ", "h h ", " ll ", " hl ", " lh ", " hh ",  // ┈┉┊┋┌┍┎┏
        "  ll", "  lh", "  hl", "  hh", "ll  ", "lh  ", "hl  ", "hh  ",  // ┐┑┒┓└┕┖┗
        "l  l", "l  h", "h  l", "h  h", "lll ", "lhl ", "hll ", "llh ",  // ┘┙┚┛├┝┞┟
        "hlh ", "hhl ", "lhh ", "hhh ", "l ll", "l lh", "h ll", "l hl",  // ┠┡┢┣┤┥┦┧
        "h hl", "h lh", "l hh", "h hh", " lll", " llh", " hll", " hlh",  // ┨┩┪┫┬┭┮┯
        " lhl", " lhh", " hhl", " hhh", "ll l", "ll h", "lh l", "lh h",  // ┰┱┲┳┴┵┶┷
        "hl l", "hl h", "hh l", "hh h", "llll", "lllh", "lhll", "lhlh",  // ┸┹┺┻┼┽┾┿
        "hlll", "llhl", "hlhl", "hllh", "hhll", "llhh", "lhhl", "hhlh",  // ╀╁╂╃╄╅╆╇
        "lhhh", "hlhh", "hhhl", "hhhh", " l l", " h h", "l l ", "h h ",  // ╈╉╊╋╌╍╎╏
        " d d", "d d ", " dl ", " ld ", " dd ", "  ld", "  dl", "  dd",  // ═║╒╓╔╕╖╗
        "ld  ", "dl  ", "dd  ", "l  d", "d  l", "d  d", "ldl ", "dld ",  // ╘╙╚╛╜╝╞╟
        "ddd ", "l ld", "d dl", "d dd", " dld", " ldl", " ddd", "ld d",  // ╠╡╢╣╤╥╦╧
        "dl l", "dd d", "ldld", "dldl", "dddd", " ll ", "  ll", "l  l",  // ╨╩╪╫╬╭╮╯
        "ll  ", "    ", "    ", "    ", "   l", "l   ", " l  ", "  l ",  // ╰╱╲╳╴╵╶╷
        "   h", "h   ", " h  ", "  h ", " h l", "l h ", " l h", "h l ",  // ╸╹╺╻╼╽╾╿
    ]

    private static func arms(_ code: Int) -> Arms {
        let weights = table[code - 0x2500].map { letter -> Weight in
            switch letter {
            case "l": .light
            case "h": .heavy
            case "d": .double
            default: .none
            }
        }
        return Arms(up: weights[0], right: weights[1], down: weights[2], left: weights[3])
    }

    /// A line's pixels across an axis `length` pixels long, centered. A double line's two strokes lie either side
    /// of the light line's place, a light line apart.
    private func band(_ weight: Weight, across length: Int) -> Range<Int> {
        let stroke = weight == .heavy ? 2 * light : light
        let start = (length - stroke) / 2
        return weight == .double ? (start - light)..<(start + 2 * light) : start..<(start + stroke)
    }

    /// Draws the arms that run along x, from the left and right edges to the junction with the arms that cross
    /// them. With `transposed`, the same rules draw the up and down arms.
    private func lines(_ arms: Arms, on canvas: inout Canvas) {
        for transposed in [false, true] {
            canvas.transposed = transposed
            let (left, right, up, down) = transposed ? (arms.up, arms.down, arms.left, arms.right)
                                                     : (arms.left, arms.right, arms.up, arms.down)
            let length = canvas.length, depth = canvas.depth
            let center = band(.light, across: length)
            // How far the crossing arms reach along this axis, so an arm that meets them covers the junction. With no
            // crossing arms, the arms meet at the middle the half blocks use, so a capped bar like ╻ ends level with ▄.
            let middle = Int((Double(length) / 2).rounded())
            let junction = up == .none && down == .none ? middle..<middle
                : band([up, down].contains(.heavy) ? .heavy : [up, down].contains(.double) ? .double : .light,
                       across: length)
            // A light or heavy arm into a double line that runs straight on stops at its near stroke, unless the arm
            // crosses it.
            let stopsShort = up == .double && down == .double && left != right
            let leftEnd = stopsShort ? center.lowerBound : junction.upperBound
            let rightStart = stopsShort ? center.upperBound : junction.lowerBound
            for (weight, isLeft) in [(left, true), (right, false)] where weight != .none {
                let along = { (end: Int) in isLeft ? 0..<end : end..<length }
                if weight == .double {
                    let outer = band(.double, across: depth), inner = band(.light, across: depth)
                    // Each stroke turns into the crossing double line's near stroke, or runs on past it.
                    for (stroke, turns) in [(outer.lowerBound..<inner.lowerBound, up == .double),
                                            (inner.upperBound..<outer.upperBound, down == .double)] {
                        let end = isLeft ? (turns ? center.lowerBound : junction.upperBound)
                                         : (turns ? center.upperBound : junction.lowerBound)
                        canvas.fill(along: along(end), across: stroke)
                    }
                } else {
                    canvas.fill(along: along(isLeft ? leftEnd : rightStart), across: band(weight, across: depth))
                }
            }
        }
    }

    /// A light or heavy line broken into two, three or four dashes. Each dash leaves half its gap at either end,
    /// so the gaps between cells match the gaps within them.
    private func dashes(_ code: Int, on canvas: inout Canvas) {
        let arms = Self.arms(code)
        let count = code >= 0x254C ? 2 : code >= 0x2508 ? 4 : 3
        canvas.transposed = arms.up != .none
        let weight = canvas.transposed ? arms.up : arms.left
        let length = canvas.length
        let gap = max(1, Int((Double(length) / Double(count) / 4).rounded()))
        for dash in 0..<count {
            let start = Int((Double(length * dash) / Double(count)).rounded())
            let end = Int((Double(length * (dash + 1)) / Double(count)).rounded())
            canvas.fill(along: (start + gap / 2)..<(end - (gap - gap / 2)), across: band(weight, across: canvas.depth))
        }
    }

    /// A light corner that rounds from its horizontal arm into its vertical one, through a quarter circle as wide as
    /// the cell allows.
    private func arc(_ arms: Arms, on canvas: Canvas) {
        let width = CGFloat(canvas.width), height = CGFloat(canvas.height), stroke = CGFloat(light)
        let center = CGPoint(x: CGFloat(band(.light, across: canvas.width).lowerBound) + stroke / 2,
                             y: CGFloat(band(.light, across: canvas.height).lowerBound) + stroke / 2)
        let radius = min(center.x, width - center.x, center.y, height - center.y)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: arms.right == .none ? 0 : width, y: center.y))
        let end = CGPoint(x: center.x, y: arms.down == .none ? 0 : height)
        path.addArc(tangent1End: center, tangent2End: end, radius: radius)
        path.addLine(to: end)
        canvas.stroke(path, width: stroke)
    }

    /// Lines from corner to corner. Each runs on past the cell so its full width reaches the corner, where it meets
    /// the next cell's line.
    private func diagonals(_ code: Int, on canvas: Canvas) {
        let width = CGFloat(canvas.width), height = CGFloat(canvas.height)
        let reach = CGFloat(light) / (width * width + height * height).squareRoot()
        let path = CGMutablePath()
        if code != 0x2572 {  // ╱
            path.move(to: CGPoint(x: width * (1 + reach), y: -height * reach))
            path.addLine(to: CGPoint(x: -width * reach, y: height * (1 + reach)))
        }
        if code != 0x2571 {  // ╲
            path.move(to: CGPoint(x: -width * reach, y: -height * reach))
            path.addLine(to: CGPoint(x: width * (1 + reach), y: height * (1 + reach)))
        }
        canvas.stroke(path, width: CGFloat(light))
    }

    /// Halves, eighths, quadrants and shades. Eighths split the cell at the same rounded pixels, so ▀ and ▄ or ▌
    /// and ▐ together fill it exactly.
    private func block(_ code: Int, on canvas: inout Canvas) {
        let width = canvas.width, height = canvas.height
        func x(_ eighths: Int) -> Int { Int((Double(width * eighths) / 8).rounded()) }
        func y(_ eighths: Int) -> Int { Int((Double(height * eighths) / 8).rounded()) }
        switch code {
        case 0x2580: canvas.fill(x: 0..<width, y: 0..<y(4))  // ▀
        case 0x2581...0x2588: canvas.fill(x: 0..<width, y: y(0x2588 - code)..<height)  // ▁ to █, from the bottom
        case 0x2589...0x258F: canvas.fill(x: 0..<x(0x2590 - code), y: 0..<height)  // ▉ to ▏, from the left
        case 0x2590: canvas.fill(x: x(4)..<width, y: 0..<height)  // ▐
        case 0x2591...0x2593: canvas.fill(x: 0..<width, y: 0..<height, alpha: CGFloat(code - 0x2590) / 4)  // ░▒▓
        case 0x2594: canvas.fill(x: 0..<width, y: 0..<y(1))  // ▔
        case 0x2595: canvas.fill(x: x(7)..<width, y: 0..<height)  // ▕
        default:
            // ▖▗▘▙▚▛▜▝▞▟, with a bit for each quarter: upper left, upper right, lower left and lower right.
            let quarters = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14][code - 0x2596]
            for (bit, columns, rows) in [(1, 0..<x(4), 0..<y(4)), (2, x(4)..<width, 0..<y(4)),
                                         (4, 0..<x(4), y(4)..<height), (8, x(4)..<width, y(4)..<height)]
            where quarters & bit != 0 {
                canvas.fill(x: columns, y: rows)
            }
        }
    }

    /// A cell's pixels with y running down. While `transposed`, a fill along and across swaps x and y, so one
    /// set of rules draws both horizontal and vertical arms.
    private struct Canvas {
        let context: CGContext
        let width: Int
        let height: Int
        var transposed = false

        init(context: CGContext, width: Int, height: Int) {
            self.context = context
            self.width = width
            self.height = height
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
        }

        var length: Int { transposed ? height : width }
        var depth: Int { transposed ? width : height }

        func fill(along: Range<Int>, across: Range<Int>) {
            transposed ? fill(x: across, y: along) : fill(x: along, y: across)
        }

        func fill(x: Range<Int>, y: Range<Int>, alpha: CGFloat = 1) {
            guard !x.isEmpty, !y.isEmpty else { return }
            context.setAlpha(alpha)
            context.fill(CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count))
            context.setAlpha(1)
        }

        func stroke(_ path: CGPath, width: CGFloat) {
            context.addPath(path)
            context.setLineWidth(width)
            context.setLineCap(.butt)
            context.strokePath()
        }
    }
}
