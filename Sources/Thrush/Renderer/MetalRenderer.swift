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
    private struct Colors: Equatable {
        let theme: TerminalTheme
        let program: Terminal.ProgramColors
    }
    private var tableColors: Colors?
    private var atlas: GlyphAtlas?
    private struct RowKey: Hashable {
        let revision: UInt64
        let columns: Int
        let selection: Range<Int>?
        let links: RowLinks
    }
    private var cached: [RowKey: RowGeometry] = [:]
    private var priorSize: Terminal.Size?
    private var priorBase: Bool?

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

    func discardGeometry() { cached.removeAll() }
    func discardResources() { discardGeometry(); atlas = nil }

    struct Prepared {
        let buffer: any MTLCommandBuffer
        let rowsPrepared: Int
        let glyphUploads: Int
        /// Whether the frame drew any blinking ink.
        let blinks: Bool
        /// Whether the frame drew the cursor, at any opacity.
        let drewCursor: Bool
    }

    /// Encode one frame. Every row, with its cursor, selection and links, sits `part` pixels above its place,
    /// and the frame draws each row that crosses the canvas less its padding. Blinking ink takes `blinkOpacity`,
    /// so a blink reuses every cached row. `links` holds each row's found addresses and engaged link, which its
    /// cells' styles don't carry. Unless `focused`, a block cursor outlines its cell and leaves the glyph's colors.
    /// The cursor takes `cursorOpacity` in its own draw, so its blink reuses every row too.
    func encode(snapshot: Terminal.Snapshot?, metrics: GridMetrics, theme: TerminalTheme,
                pass: MTLRenderPassDescriptor, part: Int = 0, selection: TerminalMetalView.Selection? = nil,
                links: [RowLinks] = [], showsCursor: Bool = true, focused: Bool = true,
                blinkOpacity: Float = 1, cursorOpacity: Float = 1) throws -> Prepared {
        guard let target = pass.colorAttachments[0].texture else { throw RendererFailure.missingRenderTarget }
        let viewport = CGSize(width: target.width, height: target.height)
        // Rows keep color tokens, so a theme or program color change rebuilds only this table.
        let colors = Colors(theme: theme, program: snapshot?.programColors ?? .init())
        if tableColors != colors {
            let table = Paint.table(theme, colors.program)
            colorTable = table.withUnsafeBytes { bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            }
            guard colorTable != nil else { throw RendererFailure.allocation }
            tableColors = colors
        }
        if atlas == nil { atlas = try GlyphAtlas(device: device, metrics: metrics) }
        guard let atlas, let buffer = queue.makeCommandBuffer() else { throw RendererFailure.allocation }
        let initialUploads = atlas.uploadCount
        let initialPage = atlas.pageGeneration
        var dirty = 0
        var blinks = false
        var visible: [(Int, RowGeometry)] = []
        var cursor: (row: Int, builder: RowBuilder)?
        if let snapshot {
            if priorSize != snapshot.size || priorBase != snapshot.isAlternate { discardGeometry() }
            priorSize = snapshot.size
            priorBase = snapshot.isAlternate
            var next: [RowKey: RowGeometry] = [:]
            let columns = snapshot.size.columns
            let area = metrics.size(in: CGSize(width: viewport.width / metrics.scale, height: viewport.height / metrics.scale))
            let count = min(columns, area.columns)
            let drawn = metrics.rows(part: part, height: target.height).clamped(to: snapshot.rows.indices)
            func mark(_ cell: Terminal.Cell, column: Int, in marks: RowLinks) -> LinkMark {
                marks.mark(at: column, inProgramLink: cell.style.link != 0 && snapshot.link(for: cell.style) != nil)
            }
            for y in drawn {
                let row = snapshot.rows[y]
                let range = selection?.columns(in: y, width: count)
                let marks = links.indices.contains(y) ? links[y] : RowLinks()
                let key = RowKey(revision: row.generation, columns: count, selection: range, links: marks)
                let geo: RowGeometry
                if let existing = cached[key] ?? next[key] {
                    geo = existing
                } else {
                    var builder = RowBuilder(metrics: metrics, atlas: atlas, solid: solid)
                    var col = 0
                    while col < count {
                        let cell = row[col]
                        let span = col..<(col + max(1, cell.width))
                        try builder.cell(cell, column: col, availableWidth: count - col, selected: range?.overlaps(span) == true,
                                         link: mark(cell, column: col, in: marks))
                        col += max(1, cell.width)
                    }
                    geo = try builder.finish(device: device)
                    dirty += 1
                }
                next[key] = geo
                if geo.buffer != nil { visible.append((y, geo)) }
                blinks = blinks || geo.blinks
            }
            cached = next
            if showsCursor, snapshot.cursorVisible, drawn.contains(snapshot.cursorRow) {
                let row = snapshot.rows[snapshot.cursorRow]
                // A pending wrap puts the logical cursor just beyond the right margin.
                var x = min(snapshot.cursorColumn, columns - 1)
                if x >= 0, x < count {
                    if x > 0, row[x].width == 0, row[x - 1].width == 2 { x -= 1 }
                    var builder = RowBuilder(metrics: metrics, atlas: atlas, solid: solid, effects: Effect.blink)
                    let left = metrics.x(x)
                    let right = metrics.x(min(count, x + max(1, row[x].width)))
                    let thickness = max(1, Float((2 * metrics.scale).rounded()))
                    let height = Float(metrics.rowHeightPixels)
                    let selected = selection?.columns(in: snapshot.cursorRow, width: count)?.overlaps(x..<(x + max(1, row[x].width))) == true
                    let cursorPaint = selected ? Paint.selectionInk : Paint.cursor
                    switch snapshot.cursorShape {
                    case .block where !focused:
                        let edge = max(1, Float(metrics.scale.rounded()))
                        builder.fill(x: left, y: 0, width: right - left, height: edge, color: cursorPaint)
                        builder.fill(x: left, y: height - edge, width: right - left, height: edge, color: cursorPaint)
                        builder.fill(x: left, y: edge, width: edge, height: height - 2 * edge, color: cursorPaint)
                        builder.fill(x: right - edge, y: edge, width: edge, height: height - 2 * edge, color: cursorPaint)
                    case .block:
                        let marks = links.indices.contains(snapshot.cursorRow) ? links[snapshot.cursorRow] : RowLinks()
                        try builder.cell(row[x], column: x, availableWidth: count - x, underCursor: true, selected: selected,
                                         link: mark(row[x], column: x, in: marks))
                    case .bar: builder.fill(x: left, y: 0, width: min(thickness, right - left), height: height, color: cursorPaint)
                    case .underline: builder.fill(x: left, y: height - thickness, width: right - left, height: thickness, color: cursorPaint)
                    }
                    cursor = (snapshot.cursorRow, builder)
                }
            }
        }
        // Row buffers from a retired page survive through this command, then the next frame rebuilds them.
        if initialPage != atlas.pageGeneration { discardGeometry() }
        try atlas.encodeUploads(into: buffer)
        guard let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { throw RendererFailure.missingEncoder }
        enc.setRenderPipelineState(pipeline)
        let clip = metrics.clip(height: target.height)
        if !clip.isEmpty {
            enc.setScissorRect(MTLScissorRect(x: 0, y: clip.lowerBound, width: target.width, height: clip.count))
        }
        enc.setVertexBuffer(colorTable, offset: 0, index: 2)
        let decorations = metrics.decorations
        var line = SIMD4(decorations.thickness, decorations.curl, Float(metrics.advancePixels), 0)
        enc.setFragmentBytes(&line, length: MemoryLayout.size(ofValue: line), index: 0)
        func draw(_ batches: [RowGeometry.Batch], onRow row: Int, opacity: Float = blinkOpacity) {
            var params = SIMD4(Float(viewport.width), Float(viewport.height), metrics.y(row) - Float(part), opacity)
            enc.setVertexBytes(&params, length: MemoryLayout.size(ofValue: params), index: 1)
            for batch in batches {
                enc.setFragmentTexture(batch.texture, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: batch.count, baseInstance: batch.first)
            }
        }
        for (index, row) in visible {
            enc.setVertexBuffer(row.buffer, offset: 0, index: 0)
            draw(row.batches, onRow: index)
        }
        // A cell is at most nine quads, well under the 4 KB `setVertexBytes` takes, so the cursor's quads go
        // with its draw and moving it allocates nothing.
        if let cursor, !cursor.builder.quads.isEmpty {
            cursor.builder.quads.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            draw(cursor.builder.batches, onRow: cursor.row, opacity: cursorOpacity)
        }
        enc.endEncoding()
        return Prepared(buffer: buffer, rowsPrepared: dirty, glyphUploads: atlas.uploadCount - initialUploads, blinks: blinks,
                        drewCursor: cursor != nil)
    }
}
