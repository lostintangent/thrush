import Foundation
import ImageIO
import Metal
import ThrushCore

enum RendererFailure: Error {
    case allocation, invalidDimensions, missingEncoder, missingRenderTarget
}

@MainActor
final class MetalRenderer {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private var colorTable: (any MTLBuffer)?
    private var atlas: GlyphAtlas?
    /// The atlas tile for each glyph number the core has given.
    private var tiles: [GlyphTile] = []
    /// The atlas's page generation the renderer's tiles and rows were built on, since another view can start the
    /// atlas they share over.
    private var pageGeneration: UInt64 = 0
    /// The buffer for each row id the last frame listed.
    private var geometry: [UInt32: RowGeometry] = [:]
    /// The texture for each image the last frame listed, which a start over or a new font keeps, since a frame lists
    /// an image's PNG again only to a renderer that may have dropped it.
    private var images: [UInt32: ImageTexture] = [:]
    /// Called once an image's texture is ready, so the view draws it.
    var imageReady: (() -> Void)?
    /// Whether the renderer dropped its tiles or row buffers since it last kept a whole frame. A frame lists rows
    /// and glyphs by what the renderer kept, so the viewport's rows start over before the next one.
    private(set) var startedOver = true

    /// The queue every renderer on a device draws through, since Metal orders a glyph's upload before the draws that
    /// read it only within one queue.
    private static var queues: [UInt64: any MTLCommandQueue] = [:]

    init(device: any MTLDevice, pipeline: any MTLRenderPipelineState) throws {
        self.device = device
        guard let queue = Self.queues[device.registryID] ?? device.makeCommandQueue() else {
            throw RendererFailure.allocation
        }
        Self.queues[device.registryID] = queue
        self.queue = queue
        self.pipeline = pipeline
    }

    /// Builds every row again in the next frame, and numbers its glyphs from the start.
    func discardGeometry() {
        tiles.removeAll()
        geometry.removeAll()
        startedOver = true
    }

    func discardResources() { discardGeometry(); images.removeAll(); atlas = nil }

    /// Encode `frame`, made for `pass`'s target or its top-left corner since the renderer last started over, or a
    /// blank frame, and return its command buffer and how many glyphs it uploads. `keys` names each glyph number the frame gives, and they
    /// draw in `fontFamily`, which `metrics` measured. Blinking ink takes the frame's opacity and the cursor has its own draw, so neither blink
    /// builds a row again.
    func encode(_ frame: Viewport.Frame?, keys: (UInt32) -> GlyphKey, metrics: GridMetrics, fontFamily: String?,
                pass: MTLRenderPassDescriptor) throws -> (buffer: any MTLCommandBuffer, glyphUploads: Int) {
        guard let target = pass.colorAttachments[0].texture else { throw RendererFailure.missingRenderTarget }
        let viewport = CGSize(width: target.width, height: target.height)
        // A new font or metrics start the frame's rows and glyph numbers over too.
        if atlas?.metrics != metrics || atlas?.fontFamily != fontFamily {
            discardGeometry()
            atlas = try GlyphAtlas.shared(on: device, for: metrics, fontFamily: fontFamily)
        }
        guard let atlas, let buffer = queue.makeCommandBuffer() else { throw RendererFailure.allocation }
        let initialUploads = atlas.uploadCount
        if startedOver { pageGeneration = atlas.pageGeneration }
        // A renderer that can't follow the frame the core has moved on to starts over.
        do {
            var visible: [(top: Float, geometry: RowGeometry)] = []
            var cursor: RowGeometry?
            var overlays: [(overlay: Viewport.Frame.Overlay, geometry: RowGeometry)] = []
            if let frame {
                if let colors = frame.colors {
                    let table = colors.map(\.vector)
                    colorTable = table.withUnsafeBytes { bytes in
                        device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
                    }
                    guard colorTable != nil else { throw RendererFailure.allocation }
                }
                tiles.removeSubrange(Int(frame.glyphs.lowerBound)...)
                for number in frame.glyphs { tiles.append(try atlas.glyph(for: keys(number))) }
                var next: [UInt32: RowGeometry] = [:]
                for row in frame.rows {
                    let built: RowGeometry
                    if let quads = row.quads {
                        var fresh = RowGeometry(quads, tiles: tiles, metrics: metrics)
                        try fresh.upload(to: device)
                        built = fresh
                    } else if let kept = next[row.id] ?? geometry[row.id] {
                        built = kept
                    } else {
                        continue
                    }
                    next[row.id] = built
                    visible.append((row.top, built))
                }
                geometry = next
                showImages(frame.images)
                if let quads = frame.cursor?.quads {
                    cursor = RowGeometry(quads, tiles: tiles, metrics: metrics)
                }
                // An overlay makes a buffer in every frame it plays. That suits an animation that ends in a moment,
                // and not anything drawn in every frame, such as the cursor, whose quads travel with its draw call.
                for overlay in frame.overlays where !overlay.quads.isEmpty {
                    var geometry = RowGeometry(overlay.quads, tiles: tiles, metrics: metrics)
                    try geometry.upload(to: device)
                    overlays.append((overlay, geometry))
                }
            } else {
                // A blank frame lists no rows or images to keep.
                discardGeometry()
                images.removeAll()
            }
            try atlas.encodeUploads(into: buffer)
            guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else {
                // Other views can draw the glyphs this buffer uploads, so it commits without the frame.
                buffer.commit()
                throw RendererFailure.missingEncoder
            }
            enc.setRenderPipelineState(pipeline)
            func clip(to rows: Range<Int>) {
                guard !rows.isEmpty else { return }
                enc.setScissorRect(MTLScissorRect(x: 0, y: rows.lowerBound, width: target.width, height: rows.count))
            }
            if let frame { clip(to: frame.clip) }
            enc.setVertexBuffer(colorTable, offset: 0, index: 2)
            atlas.smoothing.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
            let decorations = metrics.decorations
            var line = SIMD4(decorations.thickness, decorations.curl, Float(metrics.advancePixels), 0)
            enc.setFragmentBytes(&line, length: MemoryLayout.size(ofValue: line), index: 0)
            var noImage = SIMD4<Int32>()
            enc.setFragmentBytes(&noImage, length: MemoryLayout.size(ofValue: noImage), index: 1)
            let blinkOpacity = frame?.blinkOpacity ?? 1
            // Rows and the cursor draw as they are, and each overlay at its own scale and opacity.
            var still = SIMD4<Float>(1, 0, 0, 1)
            enc.setVertexBytes(&still, length: MemoryLayout.size(ofValue: still), index: 4)
            func draw(_ batches: [RowGeometry.Batch], top: Float) {
                var params = SIMD4(Float(viewport.width), Float(viewport.height), top, blinkOpacity)
                enc.setVertexBytes(&params, length: MemoryLayout.size(ofValue: params), index: 1)
                for batch in batches {
                    if let id = batch.image {
                        // An image draws nothing over its cells' backgrounds until its texture is ready.
                        guard let image = images[id], let texture = image.texture else { continue }
                        var rect = image.rect
                        enc.setFragmentBytes(&rect, length: MemoryLayout.size(ofValue: rect), index: 1)
                        enc.setFragmentTexture(texture, index: 0)
                    } else {
                        enc.setFragmentTexture(batch.texture ?? atlas.page, index: 0)
                    }
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: batch.count, baseInstance: batch.first)
                }
            }
            for row in visible {
                enc.setVertexBuffer(row.geometry.buffer, offset: 0, index: 0)
                draw(row.geometry.batches, top: row.top)
            }
            for (overlay, geometry) in overlays {
                var placed = SIMD4(overlay.scale, overlay.center.x, overlay.center.y, overlay.opacity)
                enc.setVertexBytes(&placed, length: MemoryLayout.size(ofValue: placed), index: 4)
                enc.setVertexBuffer(geometry.buffer, offset: 0, index: 0)
                clip(to: overlay.clip)
                draw(geometry.batches, top: overlay.top)
            }
            if let frame, !overlays.isEmpty {
                enc.setVertexBytes(&still, length: MemoryLayout.size(ofValue: still), index: 4)
                clip(to: frame.clip)
            }
            // A cell is at most nine quads, well under the 4 KB `setVertexBytes` takes, so the cursor's quads go
            // with its draw and moving it allocates nothing.
            if let cursor, let top = frame?.cursor?.top, !cursor.quads.isEmpty {
                cursor.quads.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
                draw(cursor.batches, top: top)
            }
            enc.endEncoding()
        } catch {
            discardGeometry()
            throw error
        }
        if pageGeneration != atlas.pageGeneration {
            // Row buffers from a retired page survive through this command, then the next frame builds them again.
            discardGeometry()
        } else if frame != nil {
            // The renderer keeps everything this frame listed, so the next one can list only what changes.
            startedOver = false
        }
        return (buffer, atlas.uploadCount - initialUploads)
    }

    /// An image's texture and where it draws in its box. Until a new version or size decodes, it's the texture
    /// that one replaced, if any, when both are the same buffer's.
    private struct ImageTexture {
        let version: UInt64
        /// The size its texture decodes at.
        let size: SIMD2<Int32>
        let alternate: Bool
        var rect: SIMD4<Int32>
        var texture: (any MTLTexture)?
    }

    /// Keeps the texture of each image the frame lists at the same version and texture size, and decodes the rest
    /// from the PNGs the frame carries, off the main actor. The frame lists every image the terminal keeps, so a
    /// texture stays while its picture scrolls away or the other buffer shows. A frame never waits for a decode.
    private func showImages(_ listed: [Viewport.Frame.Image]) {
        var shown: [UInt32: ImageTexture] = [:]
        for image in listed {
            let size = SIMD2(Int32(image.textureWidth), Int32(image.textureHeight))
            let rect = SIMD4(Int32(image.x), Int32(image.y), Int32(image.width), Int32(image.height))
            if var kept = images[image.id], kept.version == image.version, kept.size == size {
                kept.rect = rect
                shown[image.id] = kept
            } else if let png = image.png {
                let replaced = images[image.id].flatMap { $0.alternate == image.alternate ? $0.texture : nil }
                shown[image.id] = ImageTexture(version: image.version, size: size, alternate: image.alternate,
                                               rect: rect, texture: replaced)
                let (device, id, version) = (device, image.id, image.version)
                Task.detached(priority: .userInitiated) { [weak self] in
                    let texture = Self.texture(from: png, width: Int(size.x), height: Int(size.y), on: device)
                    await self?.show(texture, id: id, version: version, size: size)
                }
            }
        }
        images = shown
    }

    /// Takes a decoded texture, or none for a PNG that doesn't decode, unless its image changed or went while it
    /// decoded, and draws it.
    private func show(_ texture: (any MTLTexture)?, id: UInt32, version: UInt64, size: SIMD2<Int32>) {
        guard let image = images[id], image.version == version, image.size == size else { return }
        images[id]?.texture = texture
        imageReady?()
    }

    /// A PNG drawn at `width` × `height` into a texture of premultiplied sRGB, top row first, as the atlas keeps its
    /// color glyphs, or nil when it doesn't decode.
    private nonisolated static func texture(from png: [UInt8], width: Int, height: Int,
                                            on device: any MTLDevice) -> (any MTLTexture)? {
        guard width > 0, height > 0, let source = CGImageSourceCreateWithData(Data(png) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                 height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: format) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn, let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.label = "Thrush image"
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels,
                        bytesPerRow: width * 4)
        return texture
    }
}
