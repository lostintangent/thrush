extension Viewport {
    /// What a renderer draws for one frame of the viewport, which the view asks for as the terminal changes, the
    /// reader acts or time moves an animation or a blink. Rows come as ids, with their quads the first time a frame
    /// lists them, so a renderer keeps one buffer for each id and drops the ones a frame no longer lists.
    package struct Frame {
        package struct Row {
            package let id: UInt32
            /// Where the row's top sits on the canvas, in pixels.
            package let top: Float
            /// The row's quads, from its top, when no earlier frame listed its id.
            package let quads: [Quad]?
        }

        /// Quads that draw for a moment over the rows and under the cursor, such as a copy's glow or find's pop.
        /// They draw from `top` at `opacity`, grown by `scale` about `center` on the canvas, within the pixel rows of
        /// `clip`. A pop's clip reaches past the frame's into the padding by as far as it grows.
        package struct Overlay {
            package var top: Float
            package var quads: [Quad]
            package var clip: Range<Int>
            package var opacity: Float = 1
            package var scale: Float = 1
            package var center = SIMD2<Float>()
        }

        /// An image the terminal keeps, which draws wherever its placeholders show in its box at `x`, `y`, `width`
        /// and `height`, in whole pixels from the box's top left: fitted to the box with its aspect kept, and
        /// centered.
        package struct Image {
            package let id: UInt32
            /// A hash of its PNG's bytes, which changes when the program sends its id a different picture.
            package let version: UInt64
            package let x: Int, y: Int, width: Int, height: Int
            /// The size its texture decodes at: the size it draws, or the PNG's own where that's smaller, so the
            /// textures a renderer keeps fit in the terminal's limit on decoded pixels.
            package let textureWidth: Int, textureHeight: Int
            /// Whether it's the alternate buffer's. A renderer draws the texture of the picture an image replaces
            /// until the new one decodes only when both are the same buffer's, since the other buffer's image with
            /// its id is a different picture.
            package let alternate: Bool
            /// Its PNG, when the frame before didn't list its id with this version and texture size.
            package let png: [UInt8]?

            package init(id: UInt32, version: UInt64, x: Int, y: Int, width: Int, height: Int, textureWidth: Int,
                         textureHeight: Int, alternate: Bool = false, png: [UInt8]?) {
                self.id = id
                self.version = version
                self.x = x
                self.y = y
                self.width = width
                self.height = height
                self.textureWidth = textureWidth
                self.textureHeight = textureHeight
                self.alternate = alternate
                self.png = png
            }
        }

        /// The rows that draw anything, top to bottom.
        package var rows: [Row] = []
        /// The cursor's quads and its row's top, while it shows. They draw on their own, so a moving or blinking
        /// cursor builds no row.
        package var cursor: (top: Float, quads: [Quad])?
        /// The overlays an animation draws, which are new quads in every frame.
        package var overlays: [Overlay] = []
        /// Every image the terminal keeps, shown or not, so a renderer decodes each as it arrives, keeps its texture
        /// while it scrolls away or something covers it, and drops the ones a frame no longer lists.
        package var images: [Image] = []
        /// The color table, when it changed since the last frame: 256 indexed colors, then the theme's colors as
        /// `Paint` numbers them.
        package var colors: [Terminal.RGB]?
        /// The glyph numbers this frame gives keys for the first time, which a renderer rasterizes before it draws.
        /// When the numbers start over, they start at 0, and a renderer drops the tiles it kept from there on.
        package var glyphs: Range<UInt32>
        /// The pixel rows the frame shows, which keeps the padding the same at every scroll position.
        package var clip: Range<Int>
        /// Whether any row shows blinking ink.
        package var blinks = false
        /// The opacity blinking ink takes, from 1 while it shows to 0 while it's hidden.
        package var blinkOpacity: Float = 1
        /// When the picture next changes on its own, at the next fade of blinking text or switch of the cursor's
        /// blink, on the clock the frame's time came from. A time no later than the frame's own means it changes at
        /// every refresh, as during a fade. It's nil when nothing blinks.
        package var nextFrame: Double?
        /// How many rows this frame built rather than took from earlier ones.
        package var rowsBuilt = 0
        /// Whether something moves until the next frame, as find's pop does. Motion looks smooth only at the
        /// display's own rate, where a fade looks smooth at 60 frames a second.
        package var moves = false
    }
}

/// One rectangle a renderer draws, in device pixels from its row's top.
///
/// The WebAssembly view hands a frame's quads to WebGL as they lie in memory, so its 8 fields keep this order in
/// 32 bytes.
package struct Quad: Equatable {
    package var x: Float
    package var y: Float
    package var width: Float
    package var height: Float
    /// A color token: an index into the color table, or `0x80rrggbb` for a direct color. An image's quad holds its
    /// place in the box instead.
    package var paint: UInt32
    package var material: UInt32
    /// The `Effect` bits that lower the ink's opacity.
    package var effects: UInt32 = 0
    /// For a glyph, the number the frame gave its key, and for an image, its id.
    package var glyph: UInt32 = 0
}

/// What a quad draws.
package enum Material {
    /// Its rectangle, filled with its paint.
    package static let solid: UInt32 = 0
    /// Its glyph's tile in the atlas: a mask colored with its paint, or a color glyph as it is.
    package static let glyph: UInt32 = 1
    /// A curly underline, waving one period across each column from the grid's left edge.
    package static let curl: UInt32 = 2
    /// A dotted underline, in square dots a stroke wide and a stroke apart.
    package static let dots: UInt32 = 3
    /// Its rectangle with round ends as wide as it is, such as the command bar. A renderer draws a color glyph as 4.
    package static let capsule: UInt32 = 5
    /// Its part of an image, whose id is in `glyph`. Its `paint` is where the quad sits in the image's box, in whole
    /// pixels from the box's top left, the rows' part in the high 16 bits.
    package static let image: UInt32 = 6
}

/// Bits in a quad's effects. Each lowers the ink's opacity.
package enum Effect {
    /// Faint text, at 70%.
    package static let dim: UInt32 = 1
    /// The quad takes the frame's blink opacity, so blinking text fades without building its row again.
    package static let blink: UInt32 = 2
    /// A link's resting mark, at half the strength of the text it marks.
    static let linkMark: UInt32 = 4
    /// The wash a pressed link lays over its cells, at 16%.
    package static let press: UInt32 = 8
}
