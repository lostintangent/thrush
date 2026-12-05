import Foundation
import MetalKit
import ThrushCore

enum RendererFailure: Error {
    case allocation, missingEncoder, missingRenderTarget
}

@MainActor
final class MetalRenderer {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let solid: any MTLTexture
    private var colorTable: (any MTLBuffer)?
    private var atlas: GlyphAtlas?
    /// The atlas tile for each glyph number the core has given.
    private var tiles: [GlyphTile] = []
    /// The atlas's page generation the renderer's tiles and rows were built on, since another view can start the
    /// atlas they share over.
    private var pageGeneration: UInt64 = 0
    /// The buffer for each row id the last drawing listed.
    private var geometry: [UInt32: RowGeometry] = [:]
    /// Whether the renderer dropped its tiles or row buffers since it last kept a whole drawing. A drawing lists rows
    /// and glyphs by what the renderer kept, so the viewport's rows start over before the next one.
    private(set) var startedOver = true

    /// The queue every renderer on a device draws through, since Metal orders a glyph's upload before the draws that
    /// read it only within one queue.
    private static var queues: [UInt64: any MTLCommandQueue] = [:]

    init(device: any MTLDevice, pipeline: ShaderPipeline) throws {
        self.device = device
        guard let queue = Self.queues[device.registryID] ?? device.makeCommandQueue(),
              let solid = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                              width: 1, height: 1, mipmapped: false))
        else { throw RendererFailure.allocation }
        Self.queues[device.registryID] = queue
        self.queue = queue
        self.solid = solid
        self.pipeline = pipeline.state
    }

    /// Builds every row again in the next frame, and numbers its glyphs from the start.
    func discardGeometry() {
        tiles.removeAll()
        geometry.removeAll()
        startedOver = true
    }

    func discardResources() { discardGeometry(); atlas = nil }

    struct Prepared {
        let buffer: any MTLCommandBuffer
        let rowsPrepared: Int
        let glyphUploads: Int
        /// Whether the frame drew any blinking ink.
        let blinks: Bool
        /// Whether the frame drew the cursor.
        let drewCursor: Bool
        /// When the picture next changes on its own, as `Drawing.nextDraw` says.
        let nextDraw: Double?
    }

    /// Encode one frame of `drawing`, made for `pass`'s target since the renderer last started over, or a blank
    /// frame. `keys` names each glyph number the drawing gives. Blinking ink takes the drawing's opacity and the
    /// cursor has its own draw, so neither blink builds a row again.
    func encode(_ drawing: Drawing?, keys: (UInt32) -> GlyphKey, metrics: GridMetrics,
                pass: MTLRenderPassDescriptor) throws -> Prepared {
        guard let target = pass.colorAttachments[0].texture else { throw RendererFailure.missingRenderTarget }
        let viewport = CGSize(width: target.width, height: target.height)
        // New metrics start the drawing's rows and glyph numbers over too.
        if atlas?.metrics != metrics {
            discardResources()
            atlas = try GlyphAtlas.shared(on: device, for: metrics)
        }
        guard let atlas, let buffer = queue.makeCommandBuffer() else { throw RendererFailure.allocation }
        let initialUploads = atlas.uploadCount
        if startedOver { pageGeneration = atlas.pageGeneration }
        // A renderer that can't follow the drawing the core has moved on to starts over.
        do {
            var visible: [(top: Float, geometry: RowGeometry)] = []
            var cursor: RowGeometry?
            if let drawing {
                if let colors = drawing.colors {
                    let table = colors.map(\.vector)
                    colorTable = table.withUnsafeBytes { bytes in
                        device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
                    }
                    guard colorTable != nil else { throw RendererFailure.allocation }
                }
                tiles.removeSubrange(Int(drawing.glyphs.lowerBound)...)
                for number in drawing.glyphs { tiles.append(try atlas.glyph(for: keys(number))) }
                var next: [UInt32: RowGeometry] = [:]
                for row in drawing.rows {
                    let built: RowGeometry
                    if let quads = row.quads {
                        var fresh = RowGeometry(quads, tiles: tiles, metrics: metrics, solid: solid)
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
                if let quads = drawing.cursor?.quads {
                    cursor = RowGeometry(quads, tiles: tiles, metrics: metrics, solid: solid)
                }
            } else {
                // A blank frame lists no rows to keep.
                discardGeometry()
            }
            try atlas.encodeUploads(into: buffer)
            guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else {
                // Other views can draw the glyphs this buffer uploads, so it commits without the frame.
                buffer.commit()
                throw RendererFailure.missingEncoder
            }
            enc.setRenderPipelineState(pipeline)
            if let clip = drawing?.clip, !clip.isEmpty {
                enc.setScissorRect(MTLScissorRect(x: 0, y: clip.lowerBound, width: target.width, height: clip.count))
            }
            enc.setVertexBuffer(colorTable, offset: 0, index: 2)
            atlas.smoothing.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 3) }
            let decorations = metrics.decorations
            var line = SIMD4(decorations.thickness, decorations.curl, Float(metrics.advancePixels), 0)
            enc.setFragmentBytes(&line, length: MemoryLayout.size(ofValue: line), index: 0)
            let blinkOpacity = drawing?.blinkOpacity ?? 1
            func draw(_ batches: [RowGeometry.Batch], top: Float) {
                var params = SIMD4(Float(viewport.width), Float(viewport.height), top, blinkOpacity)
                enc.setVertexBytes(&params, length: MemoryLayout.size(ofValue: params), index: 1)
                for batch in batches {
                    enc.setFragmentTexture(batch.texture, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: batch.count, baseInstance: batch.first)
                }
            }
            for row in visible {
                enc.setVertexBuffer(row.geometry.buffer, offset: 0, index: 0)
                draw(row.geometry.batches, top: row.top)
            }
            // A cell is at most nine quads, well under the 4 KB `setVertexBytes` takes, so the cursor's quads go
            // with its draw and moving it allocates nothing.
            if let cursor, let top = drawing?.cursor?.top, !cursor.quads.isEmpty {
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
        } else if drawing != nil {
            // The renderer keeps everything this drawing listed, so the next one can list only what changes.
            startedOver = false
        }
        return Prepared(buffer: buffer, rowsPrepared: drawing?.rowsBuilt ?? 0,
                        glyphUploads: atlas.uploadCount - initialUploads, blinks: drawing?.blinks ?? false,
                        drewCursor: drawing?.cursor != nil, nextDraw: drawing?.nextDraw)
    }
}
