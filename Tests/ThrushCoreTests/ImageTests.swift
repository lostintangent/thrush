import Foundation
import Testing
@testable import ThrushCore

private let e = "\u{1b}"

/// The bytes of a PNG `width` × `height` pixels that a terminal reads, its signature and header, then `more` bytes
/// of `fill` that stand for its pixels.
private func png(_ width: Int, _ height: Int, more: Int = 0, fill: UInt8 = 0) -> [UInt8] {
    let size = [width, height].flatMap { side in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: side >> $0) } }
    return [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52] + size
        + [8, 6, 0, 0, 0] + Array(repeating: fill, count: more)
}

private func base64(_ bytes: [UInt8]) -> String { Data(bytes).base64EncodedString() }

/// What toy sends to show an image in a box of cells: `a=T` for Unicode placeholders, quiet whatever happens, with
/// its base64 in chunks of `chunk` characters.
private func transmission(_ png: [UInt8], id: UInt32, columns: Int, rows: Int, chunk: Int = 4096) -> String {
    let encoded = Array(base64(png).utf8)
    var output = "", start = 0
    repeat {
        let end = min(encoded.count, start + chunk)
        output += e + "_G"
        if start == 0 { output += "a=T,U=1,f=100,q=2,i=\(id),c=\(columns),r=\(rows)," }
        output += (end < encoded.count ? "m=1;" : "m=0;") + String(decoding: encoded[start..<end], as: UTF8.self)
        output += e + "\\"
        start = end
    } while start < encoded.count
    return output
}

/// What toy sends to delete an image.
private func deletion(of id: UInt32) -> String { e + "_Ga=d,d=I,q=2,i=\(id)" + e + "\\" }

/// The first marks of kitty's rowcolumn-diacritics.txt, each counting its place.
private let marks: [UInt32] = [0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D]

/// A placeholder with marks for `numbers`, its row, then its column, then its id's high byte.
private func placeholder(_ numbers: Int...) -> String {
    var scalars = String.UnicodeScalarView([Unicode.Scalar(0x10EEEE)!])
    for number in numbers { scalars.append(Unicode.Scalar(marks[number])!) }
    return String(scalars)
}

/// The ink that names image 0x123456.
private let ink = e + "[38;2;18;52;86m"

/// The images a terminal holds, oldest first, as what a replay must carry.
private func held(_ terminal: Terminal) -> [String] {
    terminal.images.kept.map { "\($0.id) \($0.alternate) \($0.width)×\($0.height) in \($0.columns)×\($0.rows) \($0.version)" }
}

/// The ids of the images that `images` keeps in the normal buffer, oldest first.
private func normal(_ images: Terminal.Images) -> [UInt32] { images.kept.filter { !$0.alternate }.map(\.id) }

@Test func toysProbeHearsThatThrushTakesPNGsForPlaceholdersAndNotRawPixels() {
    var images = Terminal.Images(), changed = false
    func answer(_ payload: String) -> String {
        String(decoding: images.perform(Array(payload.utf8), alternate: false, changed: &changed), as: UTF8.self)
    }
    let probe = "i=31,a=q,t=d,f=100;iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR42mNgAAAAAgAB5Sfe/AAAAABJRU5ErkJggg=="
    #expect(answer(probe) == e + "_Gi=31;OK" + e + "\\")
    #expect(answer("a=q,i=32,e=T,U=1") == e + "_Gi=32,e=T,U=1;OK" + e + "\\")
    #expect(answer("i=31,s=1,v=1,a=q,t=d,f=24;AAAA").hasPrefix(e + "_Gi=31;EINVAL:"))
    // A query keeps nothing.
    #expect(images.kept.isEmpty && !changed)

    // Toy's whole probe hears both answers and a cell's pixels before DA1 ends it, and nothing prints. A headless
    // terminal doesn't know a cell's pixels, and a new shell keeps them.
    var terminal = Terminal(size: .init(columns: 10, rows: 2))
    func reply(_ text: String) -> String { String(decoding: terminal.write(Array(text.utf8)), as: UTF8.self) }
    let burst = e + "_G" + probe + e + "\\" + e + "_Ga=q,i=32,e=T,U=1" + e + "\\" + e + "[16t" + e + "[c"
    let answers = e + "_Gi=31;OK" + e + "\\" + e + "_Gi=32,e=T,U=1;OK" + e + "\\"
    #expect(reply(burst) == answers + e + "[?1;2c")
    terminal.cellPixels = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (0, 0, 0, 0), advance: 7.8,
                                      ascent: 12, xHeight: 6, ascender: 9.5).cellPixels
    #expect(reply(burst) == answers + e + "[6;34;16t" + e + "[?1;2c")
    #expect(terminal.cursorColumn == 0 && terminal.cursorRow == 0)
    terminal.startNewShell(at: .init(columns: 10, rows: 2))
    #expect(reply(e + "[16t" + e + "[14t" + e + "[18t" + e + "[22;2t") == e + "[6;34;16t")
}

@Test func commandsAnswerWhatKeepsThemFromWorkingUnlessTheyHaveNoIdOrAreQuiet() {
    var images = Terminal.Images(), changed = false
    func answer(_ keys: String, _ png: [UInt8] = png(1, 1)) -> String {
        let payload = Array((keys + ";" + base64(png)).utf8)
        return String(decoding: images.perform(payload, alternate: false, changed: &changed), as: UTF8.self)
    }
    func heard(_ message: String) -> String { e + "_Gi=5;" + message + e + "\\" }
    #expect(answer("a=T,U=1,f=100,i=5,c=1,r=1") == heard("OK"))
    #expect(answer("a=T,U=1,f=100,i=5,c=1,r=1,q=1") == "")
    #expect(answer("a=T,U=1,f=100,i=5,c=1,r=1,q=1", [1, 2, 3]) == heard("EBADPNG:not a PNG"))
    #expect(answer("a=T,U=1,f=100,i=5,c=1,r=1,q=2", [1, 2, 3]) == "")
    #expect(answer("a=T,U=1,f=100,c=1,r=1", [1, 2, 3]) == "")
    #expect(answer("a=T,f=100,i=5,c=1,r=1") == heard("EINVAL:only Unicode placeholders"))
    #expect(answer("a=T,U=1,i=5,c=1,r=1") == heard("EINVAL:only PNG"))
    #expect(answer("a=T,U=1,f=100,i=5,c=0,r=1") == heard("EINVAL:an id, columns and rows are needed"))
    #expect(answer("a=T,U=1,f=100,i=5,c=1,r=1,o=z") == heard("EINVAL:unsupported key"))
    #expect(answer("a=p,i=5") == heard("EINVAL:unsupported action"))
    #expect(answer("a=d,d=A,i=5") == heard("EINVAL:unsupported deletion"))
    let notBase64 = String(decoding: images.perform(Array("a=T,U=1,f=100,i=5,c=1,r=1;i*==".utf8), alternate: false,
                                                    changed: &changed), as: UTF8.self)
    #expect(notBase64 == heard("EINVAL:not base64"))
    #expect(images.kept.count == 1 && images.image(5, alternate: false)?.png == png(1, 1))
}

@Test func anImageToySendsInChunksStaysForItsPlaceholdersUntilToyDeletesIt() {
    var terminal = Terminal(size: .init(columns: 10, rows: 3))
    let picture = png(64, 32, more: 10_000, fill: 7)
    let generation = terminal.generation
    // An id takes all 32 bits, even where `Int` has only 32.
    #expect(terminal.write(transmission(picture, id: .max, columns: 4, rows: 2).utf8).isEmpty)
    let image = terminal.image(.max)
    #expect(image?.png == picture && image?.width == 64 && image?.height == 32)
    #expect(image?.columns == 4 && image?.rows == 2 && terminal.generation != generation)
    #expect(terminal.cursorColumn == 0 && terminal.cursorRow == 0)

    let sent = terminal.generation
    _ = terminal.write(deletion(of: .max).utf8)
    #expect(terminal.image(.max) == nil && terminal.generation != sent)
}

@Test func onlyAnotherCommandEndsAnUploadAndAFeatureQueryLeavesItArriving() {
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    let chunks = transmission(png(2, 2, more: 30), id: 9, columns: 1, rows: 1, chunk: 16)
        .split(separator: e + "\\", omittingEmptySubsequences: true).map { String($0) + e + "\\" }
    #expect(chunks.count > 2)
    _ = terminal.write((chunks[0] + e + "_Ga=q,i=32,e=T,U=1" + e + "\\" + chunks.dropFirst().joined()).utf8)
    #expect(terminal.image(9)?.png == png(2, 2, more: 30))

    _ = terminal.write((deletion(of: 9) + chunks[0] + deletion(of: 4) + chunks.dropFirst().joined()).utf8)
    #expect(terminal.image(9) == nil && terminal.images.upload == nil)
}

@Test func theOldestImageGoesFirstWhenTheirPixelsWouldPassTheCapAndOneTooLargeGoesNowhere() {
    var images = Terminal.Images(), changed = false
    // Each is 2,048 pixels square, 16 MiB decoded, so four fill the 64 MiB cap.
    func send(_ id: UInt32, _ width: Int = 2048, _ height: Int = 2048, alternate: Bool = false) -> String {
        let payload = Array("a=T,U=1,f=100,i=\(id),c=1,r=1;\(base64(png(width, height)))".utf8)
        return String(decoding: images.perform(payload, alternate: alternate, changed: &changed), as: UTF8.self)
    }
    for id: UInt32 in 1...5 { _ = send(id) }
    #expect(normal(images) == [2, 3, 4, 5])
    // Sending an id again makes it the newest.
    _ = send(3)
    _ = send(6)
    _ = send(7)
    #expect(normal(images) == [5, 3, 6, 7])
    #expect(send(8, 10_001, 1).hasSuffix(";ENOSPC:too large" + e + "\\"))
    #expect(send(8, 4097, 4096).hasSuffix(";ENOSPC:too large" + e + "\\"))
    #expect(normal(images) == [5, 3, 6, 7])
    // The normal buffer's images arrived before any in the alternate one.
    _ = send(9, alternate: true)
    #expect(normal(images) == [3, 6, 7] && images.kept.last?.id == 9 && images.kept.last?.alternate == true)
}

@Test func eachBufferKeepsItsOwnImagesTheAlternatesGoWithItAndRISDropsThemAll() {
    var terminal = Terminal(size: .init(columns: 4, rows: 2))
    _ = terminal.write(transmission(png(1, 1), id: 1, columns: 1, rows: 1).utf8)
    _ = terminal.write((e + "[?1049h" + transmission(png(2, 2), id: 2, columns: 1, rows: 1)).utf8)
    #expect(terminal.image(1) == nil && terminal.image(2) != nil)
    _ = terminal.write((e + "[?1049l").utf8)
    #expect(terminal.image(1) != nil && terminal.image(2) == nil && !terminal.images.kept.contains(where: \.alternate))
    _ = terminal.write((e + "c").utf8)
    #expect(terminal.image(1) == nil && terminal.images.kept.isEmpty)
}

@Test func anyOtherAPCPrintsNothing() {
    var terminal = Terminal(size: .init(columns: 8, rows: 1))
    _ = terminal.write((e + "_Xhello" + e + "\\ok" + e + "_" + e + "\\!").utf8)
    #expect(terminal.text(in: Selection(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 7)) == "ok!")
}

@Test func aReplayCarriesEachBuffersImagesAndTheUploadStillArrivingFromAnyByte() {
    let normal = transmission(png(4, 2, more: 20, fill: 1), id: 0x123456, columns: 2, rows: 1)
    let alternate = transmission(png(3, 3, more: 20, fill: 2), id: 7, columns: 1, rows: 1)
    let arriving = Array(transmission(png(2, 2, more: 30, fill: 3), id: 8, columns: 1, rows: 1, chunk: 16).utf8)
    let start = Array((normal + ink + placeholder(0) + placeholder() + e + "[?1049h" + alternate).utf8)
    for split in 0...arriving.count {
        var before = Terminal(size: .init(columns: 4, rows: 2))
        _ = before.write(start + arriving[..<split])
        var resumed = Terminal(size: before.size)
        #expect(resumed.write(before.replay()).isEmpty)
        #expect(held(resumed) == held(before))
        _ = before.write(arriving[split...])
        _ = resumed.write(arriving[split...])
        #expect(held(resumed) == held(before) && resumed.image(8) != nil)
        _ = before.write((e + "[?1049l").utf8)
        _ = resumed.write((e + "[?1049l").utf8)
        #expect(held(resumed) == held(before) && resumed.image(0x123456) != nil && !resumed.images.kept.contains(where: \.alternate))
        let (a, b) = (before.snapshot(), resumed.snapshot())
        #expect((0..<4).allSatisfy { a.rows[0][$0] == b.rows[0][$0] })
    }
}

@Test func theMarksANumberCountsAreKittysList() {
    #expect(Placeholder.marks.count == 297 && Placeholder.marks.last == 0x1D244)
    #expect(marks.indices.allSatisfy { Placeholder.number(of: marks[$0]) == $0 })
    #expect(Placeholder.number(of: 0x0306) == nil && Placeholder.number(of: 0x41) == nil)
}

@Test func copyAndFindReadAPlaceholderAsASpace() {
    var terminal = Terminal(size: .init(columns: 8, rows: 1))
    _ = terminal.write((ink + placeholder(0, 0) + placeholder() + e + "[0mab" + ink + placeholder(0, 2)).utf8)
    #expect(terminal.text(in: Selection(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 7)) == "  ab ")
    var matches: [Selection] = []
    terminal.appendMatches(of: [0x20, 0x61], foldingCase: false, from: .init(row: 0, column: 0), to: &matches)
    #expect(matches == [Selection(anchorRow: 0, anchorColumn: 1, headRow: 0, headColumn: 2)])
}

// MARK: Frames

private let metrics = GridMetrics(scale: 2, pointSize: 13, lineHeight: 1.3, padding: (5, 6, 4, 6), advance: 7.8,
                                  ascent: 12, xHeight: 6, ascender: 9.5)

private func draw(_ builder: inout RowBuilder, _ terminal: Terminal, selection: Selection? = nil) -> Viewport.Frame {
    let canvas = metrics.canvas(for: terminal.size)
    return builder.frame(terminal.rows, of: terminal, cursorRow: terminal.cursorRow, width: canvas.width,
                         height: canvas.height, metrics: metrics, theme: .dark, selection: selection)
}

/// Each row's image quads, as the image, its left and right edges in columns, and its place in the box in pixels.
/// A row an earlier frame built draws the quads a renderer `kept` for it.
private func tiles(_ frame: Viewport.Frame, kept: [UInt32: [Quad]] = [:]) -> [[String]] {
    func column(_ x: Float) -> Int { (0...200).first { metrics.x($0) == x } ?? -1 }
    return frame.rows.map { row in
        (row.quads ?? kept[row.id] ?? []).filter { $0.material == Material.image }.map {
            "\(String($0.glyph, radix: 16)) \(column($0.x))..<\(column($0.x + $0.width)) at \($0.paint & 0xffff),\($0.paint >> 16)"
                + ($0.effects == Effect.dim ? " dim" : "")
        }
    }
}

@Test func placeholdersTakeTheirRowColumnAndHighByteFromTheOneBeforeAsKittySpecifies() {
    var terminal = Terminal(size: .init(columns: 8, rows: 4))
    // A row's first placeholder names its row, and the rest take theirs and count the columns on.
    _ = terminal.write((ink + placeholder(0) + placeholder() + placeholder() + "\r\n").utf8)
    _ = terminal.write((placeholder(1) + placeholder() + placeholder() + "\r\n").utf8)
    // The third mark gives the id its high byte, and those after take it.
    _ = terminal.write((placeholder(0, 0, 5) + placeholder() + "\r\n").utf8)
    // A column that doesn't follow starts again, and the default color names no image.
    _ = terminal.write((placeholder(0, 2) + placeholder(0, 0) + e + "[39m" + placeholder(0, 1)).utf8)
    let frame = { var builder = RowBuilder(); return draw(&builder, terminal) }()
    #expect(tiles(frame) == [
        ["123456 0..<3 at 0,0"],
        ["123456 0..<3 at 0,\(metrics.rowHeightPixels)"],
        ["5123456 0..<2 at 0,0"],
        ["123456 0..<1 at \(Int(metrics.x(0) - metrics.x(-2))),0", "123456 1..<2 at 0,0"],
    ])
}

@Test func aRowsImagesDrawLastAndASelectionDimsItsPart() throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 1))
    _ = terminal.write((e + "[41mx" + ink + placeholder(0) + placeholder() + placeholder() + placeholder() + e + "[0my").utf8)
    var builder = RowBuilder()
    let row = try #require(draw(&builder, terminal).rows.first?.quads)
    let first = try #require(row.firstIndex { $0.material == Material.image })
    #expect(row[first...].allSatisfy { $0.material == Material.image } && row.count - first == 1)
    #expect(row[..<first].contains { $0.material == Material.glyph })

    let selected = draw(&builder, terminal, selection: Selection(anchorRow: 0, anchorColumn: 2, headRow: 0, headColumn: 3))
    #expect(tiles(selected) == [["123456 1..<2 at 0,0", "123456 2..<4 at \(Int(metrics.x(2) - metrics.x(1))),0 dim",
                                  "123456 4..<5 at \(Int(metrics.x(4) - metrics.x(1))),0"]])
}

@Test func aFrameListsItsImagesFittedToTheirBoxesWithAPNGOnlyWhenTheRendererLacksIt() throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    let picture = png(100, 50, more: 8)
    _ = terminal.write((transmission(picture, id: 0x123456, columns: 4, rows: 2) + ink + placeholder(0) + "\r\n"
                        + placeholder(1)).utf8)
    var builder = RowBuilder()
    let first = try #require(draw(&builder, terminal).images.first)
    // The box is 62 × 68 pixels, so the picture fits its width and centers in its height.
    let box = (width: Int((4 * metrics.advancePixels).rounded()), height: 2 * metrics.rowHeightPixels)
    #expect(box == (62, 68))
    #expect((first.id, first.x, first.y, first.width, first.height) == (0x123456, 0, 18, 62, 31))
    // It draws smaller than its PNG, so its texture decodes at the size it draws.
    #expect((first.textureWidth, first.textureHeight) == (62, 31))
    #expect(first.png == picture && first.version == terminal.image(0x123456)?.version)
    #expect(draw(&builder, terminal).images.map(\.png) == [nil])

    // A new picture for the id draws without building its rows again.
    let replaced = png(50, 50, more: 8)
    _ = terminal.write(transmission(replaced, id: 0x123456, columns: 4, rows: 2).utf8)
    let next = draw(&builder, terminal)
    #expect(next.rowsBuilt == 0 && next.images.map(\.png) == [replaced] && next.images.first?.version != first.version)
    let fitted = try #require(next.images.first)
    #expect((fitted.x, fitted.y, fitted.width, fitted.height) == (0, 3, 62, 62))
    // It draws larger than its PNG, so its texture decodes at the PNG's own size, and the renderer stretches it.
    #expect((fitted.textureWidth, fitted.textureHeight) == (50, 50))

    // A renderer that starts over takes its PNG again.
    builder.reset()
    #expect(draw(&builder, terminal).images.map(\.png) == [replaced])
    // An image no placeholder shows stays listed, so the renderer keeps its texture for when one does.
    var empty = terminal
    _ = empty.write((e + "[2J").utf8)
    #expect(draw(&builder, empty).images.map(\.png) == [nil])
    #expect(draw(&builder, terminal).images.map(\.png) == [nil])
    // Placeholders of an image the terminal doesn't hold list nothing.
    _ = terminal.write(deletion(of: 0x123456).utf8)
    #expect(draw(&builder, terminal).images.isEmpty)
}

@Test func aFrameCarriesAnImagesPNGAsItArrivesAndListsItWhileTheAlternateBufferCoversIt() {
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    var builder = RowBuilder()
    func listed() -> [String] {
        draw(&builder, terminal).images.map {
            "\($0.id)\($0.alternate ? " alternate" : "") \($0.version) " + ($0.png == nil ? "kept" : "PNG")
        }
    }
    // The renderer decodes an image as soon as it arrives, before any placeholder shows it.
    _ = terminal.write(transmission(png(4, 4), id: 1, columns: 2, rows: 1).utf8)
    let shell = terminal.image(1)!.version
    #expect(listed() == ["1 \(shell) PNG"])
    _ = terminal.write(("\u{1b}[38;5;1m" + placeholder(0) + placeholder() + e + "[0m").utf8)
    #expect(listed() == ["1 \(shell) kept"])

    // A program in the alternate buffer covers it, and the frame lists the program's images too. Where it uses the
    // same id, the frame lists its image, which its placeholders draw, as the alternate buffer's, so the renderer
    // doesn't draw the shell's picture for it until it decodes.
    _ = terminal.write((e + "[?1049h" + transmission(png(2, 2), id: 2, columns: 1, rows: 1)).utf8)
    let other = terminal.image(2)!.version
    #expect(listed() == ["1 \(shell) kept", "2 alternate \(other) PNG"])
    _ = terminal.write(transmission(png(3, 3), id: 1, columns: 1, rows: 1).utf8)
    let covering = terminal.image(1)!.version
    #expect(listed() == ["2 alternate \(other) kept", "1 alternate \(covering) PNG"])

    // Its images go with it, and the shell's comes back with its PNG, as the normal buffer's.
    _ = terminal.write((e + "[?1049l").utf8)
    #expect(listed() == ["1 \(shell) PNG"])
}

@Test func anImagesTilesScrollIntoHistoryAndComeBackOutAtTheirRows() throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    _ = terminal.write((transmission(png(100, 50, more: 8), id: 0x123456, columns: 2, rows: 2) + ink + placeholder(0)
                        + placeholder() + "\r\n" + placeholder(1) + placeholder() + e + "[0m").utf8)
    // Lines after the box push its rows and one more into history.
    _ = terminal.write("\r\n1\r\n2\r\n3\r\n4".utf8)
    var viewport = Viewport()
    let canvas = metrics.canvas(for: terminal.size)
    viewport.layout(height: canvas.height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    // A renderer keeps each row's quads by its id, and draws them again for a row an earlier frame built.
    var kept: [UInt32: [Quad]] = [:]
    // Each frame lists the image, and only the first carries its PNG, so the renderer has its texture before it
    // scrolls back into view and keeps it while it scrolls away again.
    func shown() throws -> (tiles: [[String]], pngs: [Bool]) {
        let next = viewport.frame(width: canvas.width, height: canvas.height, theme: .dark)
        let frame = try #require(next)
        for row in frame.rows { kept[row.id] = row.quads ?? kept[row.id] }
        return (tiles(frame, kept: kept), frame.images.map { $0.png != nil })
    }
    let first = ["123456 0..<2 at 0,0"], second = ["123456 0..<2 at 0,\(metrics.rowHeightPixels)"]
    #expect(try shown() == ([[], [], []], [true]))

    // Scrolled back, the box shows on the rows it left, and a row further on, its top half is above the canvas.
    _ = viewport.scroll(by: -3 * viewport.rowHeight)
    #expect(try shown() == ([first, second, []], [false]))
    _ = viewport.scroll(by: viewport.rowHeight)
    #expect(try shown() == ([second, [], []], [false]))
    _ = viewport.scroll(by: 2 * viewport.rowHeight)
    #expect(try shown() == ([[], [], []], [false]))
    _ = viewport.scroll(by: -3 * viewport.rowHeight)
    #expect(try shown() == ([first, second, []], [false]))

    // A taller screen pulls the rows out of history, and the box with them.
    terminal.resize(to: .init(columns: 8, rows: 6))
    var builder = RowBuilder()
    #expect(tiles(draw(&builder, terminal)) == [first, second, [], [], [], []])
}
