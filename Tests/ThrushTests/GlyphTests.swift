import CoreText
import Foundation
import Metal
import Testing
import ThrushCore
@testable import Thrush

/// The pixels of a tile `width` pixels wide and a row tall.
private func read(_ tile: GlyphTile, width: Int, after uploads: GlyphAtlas, device: any MTLDevice) throws -> [UInt8] {
    let queue = try #require(device.makeCommandQueue())
    let command = try #require(queue.makeCommandBuffer())
    try uploads.encodeUploads(into: command)

    let height = uploads.metrics.rowHeightPixels
    let rowBytes = (width * 4 + 255) / 256 * 256
    let readback = try #require(device.makeBuffer(length: rowBytes * height, options: .storageModeShared))
    let blit = try #require(command.makeBlitCommandEncoder())
    let origin = MTLOrigin(x: Int(tile.origin.x), y: Int(tile.origin.y), z: 0)
    blit.copy(from: uploads.page, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
              sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback,
              destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
    blit.endEncoding()
    command.commit()
    command.waitUntilCompleted()
    try #require(command.status == .completed)
    let bytes = readback.contents().assumingMemoryBound(to: UInt8.self)
    return (0..<height).flatMap { row in Array(UnsafeBufferPointer(start: bytes + row * rowBytes, count: width * 4)) }
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func shapedFallbackColorAndPageRollover() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let metrics = GridMetrics(scale: 2)
    // A 48 px page fits exactly two narrow glyphs or one wide glyph on its only shelf.
    let atlas = try GlyphAtlas(device: device, metrics: metrics, dimension: 48)
    var terminal = Terminal(size: .init(columns: 10, rows: 2))
    _ = terminal.write("A翼🐦Z".utf8)
    let snapshot = terminal.snapshot()
    let row = snapshot.rows[0]
    #expect(snapshot.cursorColumn == 6)
    #expect((0..<6).map { row[$0].width } == [1, 2, 0, 2, 0, 1])
    var kinds: [UInt16] = [], rasters: [[UInt8]] = []
    for column in [0, 1, 3, 5] {
        let cell = row[column]
        let key = GlyphKey.text(cell.text, columns: cell.width, room: cell.width, bold: false, italic: false)
        // The bird doesn't fit beside the wide character, so the page starts over for it, and again for the Z.
        if try atlas.tiles(for: [key]) == nil { try atlas.startOver(growing: false) }
        let tile = try #require(try atlas.tiles(for: [key]))[0], before = atlas.uploadCount
        #expect(try atlas.tiles(for: [key])?[0].origin == tile.origin)
        #expect(atlas.uploadCount == before)
        let bytes = try read(tile, width: key.width(in: metrics), after: atlas, device: device)
        let offsets = stride(from: 0, to: bytes.count, by: 4)
        #expect(offsets.contains { bytes[$0 + 3] > 100 })
        let chromatic = offsets.contains { abs(Int(bytes[$0]) - Int(bytes[$0 + 2])) > 20 }
        #expect(chromatic == (tile.kind == 2))
        kinds.append(tile.kind)
        rasters.append(bytes)
    }
    #expect(kinds == [1, 1, 2, 1] && rasters[0] != rasters[3])
    #expect(atlas.uploadCount == 4 && atlas.generation == 3)
    // A page that started over forgot its glyphs, so the first one draws again.
    _ = try atlas.tiles(for: [.text("A", columns: 1, room: 1, bold: false, italic: false)])
    #expect(atlas.uploadCount == 5)
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func atlasRasterBeginsAtTopOfCell() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let metrics = GridMetrics(scale: 2)
    let atlas = try GlyphAtlas(device: device, metrics: metrics)
    let key = GlyphKey.text("T", columns: 1, room: 1, bold: false, italic: false)
    let width = key.width(in: metrics)
    let bytes = try read(#require(try atlas.tiles(for: [key]))[0], width: width, after: atlas, device: device)
    let ink = (0..<metrics.rowHeightPixels).map { y in
        (0..<width).filter { x in bytes[(y * width + x) * 4 + 3] > 80 }.count
    }
    let rows = ink.filter { $0 > 0 }
    // The crossbar of a capital T must be at the top of its ink, above the narrow stem.
    try #require(rows.count > 5)
    #expect(rows.prefix(3).max()! > rows.suffix(3).max()!)
    #expect(ink.suffix(from: metrics.baselinePixels + 1).allSatisfy { $0 == 0 })
}

@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func fontRenditionsAndCombiningMarksReachTheAtlas() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let atlas = try GlyphAtlas(device: device, metrics: GridMetrics(scale: 2))
    let keys = [
        GlyphKey.text("e", columns: 1, room: 1, bold: false, italic: false),
        GlyphKey.text("e", columns: 1, room: 1, bold: true, italic: false),
        GlyphKey.text("e", columns: 1, room: 1, bold: false, italic: true),
        GlyphKey.text("e", columns: 1, room: 1, bold: true, italic: true),
        GlyphKey.text("e\u{301}", columns: 1, room: 1, bold: false, italic: false),
        GlyphKey.text("翼", columns: 2, room: 2, bold: false, italic: false),
        GlyphKey.text("\u{10ffff}", columns: 2, room: 2, bold: false, italic: false)
    ]
    let rasters = try keys.map {
        try read(#require(try atlas.tiles(for: [$0]))[0], width: $0.width(in: atlas.metrics), after: atlas, device: device)
    }
    #expect(Set(rasters.prefix(5)).count == 5)
    #expect(rasters[5] != rasters[6]) // The CJK fallback produced a defined glyph.
}


@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func privateUseIconsTheFontLacksDrawFromTheSymbolsFont() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    // A size no other test draws at.
    let metrics = GridMetrics(scale: 2, pointSize: 21)
    func key(_ text: String) -> GlyphKey { .text(text, columns: 1, room: 1, bold: false, italic: false) }
    func raster(_ text: String, in atlas: GlyphAtlas) throws -> [UInt8] {
        try read(#require(try atlas.tiles(for: [key(text)]))[0], width: key(text).width(in: metrics), after: atlas, device: device)
    }
    let plain = try GlyphAtlas(device: device, metrics: metrics)
    let font = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "Fonts/SymbolsNerdFontMono-Regular.ttf") as CFURL
    // An app bundles the font, as the README says, so the test registers it for this process alone, unless this Mac
    // has it installed already.
    let registered = CTFontManagerRegisterFontsForURL(font, .process, nil)
    defer { if registered { CTFontManagerUnregisterFontsForURL(font, .process, nil) } }
    try #require(GridMetrics.symbolsFont(size: metrics.pointSize) != nil)
    let atlas = try GlyphAtlas(device: device, metrics: metrics)
    // Nerd Fonts' git branch, GitHub and, past the Basic Multilingual Plane, Material Design's Apple each draw their
    // own icon, where the system font alone draws the same box for each.
    let icons = try ["\u{E0A0}", "\u{F09B}", "\u{F0035}"].map { try raster($0, in: atlas) }
    #expect(Set(icons).count == 3)
    #expect(icons.allSatisfy { bytes in stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] > 100 } })
    // A private-use character the font has, as the system font has Apple's logo, keeps the font's.
    #expect(try raster("\u{F8FF}", in: atlas) == raster("\u{F8FF}", in: plain))
}
