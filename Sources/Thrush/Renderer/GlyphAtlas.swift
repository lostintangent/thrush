import CoreGraphics
import CoreText
import Foundation
import Metal
import ThrushCore

struct GlyphTile {
    let texture: any MTLTexture
    let uv: SIMD4<Float>          // Normalized top-left origin and extent.
    let pixelSize: SIMD2<Float>
    let isColor: Bool
}

enum GlyphAtlasError: Error {
    case invalidDimensions, allocationFailed
}

/// One append-only 4 MiB page under the default configuration. A rollover starts an
/// empty page. Previously issued tiles stay valid for the passes referencing them.
/// The renderer uses pageGeneration to trim row caches that reference retired pages.
/// Every view on a device that draws with the same font and scale shares one atlas.
final class GlyphAtlas {
    private struct Upload {
        let texture: any MTLTexture
        let origin: MTLOrigin
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    private let device: any MTLDevice
    let metrics: GridMetrics
    private let fonts: [CTFont]
    private let dimension: Int
    private var page: any MTLTexture
    private var nextX = 0
    private var nextY = 0
    private var shelfHeight = 0
    private var entries: [GlyphKey: GlyphTile] = [:]
    private let boxDrawing: BoxDrawing
    private var uploads: [Upload] = []
    private(set) var pageGeneration: UInt64 = 0
    private(set) var uploadCount = 0
    /// How much smoothing thickens text in 16 grays from black to white, as a share of how much it thickens white.
    /// The shader looks up its ink's luminance here to mix a text tile's coverages.
    let smoothing: [Float]
    var residentGlyphCount: Int { entries.count }
    var residentBytes: Int { dimension * dimension * 4 }

    init(device: any MTLDevice, metrics: GridMetrics, dimension: Int = 1024) throws {
        guard dimension > 0, dimension <= 16384 else { throw GlyphAtlasError.invalidDimensions }
        self.dimension = dimension
        self.device = device
        self.metrics = metrics
        let font = metrics.font
        boxDrawing = BoxDrawing(light: metrics.boxStrokePixels)
        self.page = try Self.makePage(device: device, dimension: dimension)
        // Attributed strings may include combining marks in a different fallback face.
        // Shape with the Core Text cascade for each variant.
        fonts = [[], [.traitBold], [.traitItalic], [.traitBold, .traitItalic]].map { traits in
            CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
        }
        #if os(macOS)
        // The digits in each gray, each in a bitmap a row tall.
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "0123456789", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]))
        let width = Int((CTLineGetTypographicBounds(line, nil, nil, nil) * metrics.scale).rounded(.up))
        let inks = try (0...15).map { step in
            let white = CGFloat(step) / 15
            let pixels = try Self.bitmap(width: width, height: metrics.rowHeightPixels) { context in
                context.setFillColor(red: white, green: white, blue: white, alpha: 1)
                context.scaleBy(x: metrics.scale, y: metrics.scale)
                context.textPosition = CGPoint(x: 0, y: CGFloat(metrics.rowHeightPixels - metrics.baselinePixels) / metrics.scale)
                CTLineDraw(line, context)
            }
            return Float(stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) })
        }
        let white = inks[15] - inks[0]
        smoothing = inks.map { white > 0 ? ($0 - inks[0]) / white : 0 }
        #else
        smoothing = Array(repeating: 0, count: 16)
        #endif
    }

    /// The atlas the renderers on `device` share for `metrics`. It lives while a renderer holds it.
    @MainActor static func shared(on device: any MTLDevice, for metrics: GridMetrics) throws -> GlyphAtlas {
        inUse.removeAll { $0() == nil }
        if let atlas = inUse.lazy.compactMap({ $0() }).first(where: {
            $0.device.registryID == device.registryID && $0.metrics == metrics
        }) { return atlas }
        let atlas = try GlyphAtlas(device: device, metrics: metrics)
        inUse.append { [weak atlas] in atlas }
        return atlas
    }

    /// Each atlas a renderer holds, held weakly, so the last renderer to let go of one frees it.
    @MainActor private static var inUse: [() -> GlyphAtlas?] = []

    private static func makePage(device: any MTLDevice, dimension: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: dimension, height: dimension, mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GlyphAtlasError.allocationFailed
        }
        texture.label = "Thrush glyph atlas"
        return texture
    }

    /// A key's tile, its width as the key gives it and a row tall. A box-drawing character fills its cell exactly.
    func glyph(for key: GlyphKey) throws -> GlyphTile {
        if let tile = entries[key] { return tile }
        let width = key.width(in: metrics)
        let height = metrics.rowHeightPixels
        let tile: GlyphTile
        switch key {
        case .text(let text, let columns, _, let bold, let italic):
            guard (1...2).contains(columns) else { throw GlyphAtlasError.invalidDimensions }
            guard width <= dimension, height <= dimension else { throw GlyphAtlasError.invalidDimensions }
            let bitmap = try rasterize(text, bold: bold, italic: italic, width: GlyphKey.width(of: columns, in: metrics),
                                       room: width, height: height)
            tile = try place(bitmap.pixels, width: width, height: height, isColor: bitmap.isColor)
        case .box(let character, _):
            guard (1...dimension).contains(width), height <= dimension else { throw GlyphAtlasError.invalidDimensions }
            let shapes = boxDrawing.shapes(character, width: width, height: height)
            let pixels = try Self.bitmap(width: width, height: height) { context in
                draw(shapes, in: context, height: height)
            }
            tile = try place(pixels, width: width, height: height, isColor: false)
        }
        entries[key] = tile
        return tile
    }

    /// Shelve a tile on the current page, or on a new page when this one is full, and queue its upload.
    private func place(_ pixels: [UInt8], width: Int, height: Int, isColor: Bool) throws -> GlyphTile {
        if nextX + width > dimension {
            nextX = 0
            nextY += shelfHeight
            shelfHeight = 0
        }
        if nextY + height > dimension {
            page = try Self.makePage(device: device, dimension: dimension)
            pageGeneration &+= 1
            entries.removeAll(keepingCapacity: true)
            nextX = 0
            nextY = 0
            shelfHeight = 0
        }

        let origin = MTLOrigin(x: nextX, y: nextY, z: 0)
        uploads.append(Upload(texture: page, origin: origin, width: width, height: height, pixels: pixels))
        let uv = SIMD4(Float(nextX), Float(nextY), Float(width), Float(height)) / Float(dimension)
        let tile = GlyphTile(texture: page, uv: uv, pixelSize: SIMD2(Float(width), Float(height)), isColor: isColor)
        nextX += width
        shelfHeight = max(shelfHeight, height)
        uploadCount += 1
        return tile
    }

    /// Encode before the render encoder, on the queue every view on the device draws through, so a tile one view
    /// uploads is on its page before another view's frame reads it. The blit and draw share one command buffer,
    /// including uploads to overflow pages.
    func encodeUploads(into commandBuffer: any MTLCommandBuffer) throws {
        guard !uploads.isEmpty else { return }
        // A 256-byte pitch supports both discrete Mac GPUs and Apple GPUs.
        let lengths = uploads.map { (($0.width * 4 + 255) / 256 * 256) * $0.height }
        guard let staging = device.makeBuffer(length: lengths.reduce(0, +), options: .storageModeShared),
              let blit = commandBuffer.makeBlitCommandEncoder() else { throw GlyphAtlasError.allocationFailed }
        staging.label = "Thrush glyph upload"
        blit.label = "Upload shaped glyphs"
        var offset = 0
        for (upload, length) in zip(uploads, lengths) {
            let pitch = length / upload.height
            upload.pixels.withUnsafeBytes { bytes in
                for row in 0..<upload.height {
                    staging.contents().advanced(by: offset + row * pitch).copyMemory(
                        from: bytes.baseAddress!.advanced(by: row * upload.width * 4),
                        byteCount: upload.width * 4
                    )
                }
            }
            blit.copy(from: staging, sourceOffset: offset,
                      sourceBytesPerRow: pitch, sourceBytesPerImage: length,
                      sourceSize: MTLSize(width: upload.width, height: upload.height, depth: 1),
                      to: upload.texture, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: upload.origin)
            offset += length
        }
        blit.endEncoding()
        uploads.removeAll(keepingCapacity: true)
    }

    /// Draws text on the baseline of a tile `room` pixels wide, centered in the first `width`, which its columns
    /// take. A glyph wider than its columns keeps its size while its ink fits the tile, as near their middle as the
    /// tile allows, and otherwise shrinks about the row's middle until its ink fits.
    private func rasterize(_ text: String, bold: Bool, italic: Bool, width: Int, room: Int,
                           height: Int) throws -> (pixels: [UInt8], isColor: Bool) {
        let font = fonts[(bold ? 1 : 0) + (italic ? 2 : 0)]
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        let isColor = runs.contains { run in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = attributes[kCTFontAttributeName] as! CTFont
            return CTFontGetSymbolicTraits(runFont).contains(.traitColorGlyphs)
        }
        func draw(in context: CGContext, white: CGFloat) {
            context.setFillColor(red: white, green: white, blue: white, alpha: 1)
            context.textMatrix = .identity
            context.scaleBy(x: metrics.scale, y: metrics.scale)
            let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
            let available = CGFloat(width) / metrics.scale
            var origin = max(0, (available - advance) / 2)
            if advance > available {
                let ink = CTLineGetImageBounds(line, context), room = CGFloat(room) / metrics.scale
                if ink.width > room {
                    let scale = room / ink.width, middle = CGFloat(height) / metrics.scale / 2
                    context.translateBy(x: 0, y: middle * (1 - scale))
                    context.scaleBy(x: scale, y: scale)
                }
                origin = max(0, (available - ink.width) / 2) - ink.minX
            }
            context.textPosition = CGPoint(x: origin, y: CGFloat(height - metrics.baselinePixels) / metrics.scale)
            CTLineDraw(line, context)
        }
        var pixels = try Self.bitmap(width: room, height: height) { draw(in: $0, white: 1) }
        #if os(macOS)
        // The Mac smooths text as it draws its own, which thickens light ink more than dark. So a text tile keeps
        // what light ink covers in alpha and what dark ink covers in green, and the shader mixes the two by
        // `smoothing`. The iPhone never smooths text, so there the two are the same.
        if !isColor {
            let dark = try Self.bitmap(width: room, height: height) { draw(in: $0, white: 0) }
            for index in stride(from: 1, to: pixels.count, by: 4) { pixels[index] = dark[index + 2] }
        }
        #endif
        return (pixels, isColor)
    }

    /// Box-drawing shapes in white, with y running down from the cell's top.
    private func draw(_ shapes: [BoxDrawing.Shape], in context: CGContext, height: Int) {
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
        for shape in shapes {
            switch shape {
            case .fill(let x, let y, let alpha):
                context.setAlpha(alpha)
                context.fill(CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count))
                context.setAlpha(1)
            case .stroke(let steps):
                let path = CGMutablePath()
                for step in steps {
                    switch step {
                    case .move(let x, let y): path.move(to: CGPoint(x: x, y: y))
                    case .line(let x, let y): path.addLine(to: CGPoint(x: x, y: y))
                    case .arc(let x1, let y1, let x2, let y2, let radius):
                        path.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x2, y: y2), radius: radius)
                    }
                }
                context.addPath(path)
                context.setLineWidth(CGFloat(boxDrawing.light))
                context.setLineCap(.butt)
                context.strokePath()
            }
        }
    }

    /// Premultiplied RGBA pixels from a cleared, antialiased context, top row first.
    private static func bitmap(width: Int, height: Int, draw: (CGContext) -> Void) throws -> [UInt8] {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colorSpace, bitmapInfo: format) else {
                throw GlyphAtlasError.allocationFailed
            }
            context.setShouldAntialias(true)
            draw(context)
        }
        return pixels
    }
}
