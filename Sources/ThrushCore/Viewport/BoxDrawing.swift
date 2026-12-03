/// Box-drawing characters, the lines of U+2500–257F and the block elements of U+2580–259F, and the braille patterns of
/// U+2800–28FF, drawn from the cell's own pixels rather than the font. A font draws them inside its own line height and
/// advance, so in a taller row or at a fractional advance its bars, bands, boxes and graphs break at every cell. Each
/// one here fills its cell exactly, so it meets its neighbors on every side, and every line sits at the same thickness
/// and center in every cell.
///
/// Each character becomes shapes in the cell's pixels, with y running down from its top, and a renderer rasterizes
/// them into its atlas in white, in order.
package struct BoxDrawing {
    /// A light line's width in whole pixels, from the font's own vertical line. A heavy line is twice it, and a
    /// double line is two light lines a light line apart.
    package let light: Int

    package init(light: Int) {
        self.light = light
    }

    package enum Shape: Equatable {
        /// Whole pixels, filled at an opacity.
        case fill(x: Range<Int>, y: Range<Int>, alpha: Double)
        /// A path stroked a light line wide with flat ends. It strokes in one go, so where its lines cross is
        /// covered once.
        case stroke([Step])
    }

    /// One step of a path, as a 2D canvas or Core Graphics takes it.
    package enum Step: Equatable {
        case move(x: Double, y: Double)
        case line(x: Double, y: Double)
        /// A line toward `(x1, y1)` that rounds through a circle of `radius` into the line from there toward
        /// `(x2, y2)`, like a canvas's `arcTo`.
        case arc(x1: Double, y1: Double, x2: Double, y2: Double, radius: Double)
    }

    /// Whether `scalar` is a character drawn here. Nearly every character a row holds lies below both ranges, so
    /// one comparison settles it.
    package static func draws(_ scalar: UInt32) -> Bool {
        scalar >= 0x2500 && (scalar <= 0x259F || (0x2800...0x28FF).contains(scalar))
    }

    /// The shapes that draw `character` in a cell `width` × `height` pixels.
    package func shapes(_ character: Unicode.Scalar, width: Int, height: Int) -> [Shape] {
        let code = Int(character.value)
        var canvas = Canvas(width: width, height: height)
        switch code {
        case 0x2800...0x28FF: braille(code, on: &canvas)
        case 0x2580...0x259F: block(code, on: &canvas)
        case 0x2504...0x250B, 0x254C...0x254F: dashes(code, on: &canvas)
        case 0x256D...0x2570: arc(Self.arms(code), on: &canvas)
        case 0x2571...0x2573: diagonals(code, on: &canvas)
        default: lines(Self.arms(code), on: &canvas)
        }
        return canvas.shapes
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
        let weights = table[code - 0x2500].unicodeScalars.map { letter -> Weight in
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
    private func arc(_ arms: Arms, on canvas: inout Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height), stroke = Double(light)
        let x = Double(band(.light, across: canvas.width).lowerBound) + stroke / 2
        let y = Double(band(.light, across: canvas.height).lowerBound) + stroke / 2
        let radius = min(x, width - x, y, height - y)
        let end = (x: x, y: arms.down == .none ? 0 : height)
        canvas.shapes.append(.stroke([.move(x: arms.right == .none ? 0 : width, y: y),
                                      .arc(x1: x, y1: y, x2: end.x, y2: end.y, radius: radius),
                                      .line(x: end.x, y: end.y)]))
    }

    /// Lines from corner to corner. Each runs on past the cell so its full width reaches the corner, where it meets
    /// the next cell's line.
    private func diagonals(_ code: Int, on canvas: inout Canvas) {
        let width = Double(canvas.width), height = Double(canvas.height)
        let reach = Double(light) / (width * width + height * height).squareRoot()
        var path: [Step] = []
        if code != 0x2572 {  // ╱
            path += [.move(x: width * (1 + reach), y: -height * reach), .line(x: -width * reach, y: height * (1 + reach))]
        }
        if code != 0x2571 {  // ╲
            path += [.move(x: -width * reach, y: -height * reach), .line(x: width * (1 + reach), y: height * (1 + reach))]
        }
        canvas.shapes.append(.stroke(path))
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
        var shapes: [Shape] = []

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
            shapes.append(.fill(x: x, y: y, alpha: alpha))
        }
    }
}
