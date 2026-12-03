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
    /// What each row draws, which the core decides and keeps track of.
    private var rows = RowBuilder()
    /// The atlas tile for each glyph number the core has given.
    private var tiles: [GlyphTile] = []
    /// The buffer for each row id the last drawing listed.
    private var geometry: [UInt32: RowGeometry] = [:]

    init(device: any MTLDevice, pipeline: ShaderPipeline) throws {
        self.device = device
        guard let queue = device.makeCommandQueue(),
              let solid = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                              width: 1, height: 1, mipmapped: false))
        else { throw RendererFailure.allocation }
        self.queue = queue
        self.solid = solid
        self.pipeline = pipeline.state
    }

    /// Builds every row again in the next frame, and numbers its glyphs from the start.
    func discardGeometry() {
        rows.reset()
        tiles.removeAll()
        geometry.removeAll()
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

    /// Encode one frame, which shows at `time` on the media clock. Every row, with its cursor, selection and links,
    /// sits `part` pixels above its place, and the frame draws each row that crosses the canvas less its padding.
    /// `links` holds each row's found addresses and engaged link, which its cells' styles don't carry. Unless
    /// `focused`, a block cursor outlines its cell and leaves the glyph's colors. `RowBuilder.draw` says how
    /// `blinksCursor` and `reducesMotion` pace the blinks. Blinking ink takes the drawing's opacity and the cursor
    /// has its own draw, so neither blink builds a row again.
    func encode(snapshot: Terminal.Snapshot?, metrics: GridMetrics, theme: TerminalTheme,
                pass: MTLRenderPassDescriptor, part: Int = 0, selection: Selection? = nil,
                links: [RowLinks] = [], showsCursor: Bool = true, focused: Bool = true,
                time: Double = 0, blinksCursor: Bool = false, reducesMotion: Bool = false) throws -> Prepared {
        guard let target = pass.colorAttachments[0].texture else { throw RendererFailure.missingRenderTarget }
        let viewport = CGSize(width: target.width, height: target.height)
        if atlas?.metrics != metrics {
            discardResources()
            atlas = try GlyphAtlas(device: device, metrics: metrics)
        }
        guard let atlas, let buffer = queue.makeCommandBuffer() else { throw RendererFailure.allocation }
        let initialUploads = atlas.uploadCount
        let initialPage = atlas.pageGeneration
        let drawing = snapshot.map {
            rows.draw($0, width: target.width, height: target.height, metrics: metrics, theme: theme, part: part,
                      selection: selection, links: links, showsCursor: showsCursor, focused: focused, at: time,
                      blinksCursor: blinksCursor, reducesMotion: reducesMotion)
        }
        // A blank frame blinks nothing, so the next terminal starts its blinks over.
        if drawing == nil { rows.stopBlinking() }
        var visible: [(top: Float, geometry: RowGeometry)] = []
        var cursor: RowGeometry?
        if let drawing {
            // The core has moved on to this drawing, so a renderer that can't follow it starts over.
            do {
                if let colors = drawing.colors {
                    let table = colors.map(\.vector)
                    colorTable = table.withUnsafeBytes { bytes in
                        device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
                    }
                    guard colorTable != nil else { throw RendererFailure.allocation }
                }
                tiles.removeSubrange(Int(drawing.glyphs.lowerBound)...)
                for number in drawing.glyphs { tiles.append(try atlas.glyph(for: rows.key(number))) }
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
            } catch {
                discardGeometry()
                throw error
            }
        }
        // Row buffers from a retired page survive through this command, then the next frame builds them again.
        if initialPage != atlas.pageGeneration { discardGeometry() }
        try atlas.encodeUploads(into: buffer)
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw RendererFailure.missingEncoder }
        enc.setRenderPipelineState(pipeline)
        if let clip = drawing?.clip, !clip.isEmpty {
            enc.setScissorRect(MTLScissorRect(x: 0, y: clip.lowerBound, width: target.width, height: clip.count))
        }
        enc.setVertexBuffer(colorTable, offset: 0, index: 2)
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
        return Prepared(buffer: buffer, rowsPrepared: drawing?.rowsBuilt ?? 0,
                        glyphUploads: atlas.uploadCount - initialUploads, blinks: drawing?.blinks ?? false,
                        drewCursor: drawing?.cursor != nil, nextDraw: drawing?.nextDraw)
    }

    /// Shows a blinking cursor and starts its blink again at `time`, as a keystroke does. It returns whether the
    /// cursor was hidden.
    func restartCursorBlink(at time: Double) -> Bool { rows.restartCursorBlink(at: time) }

    /// Stops both blinks, so the cursor shows when the view next draws.
    func stopBlinking() { rows.stopBlinking() }

    /// When the picture next changes on its own after `time`, as `RowBuilder.nextDraw(after:)` says.
    func nextDraw(after time: Double) -> Double? { rows.nextDraw(after: time) }
}
