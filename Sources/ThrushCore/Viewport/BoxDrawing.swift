/// Box-drawing characters, the lines of U+2500–257F and the block elements of U+2580–259F, the braille patterns of
/// U+2800–28FF and Powerline's separators of U+E0B0–E0BF, drawn from the cell's own pixels rather than the font.
/// A font draws them inside its own line height and advance, so in a taller row or at a fractional advance its bars,
/// bands, boxes, graphs and prompts break at every cell. Each one here fills its cell exactly, so it meets its
/// neighbors on every side, and every line sits at the same thickness and center in every cell.
///
/// Each character becomes steps in the cell's pixels, with y running down from its top, and a renderer rasterizes
/// them into its atlas in white, in order.
package struct BoxDrawing {
    /// A light line's width in whole pixels, from the font's own vertical line. A heavy line is twice it, and a
    /// double line is two light lines a light line apart.
    package let light: Int

    package init(light: Int) {
        self.light = light
    }

    /// The drawing in order, as a 2D canvas or Core Graphics takes it.
    package enum Step: Equatable {
        /// Whole pixels, filled at an opacity.
        case fill(x: Range<Int>, y: Range<Int>, alpha: Double)
        case move(x: Double, y: Double)
        case line(x: Double, y: Double)
        /// A line toward `(x1, y1)` that rounds through a circle of `radius` into the line from there toward
        /// `(x2, y2)`, like a canvas's `arcTo`.
        case arc(x1: Double, y1: Double, x2: Double, y2: Double, radius: Double)
        /// A cubic curve toward `(x, y)` that leaves toward `(x1, y1)` and arrives from `(x2, y2)`, like a canvas's
        /// `bezierCurveTo`.
        case curve(x1: Double, y1: Double, x2: Double, y2: Double, x: Double, y: Double)
        /// Strokes the path so far a light line wide with flat ends. It strokes in one go, so where its lines cross is
        /// covered once.
        case stroke
        /// Fills the shape the path so far closes.
        case fillPath
    }

    /// Whether `scalar` is a character drawn here. Nearly every character a row holds lies below all three ranges,
    /// so one comparison settles it.
    package static func draws(_ scalar: UInt32) -> Bool {
        scalar >= 0x2500
            && (scalar <= 0x259F || (0x2800...0x28FF).contains(scalar) || (0xE0B0...0xE0BF).contains(scalar))
    }

    /// The steps that draw `character` in a cell `width` × `height` pixels.
    package func steps(_ character: Unicode.Scalar, width: Int, height: Int) -> [Step] {
        let code = Int(character.value)
        var canvas = Canvas(width: width, height: height)
        switch code {
        case 0xE0B0...0xE0BF: powerline(code, on: &canvas)
        case 0x2800...0x28FF: braille(code, on: &canvas)
        case 0x2580...0x259F: block(code, on: &canvas)
        case 0x2504...0x250B, 0x254C...0x254F: dashes(code, on: &canvas)
        case 0x256D...0x2570: arc(Self.arms(code), on: &canvas)
        case 0x2571...0x2573: diagonals(code, on: &canvas)
        default: lines(Self.arms(code), on: &canvas)
        }
        return canvas.steps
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

    // Out of line, so each box glyph the view rasterizes shares one copy.
    @inline(never)
    private static func arms(_ code: Int) -> Arms {
        let text = table[code - 0x2500]
        let letters = text.utf8Span.span
        func weight(_ letter: UInt8) -> Weight {
            switch letter {
            case UInt8(ascii: "l"): .light
            case UInt8(ascii: "h"): .heavy
            case UInt8(ascii: "d"): .double
            default: .none
            }
        }
        return Arms(up: weight(letters[0]), right: weight(letters[1]),
                    down: weight(letters[2]), left: weight(letters[3]))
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
    private func arc(_ arms: Arms, on canvas: inout Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height), stroke = Double(light)
        let x = Double(band(.light, across: canvas.width).lowerBound) + stroke / 2
        let y = Double(band(.light, across: canvas.height).lowerBound) + stroke / 2
        let radius = min(x, width - x, y, height - y)
        let end = (x: x, y: arms.down == .none ? 0 : height)
        canvas.steps += [.move(x: arms.right == .none ? 0 : width, y: y),
                         .arc(x1: x, y1: y, x2: end.x, y2: end.y, radius: radius), .line(x: end.x, y: end.y), .stroke]
    }

    /// Lines from corner to corner. Each runs on past the cell so its full width reaches the corner, where it meets
    /// the next cell's line.
    private func diagonals(_ code: Int, on canvas: inout Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height)
        let reach = Double(light) / (width * width + height * height).squareRoot()
        if code != 0x2572 {  // ╱
            canvas.steps += [.move(x: width * (1 + reach), y: -height * reach), .line(x: -width * reach, y: height * (1 + reach))]
        }
        if code != 0x2571 {  // ╲
            canvas.steps += [.move(x: -width * reach, y: -height * reach), .line(x: width * (1 + reach), y: height * (1 + reach))]
        }
        canvas.steps.append(.stroke)
    }

    /// Powerline's separators, which prompts and status lines join their colored segments with. The solid arrows,
    /// half circles and triangles fill the row's height along their flat side, so a segment's color runs on into
    /// them with no seam, and their point, curve or slope reaches the far edge. The thin chevrons, arcs and slashes
    /// split a segment along the same outlines. Those that point or lean left mirror those that point or lean right.
    private func powerline(_ code: Int, on canvas: inout Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height), middle = height / 2
        let mirrored = [0xE0B2, 0xE0B3, 0xE0B6, 0xE0B7, 0xE0BA, 0xE0BE].contains(code)
        func x(_ x: Double) -> Double { mirrored ? width - x : x }
        switch code {
        case 0xE0B0, 0xE0B2:  // Solid arrows
            canvas.steps += [.move(x: x(0), y: 0), .line(x: x(width), y: middle), .line(x: x(0), y: height), .fillPath]
        case 0xE0B1, 0xE0B3:  // Thin chevrons, whose arms run on past the cell's corners like the diagonals
            let reach = Double(light) / (width * width + middle * middle).squareRoot()
            canvas.steps += [.move(x: x(-width * reach), y: -middle * reach), .line(x: x(width), y: middle),
                             .line(x: x(-width * reach), y: height + middle * reach), .stroke]
        case 0xE0B4...0xE0B7:  // Half circles, solid or thin, squeezed to the cell
            let solid = code == 0xE0B4 || code == 0xE0B6
            // A thin arc keeps its stroke inside the cell, and two cubic curves that leave along their tangents by
            // this share of each radius trace the two quarters of an ellipse to within 0.03% of it.
            let inset = solid ? 0 : Double(light) / 2, across = width - inset, down = middle - inset
            let pull = 4 * (2.squareRoot() - 1) / 3
            canvas.steps += [
                .move(x: x(0), y: inset),
                .curve(x1: x(pull * across), y1: inset, x2: x(across), y2: middle - pull * down,
                       x: x(across), y: middle),
                .curve(x1: x(across), y1: middle + pull * down, x2: x(pull * across), y2: height - inset,
                       x: x(0), y: height - inset),
                solid ? .fillPath : .stroke,
            ]
        case 0xE0B8, 0xE0BA:  // Lower triangles
            canvas.steps += [.move(x: x(0), y: 0), .line(x: x(width), y: height), .line(x: x(0), y: height), .fillPath]
        case 0xE0BC, 0xE0BE:  // Upper triangles
            canvas.steps += [.move(x: x(0), y: 0), .line(x: x(width), y: 0), .line(x: x(0), y: height), .fillPath]
        default:  // Slashes, which are the diagonals ╲ and ╱
            diagonals(code == 0xE0B9 || code == 0xE0BF ? 0x2572 : 0x2571, on: &canvas)
        }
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
        case 0x2591...0x2593: canvas.fill(x: 0..<width, y: 0..<height, alpha: Double(code - 0x2590) / 4)  // ░▒▓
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

    /// Each dot's column and row, from bit 0 of a braille pattern to bit 7. Dots 1 to 6 run down the left column and
    /// then the right, and dots 7 and 8 sit below them.
    private static let dots = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (0, 3), (1, 3)]

    /// Braille's dots on a 2 × 4 grid, which programs plot graphs with. Each dot is a whole-pixel square half as tall
    /// as its quarter of the row, centered in that quarter and in its half of the cell, so the dots keep one spacing
    /// from cell to cell and row to row. In a cell too narrow for that, the two columns still don't touch.
    private func braille(_ code: Int, on canvas: inout Canvas) {
        let size = max(1, min(Int((Double(canvas.height) / 8).rounded()), canvas.width / 2 - 1))
        // Where the dot in the `index`th of `count` equal parts of `length` pixels starts.
        func start(_ index: Int, of count: Int, in length: Int) -> Int {
            Int((Double(length * (2 * index + 1)) / Double(2 * count) - Double(size) / 2).rounded())
        }
        for (bit, (column, row)) in Self.dots.enumerated() where code & (1 << bit) != 0 {
            let x = start(column, of: 2, in: canvas.width), y = start(row, of: 4, in: canvas.height)
            canvas.fill(x: x..<(x + size), y: y..<(y + size))
        }
    }

    /// A cell's pixels with y running down. While `transposed`, a fill along and across swaps x and y, so one
    /// set of rules draws both horizontal and vertical arms.
    private struct Canvas {
        let width: Int
        let height: Int
        var transposed = false
        var steps: [Step] = []

        init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        var length: Int { transposed ? height : width }
        var depth: Int { transposed ? width : height }

        mutating func fill(along: Range<Int>, across: Range<Int>) {
            transposed ? fill(x: across, y: along) : fill(x: along, y: across)
        }

        mutating func fill(x: Range<Int>, y: Range<Int>, alpha: Double = 1) {
            guard !x.isEmpty, !y.isEmpty else { return }
            steps.append(.fill(x: x, y: y, alpha: alpha))
        }
    }
}
