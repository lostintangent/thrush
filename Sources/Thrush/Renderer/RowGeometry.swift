import Metal
import ThrushCore

/// One of the core's quads as the shader reads it, with its glyph's place in the atlas. Its layout matches `Quad`
/// in the shader source in ShaderPipeline.swift field for field, so the GPU reads these bytes directly.
struct Quad {
    var rect: SIMD4<Float>
    var uv: SIMD2<Float>
    var paint: SIMD4<UInt32>
}

extension Material {
    /// A color glyph, such as an emoji, which the shader draws as the atlas holds it. The renderer gives a glyph
    /// this material when its tile is in color, and every other material keeps the core's number.
    static let color: UInt32 = 4
}

/// A row's quads in the shader's layout, and its draws: one for each run of quads whose glyphs share an atlas page,
/// and one for each run of an image's quads.
struct RowGeometry {
    struct Batch {
        /// The page its glyphs read, or nil when it has none and any page will do.
        var texture: (any MTLTexture)?
        /// The image its quads draw, whose texture the renderer finds as it draws, since a decode can finish or an
        /// image change while the row stays.
        var image: UInt32?
        let first: Int
        var count: Int
    }
    private(set) var quads: [Quad] = []
    private(set) var batches: [Batch] = []
    private(set) var buffer: (any MTLBuffer)?

    /// A glyph's quad samples its tile, one tile pixel for each device pixel, and an image's reads its box from where
    /// the quad sits in it. A curl or dots reads each pixel's offset from the grid's left edge and from its band's
    /// center.
    init(_ quads: [ThrushCore.Quad], tiles: [GlyphTile], metrics: GridMetrics) {
        self.quads.reserveCapacity(quads.count)
        for quad in quads {
            var uv = SIMD2<Float>.zero
            var material = quad.material
            var texture: (any MTLTexture)?
            var image: UInt32?
            switch quad.material {
            case Material.glyph:
                let tile = tiles[Int(quad.glyph)]
                uv = tile.origin
                if tile.isColor { material = Material.color }
                texture = tile.texture
            case Material.image:
                uv = SIMD2(Float(quad.paint & 0xffff), Float(quad.paint >> 16))
                image = quad.glyph
            case Material.curl, Material.dots:
                uv = SIMD2(quad.x - metrics.x(0), -quad.height / 2)
            default:
                break
            }
            // A solid rectangle or pattern reads no page, so a draw ends only at a glyph on another page or where an
            // image's quads start or end.
            if let last = batches.last, last.image == image,
               texture == nil || last.texture == nil || last.texture === texture {
                batches[batches.count - 1].count += 1
                batches[batches.count - 1].texture = last.texture ?? texture
            } else {
                batches.append(Batch(texture: texture, image: image, first: self.quads.count, count: 1))
            }
            self.quads.append(Quad(rect: SIMD4(quad.x, quad.y, quad.width, quad.height), uv: uv,
                                   paint: SIMD4(quad.paint, material, quad.effects, 0)))
        }
    }

    /// Copies the quads into a buffer of their own, for a row that draws again in later frames.
    mutating func upload(to device: any MTLDevice) throws {
        guard let buffer = quads.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else { throw RendererFailure.allocation }
        self.buffer = buffer
        quads = []
    }
}
