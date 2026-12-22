import CoreGraphics
import CoreText
import Foundation
import Metal
import ThrushCore

/// A glyph's place on the atlas's page, in the layout of `Tile` in the shader source in ShaderPipeline.swift.
struct GlyphTile {
    /// The tile's top left, in pixels.
    let origin: SIMD2<UInt16>
    /// 1 for text, and 2 for a glyph that keeps its own colors.
    let kind: UInt16
}

/// One page of glyph tiles, 4 MiB at first, that every view on a device draws from in the same font and scale. When it
/// fills, the atlas starts over on an empty page, and each view builds its rows again before it next draws. A frame
/// the GPU hasn't finished keeps the page it reads.
final class GlyphAtlas {
    private struct Upload {
        let origin: MTLOrigin
        let width: Int
        let pixels: [UInt8]
    }

    private let device: any MTLDevice
    let metrics: GridMetrics
    /// The family the atlas draws with, which `metrics` measured, or `nil` for the system's monospaced font.
    let fontFamily: String?
    private let fonts: [CTFont]
    /// The font for a private-use character the family lacks, where Nerd Fonts keeps its icons.
    private let symbols: CTFont?
    /// The page's width and height in pixels, and the ones it starts at.
    private(set) var dimension: Int
    private let smallest: Int
    private(set) var page: any MTLTexture
    private var nextX = 0
    private var nextY = 0
    private var entries: [GlyphKey: GlyphTile] = [:]
    private let boxDrawing: BoxDrawing
    private var uploads: [Upload] = []
    /// How many times the atlas has started over, which tells a renderer its tiles are gone.
    private(set) var generation = 0
    private(set) var uploadCount = 0
    /// How much smoothing thickens text at each of the five steps Core Text smooths in, as a share of how much it
    /// thickens white. The shader looks up its ink's step here to mix a text tile's coverages.
    let smoothing: [Float]

    init(device: any MTLDevice, metrics: GridMetrics, fontFamily: String? = nil, dimension: Int = 1024) throws {
        guard dimension > 0, dimension <= 16384 else { throw RendererFailure.invalidDimensions }
        (self.dimension, smallest) = (dimension, dimension)
        self.device = device
        self.metrics = metrics
        self.fontFamily = fontFamily
        boxDrawing = BoxDrawing(light: metrics.boxStrokePixels)
        self.page = try Self.makePage(device: device, dimension: dimension)
        // Attributed strings may include combining marks in a different fallback face.
        // Shape with the Core Text cascade for each variant.
        fonts = (0..<4).map {
            GridMetrics.font(family: fontFamily, size: metrics.pointSize, bold: $0 & 1 != 0, italic: $0 & 2 != 0)
        }
        symbols = GridMetrics.symbolsFont(size: metrics.pointSize)
        #if os(macOS)
        // The digits in the gray of each step, at a luminance of each quarter, a row apart from the top down.
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "0123456789", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): fonts[0],
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]))
        let width = Int((CTLineGetTypographicBounds(line, nil, nil, nil) * metrics.scale).rounded(.up))
        let height = metrics.rowHeightPixels, strip = width * height * 4
        let pixels = try Self.bitmap(width: width, height: 5 * height) { context in
            context.scaleBy(x: metrics.scale, y: metrics.scale)
            for step in 0..<5 {
                let white = pow(Double(step) / 4, 1 / 2.2)
                context.setFillColor(red: white, green: white, blue: white, alpha: 1)
                context.textPosition = CGPoint(x: 0, y: CGFloat((5 - step) * height - metrics.baselinePixels) / metrics.scale)
                CTLineDraw(line, context)
            }
        }
        let inks = (0..<5).map { step in
            Float(stride(from: step * strip + 3, to: (step + 1) * strip, by: 4).reduce(0) { $0 + Int(pixels[$1]) })
        }
        let white = inks[4] - inks[0]
        smoothing = inks.map { white > 0 ? ($0 - inks[0]) / white : 0 }
        #else
        smoothing = Array(repeating: 0, count: 5)
        #endif
    }

    /// The atlas the renderers on `device` share for `metrics` in `fontFamily`. It lives while a renderer holds it.
    @MainActor static func shared(on device: any MTLDevice, for metrics: GridMetrics,
                                  fontFamily: String? = nil) throws -> GlyphAtlas {
        inUse.removeAll { $0() == nil }
        if let atlas = inUse.lazy.compactMap({ $0() }).first(where: {
            $0.device.registryID == device.registryID && $0.metrics == metrics && $0.fontFamily == fontFamily
        }) { return atlas }
        let atlas = try GlyphAtlas(device: device, metrics: metrics, fontFamily: fontFamily)
        inUse.append { [weak atlas] in atlas }
        return atlas
    }

    /// The metrics an atlas in use measured for a font and scale, so a view that draws them needn't measure them
    /// again. A family installed since draws in its own metrics once no atlas uses the face it replaced.
    @MainActor static func metrics(scale: Double, fontFamily: String?, pointSize: Double) -> GridMetrics? {
        inUse.lazy.compactMap { $0() }.first {
            $0.metrics.scale == scale && $0.metrics.pointSize == pointSize && $0.fontFamily == fontFamily
        }?.metrics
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
            throw RendererFailure.allocation
        }
        texture.label = "Thrush glyph atlas"
        return texture
    }

    /// Whether the page holds no glyphs, as when it has just started over.
    var isEmpty: Bool { entries.isEmpty }

    /// Starts over on an empty page, twice the size when `growing` and otherwise the size it first had. A frame's
    /// glyphs take little more room than its cells do, so a page grows no further than the screen's own pixels need.
    func startOver(growing: Bool) throws {
        let size = growing ? dimension * 2 : smallest
        guard size <= 16384 else { throw RendererFailure.invalidDimensions }
        page = try Self.makePage(device: device, dimension: size)
        dimension = size
        entries.removeAll(keepingCapacity: true)
        uploads.removeAll()
        nextX = 0
        nextY = 0
        generation += 1
    }

    /// The tiles for `keys`, or nil, having drawn none, when the page can't hold them all and must start over.
    func tiles(for keys: [GlyphKey]) throws -> [GlyphTile]? {
        // Every new glyph finds its place before any draws, so a frame the page can't hold costs no drawing.
        var placed: [(key: GlyphKey, origin: MTLOrigin)] = []
        for key in keys where entries[key] == nil {
            let width = key.width(in: metrics)
            if nextX + width > dimension {
                nextX = 0
                nextY += metrics.rowHeightPixels
            }
            guard nextX + width <= dimension, nextY + metrics.rowHeightPixels <= dimension else { return nil }
            placed.append((key, MTLOrigin(x: nextX, y: nextY, z: 0)))
            nextX += width
        }
        for (key, origin) in placed { try draw(key, at: origin) }
        return keys.map { entries[$0]! }
    }

    /// Draws a key's tile, its width as the key gives it and a row tall, and queues its upload. A box-drawing character
    /// fills its cell exactly.
    private func draw(_ key: GlyphKey, at origin: MTLOrigin) throws {
        let width = key.width(in: metrics), pixels: [UInt8], isColor: Bool
        switch key {
        case .text(let text, let columns, _, let bold, let italic):
            (pixels, isColor) = try rasterize(text, bold: bold, italic: italic,
                                              width: GlyphKey.width(of: columns, in: metrics), room: width)
        case .box(let character, _):
            let steps = boxDrawing.steps(character, width: width, height: metrics.rowHeightPixels)
            pixels = try Self.bitmap(width: width, height: metrics.rowHeightPixels) { draw(steps, in: $0) }
            isColor = false
        }
        entries[key] = GlyphTile(origin: SIMD2(UInt16(origin.x), UInt16(origin.y)), kind: isColor ? 2 : 1)
        uploads.append(Upload(origin: origin, width: width, pixels: pixels))
        uploadCount += 1
    }

    /// Encode before the render encoder, on the queue every view on the device draws through, so a tile one view
    /// uploads is on the page before another view's frame reads it.
    func encodeUploads(into commandBuffer: any MTLCommandBuffer) throws {
        guard !uploads.isEmpty else { return }
        // A 256-byte pitch supports both discrete Mac GPUs and Apple GPUs.
        let height = metrics.rowHeightPixels, lengths = uploads.map { (($0.width * 4 + 255) / 256 * 256) * height }
        guard let staging = device.makeBuffer(length: lengths.reduce(0, +), options: .storageModeShared),
              let blit = commandBuffer.makeBlitCommandEncoder() else { throw RendererFailure.allocation }
        staging.label = "Thrush glyph upload"
        blit.label = "Upload shaped glyphs"
        var offset = 0
        for (upload, length) in zip(uploads, lengths) {
            let pitch = length / height
            upload.pixels.withUnsafeBytes { bytes in
                for row in 0..<height {
                    staging.contents().advanced(by: offset + row * pitch).copyMemory(
                        from: bytes.baseAddress!.advanced(by: row * upload.width * 4),
                        byteCount: upload.width * 4
                    )
                }
            }
            blit.copy(from: staging, sourceOffset: offset,
                      sourceBytesPerRow: pitch, sourceBytesPerImage: length,
                      sourceSize: MTLSize(width: upload.width, height: height, depth: 1),
                      to: page, destinationSlice: 0, destinationLevel: 0,
                      destinationOrigin: upload.origin)
            offset += length
        }
        blit.endEncoding()
        uploads.removeAll(keepingCapacity: true)
    }

    /// Draws text on the baseline of a tile `room` pixels wide, centered in the first `width`, which its columns
    /// take. A glyph wider than its columns keeps its size while its ink fits the tile, as near their middle as the
    /// tile allows, and otherwise shrinks about the row's middle until its ink fits.
    private func rasterize(_ text: String, bold: Bool, italic: Bool, width: Int,
                           room: Int) throws -> (pixels: [UInt8], isColor: Bool) {
        var font = fonts[(bold ? 1 : 0) + (italic ? 2 : 0)]
        let height = metrics.rowHeightPixels
        // Core Text falls back to no other font for most private-use characters, so an icon the family lacks takes
        // the symbols font.
        if let symbols, let first = text.unicodeScalars.first, first.properties.generalCategory == .privateUse {
            var units = Array(String(first).utf16), glyphs = [CGGlyph](repeating: 0, count: units.count)
            if !CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) { font = symbols }
        }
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

    /// A box-drawing character's steps in white, with y running down from the cell's top.
    private func draw(_ steps: [BoxDrawing.Step], in context: CGContext) {
        context.translateBy(x: 0, y: CGFloat(metrics.rowHeightPixels))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.setLineWidth(CGFloat(boxDrawing.light))
        for step in steps {
            switch step {
            case .fill(let x, let y, let alpha):
                context.setAlpha(alpha)
                context.fill(CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count))
                context.setAlpha(1)
            case .move(let x, let y): context.move(to: CGPoint(x: x, y: y))
            case .line(let x, let y): context.addLine(to: CGPoint(x: x, y: y))
            case .arc(let x1, let y1, let x2, let y2, let radius):
                context.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x2, y: y2), radius: radius)
            case .curve(let x1, let y1, let x2, let y2, let x, let y):
                context.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1),
                                 control2: CGPoint(x: x2, y: y2))
            case .stroke: context.strokePath()
            case .fillPath: context.fillPath()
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
                throw RendererFailure.allocation
            }
            context.setShouldAntialias(true)
            draw(context)
        }
        return pixels
    }
}
