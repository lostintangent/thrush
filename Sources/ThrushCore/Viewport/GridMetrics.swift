/// Where the grid's columns, rows and the lines drawn with text fall in a canvas's device pixels. A renderer
/// measures its font in points, and these rules turn the numbers into whole-pixel edges, so every renderer
/// lays the grid out the same way.
package struct GridMetrics: Equatable {
    package let scale: Double
    package let pointSize: Double
    package let advancePixels: Double
    package let baselinePixels: Int
    package let rowHeightPixels: Int
    package let decorations: Decorations
    /// A light box-drawing line's width in whole pixels.
    package let boxStrokePixels: Int
    private let paddingTop: Int
    private let paddingRight: Double
    private let paddingBottom: Int
    private let paddingLeft: Double

    /// The numbers are in points: the padding at the top, right, bottom and left, as CSS orders them, then the
    /// font's, which are a digit's advance, the ascent, the x-height and the top of `l`.
    /// The underline's position below the baseline and its thickness are optional, because a browser can't
    /// measure them. So is the width of the font's own `│`, which box-drawing lines take, and without it they
    /// take the underline's thickness. Each row is `lineHeight` times the point size tall.
    package init(scale: Double, pointSize size: Double, lineHeight: Double,
                 padding: (top: Double, right: Double, bottom: Double, left: Double), advance: Double, ascent: Double,
                 xHeight: Double, ascender: Double,
                 underline: (position: Double, thickness: Double)? = nil, boxStroke: Double? = nil) {
        precondition(scale.isFinite && scale > 0)
        precondition(size.isFinite && size > 0)
        self.scale = scale
        pointSize = size
        advancePixels = advance * scale
        rowHeightPixels = max(1, Int((size * lineHeight * scale).rounded()))
        baselinePixels = Int((ascent.rounded(.up) * scale).rounded())
        // Without measured numbers, the underline takes the system monospaced font's, in ems.
        let underline = underline ?? (position: size * -25 / 256, thickness: size * 25 / 512)
        decorations = Decorations(underline: underline, xHeight: xHeight, ascender: ascender, scale: scale,
                                  baseline: Double(baselinePixels), row: Double(rowHeightPixels))
        boxStrokePixels = max(1, Int(((boxStroke ?? underline.thickness) * scale).rounded()))
        paddingTop = Int((padding.top * scale).rounded())
        paddingRight = (padding.right * scale).rounded()
        paddingBottom = Int((padding.bottom * scale).rounded())
        paddingLeft = (padding.left * scale).rounded()
    }

    /// Lines drawn with text, in whole pixels from the row's top. Underlines take the font's own position
    /// and thickness. A double underline's two thinner lines bound a band below the underline's top, and a
    /// curly one waves across that same band, so every underline stays inside its row.
    package struct Decorations: Equatable {
        package let thickness: Float
        package let underline: Float
        package let band: Float
        package let doubleThickness: Float
        package let strikethrough: Float
        package let overline: Float

        init(underline font: (position: Double, thickness: Double), xHeight: Double, ascender: Double,
             scale: Double, baseline: Double, row: Double) {
            let fontThickness = font.thickness * scale
            let thickness = max(1, fontThickness.rounded(.up))
            let thin = max(1, (thickness / 2).rounded())
            let band = max(2 * thin + 1, (thickness + 2 * fontThickness).rounded())
            let center = baseline - font.position * scale
            self.thickness = Float(thickness)
            underline = Float(min((center - thickness / 2).rounded(), row - band))
            self.band = Float(band)
            doubleThickness = Float(thin)
            strikethrough = Float((baseline - xHeight * scale / 2 - thickness / 2).rounded())
            // An overline clears the ascenders by the underline's own gap below the baseline, so it reads
            // with its own row rather than as an underline of the row above.
            let top = ascender * scale
            let gap = Double(underline) - baseline
            overline = Float(max(0, (baseline - top - gap - thickness).rounded()))
        }

        /// How far a curly underline's center swings above and below the middle of its band.
        package var curl: Float { (band - thickness) / 2 }
    }

    package func x(_ column: Int) -> Float {
        Float(paddingLeft + (Double(column) * advancePixels).rounded())
    }

    package func y(_ row: Int) -> Float {
        Float(paddingTop) + Float(row * rowHeightPixels)
    }

    /// Where the command bar and a failed command's dot sit in the leading padding, in whole pixels. The dot is 5
    /// points across, halfway across the padding rounded down, and halfway down a row the same way. The bar is 3 points
    /// wide, a point right of the dot's left edge, so the two share a middle at 1x, 2x and 3x, and it stops 2 points
    /// inside a row's top and bottom. It's nil where the padding is narrower than the dot and a point on each side.
    package var commandBar: (x: Float, width: Float, inset: Float, dot: (x: Float, y: Float, size: Float))? {
        let size = max(1, (5 * scale).rounded()), point = max(1, scale.rounded())
        guard size + 2 * point <= paddingLeft else { return nil }
        let x = ((paddingLeft - size) / 2).rounded(.down), y = ((Double(rowHeightPixels) - size) / 2).rounded(.down)
        return (Float(x + point), Float(max(1, (3 * scale).rounded())), Float((2 * scale).rounded()),
                (Float(x), Float(y), Float(size)))
    }

    /// The pixel rows between the top and bottom padding of a canvas `height` pixels tall. Rows clip
    /// here, so the padding looks the same wherever the rows sit.
    package func clip(height: Int) -> Range<Int> {
        paddingTop..<max(paddingTop, height - paddingBottom)
    }

    /// The rows that cross the clip while each sits `part` pixels above its place, including one partly
    /// in the strip under the last whole one.
    package func rows(part: Int, height: Int) -> Range<Int> {
        let clip = clip(height: height).count
        guard clip > 0 else { return 0..<0 }
        let first = max(0, part / rowHeightPixels)
        let last = (clip + part + rowHeightPixels - 1) / rowHeightPixels
        return first..<max(first, last)
    }

    /// The grid that fits a canvas `width` by `height` pixels above the `inset` that covers its bottom. Its columns
    /// are those whose right edge, snapped as ``x(_:)`` snaps it, falls inside the canvas.
    package func size(width: Int, height: Int, inset: Int = 0) -> Terminal.Size {
        // Rounding moves an edge by at most half a pixel, so at most one more column than the unsnapped ones fits.
        var columns = Int(max(0, Double(width) - paddingLeft - paddingRight) / advancePixels)
        if Double(x(columns + 1)) <= Double(width) - paddingRight { columns += 1 }
        return Terminal.Size(columns: max(2, columns), rows: rows(fitting: height - inset))
    }

    /// The whole rows that fit a canvas `height` pixels tall less its padding.
    package func rows(fitting height: Int) -> Int {
        max(1, (height - paddingTop - paddingBottom) / rowHeightPixels)
    }

    /// The smallest canvas, in pixels, where `size` is the grid that fits.
    package func canvas(for size: Terminal.Size) -> (width: Int, height: Int) {
        (Int(x(size.columns)) + Int(paddingRight), Int(y(size.rows)) + paddingBottom)
    }

    /// A cell's size in whole pixels, which the terminal reports to a program that asks.
    package var cellPixels: (width: Int, height: Int) { (max(1, Int(advancePixels.rounded())), rowHeightPixels) }
}
