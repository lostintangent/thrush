import ImageIO
import Metal
import SwiftUI
import Testing
@testable import ThrushCore
import ThrushFixtures
@testable import Thrush

// Backing-pixel edges at 2× from the default type advance and padding. Keep these
// independent of GridMetrics so translating the whole grid cannot pass this test.
private enum Probe {
    #if os(macOS)
    static let edges = [24, 40, 56, 72, 88, 104, 120, 137, 153]
    static let top = 20
    static let height = 33
    #else
    static let edges = [20, 36, 52, 68, 84, 100, 116, 133, 149]
    static let top = 16
    static let height = 36
    #endif
    /// The first pixel row of an underline, from SF Mono's underline position below a 26-pixel baseline.
    static let underline = 28
    static let canvasWidth = 256
    static let canvasHeight = 160
}

/// A frame the GPU is drawing, whose pixels wait for it to finish.
private final class Pixels {
    let width: Int
    let rowsPrepared: Int
    let uploads: Int
    private let commands: any MTLCommandBuffer
    private let memory: any MTLBuffer
    lazy var bytes: [UInt8] = {
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        return Array(UnsafeRawBufferPointer(start: memory.contents(), count: memory.length))
    }()

    init(width: Int, rowsPrepared: Int, uploads: Int, commands: any MTLCommandBuffer, memory: any MTLBuffer) {
        (self.width, self.rowsPrepared, self.uploads) = (width, rowsPrepared, uploads)
        (self.commands, self.memory) = (commands, memory)
    }

    subscript(x: Int, y: Int) -> UInt32 {
        // The drawable's .bgra8Unorm layout.
        let i = (y * width + x) * 4
        return UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i])
    }

    func colors(in columns: Range<Int>, row: Int = 0) -> Set<UInt32> {
        let y = Probe.top + row * Probe.height
        return Set((y..<(y + Probe.height)).flatMap { y in
            (Probe.edges[columns.lowerBound]..<Probe.edges[columns.upperBound]).map { x in self[x, y] }
        })
    }
}

/// A viewport of the terminal on the canvas its grid needs.
private func viewport(_ terminal: Terminal, metrics: GridMetrics = .init(scale: 2)) -> Viewport {
    var viewport = Viewport()
    viewport.layout(height: metrics.canvas(for: terminal.size).height, metrics: metrics, inset: 0)
    viewport.display(terminal.snapshot())
    return viewport
}

/// A view drawing offscreen, with the rows its viewport keeps. A viewport starts its rows over when it shows another
/// terminal, so each terminal draws with a host of its own.
@MainActor
private final class OffscreenTerminal {
    let device: any MTLDevice
    let renderer: MetalRenderer
    let view: TerminalMetalView
    /// What the view's viewport keeps for its renderer.
    var rows = RowBuilder()
    /// The family the last frame drew in. Like the view, the host starts over when it changes.
    var fontFamily: String?

    init() async throws {
        device = try #require(MTLCreateSystemDefaultDevice())
        let program = try await ShaderPipelines.shared.pipeline(for: device)
        renderer = try MetalRenderer(device: device, pipeline: program)
        view = TerminalMetalView(frame: .zero, device: device)
    }

    func draw(_ terminal: Terminal?, theme: TerminalTheme, metrics: GridMetrics = .init(scale: 2),
              width: Int = Probe.canvasWidth, height: Int = Probe.canvasHeight, part: Int = 0, selection: Selection? = nil,
              links: [RowLinks] = [], matches: [Selection] = [], currentMatch: Selection? = nil,
              showsCursor: Bool = true, focused: Bool = true, at time: Double = 0, cursorBlinks: Bool = false,
              reducesMotion: Bool = false, background: Terminal.RGB? = nil, fontFamily: String? = nil,
              drawable: (width: Int, height: Int)? = nil) throws -> Pixels {
        view.theme = theme
        if fontFamily != self.fontFamily {
            self.fontFamily = fontFamily
            renderer.discardResources()
        }
        let target = drawable ?? (width, height)
        // A frame whose glyphs the atlas couldn't hold draws again on the page it started over, as in the view.
        while true {
            if renderer.startedOver { rows.reset() }
            // Like the viewport, a frame with nothing to show stops the blinks.
            if terminal == nil { rows.stopBlinking() }
            let frame = terminal.map {
                rows.frame($0.rows, of: $0, cursorRow: $0.cursorRow, width: width, height: height, metrics: metrics, theme: view.resolvedTheme, part: part,
                          selection: selection, links: links, matches: matches, currentMatch: currentMatch,
                          showsCursor: showsCursor, focused: focused, at: time,
                          cursorBlinks: cursorBlinks, reducesMotion: reducesMotion)
            }
            if let pixels = try encode(frame, keys: rows.key, metrics: metrics, width: target.width,
                                       height: target.height, background: background) { return pixels }
        }
    }

    /// Draws what `viewport` shows on a canvas `width` × `height` pixels, with what plays over its rows.
    func draw(_ viewport: inout Viewport, theme: TerminalTheme, accent: Terminal.RGB? = nil,
              width: Int = Probe.canvasWidth, height: Int = Probe.canvasHeight, at time: Double = 0) throws -> Pixels {
        view.theme = theme
        if renderer.startedOver { viewport.rows.reset() }
        let frame = viewport.frame(width: width, height: height, theme: view.resolvedTheme, accent: accent, at: time)
        return try #require(try encode(frame, keys: viewport.rows.key, metrics: viewport.metrics!, width: width, height: height))
    }

    /// Draws `frame`, whose glyphs the atlas holds.
    func render(_ frame: Viewport.Frame?, background: Terminal.RGB? = nil) throws -> Pixels {
        try #require(try encode(frame, keys: rows.key, metrics: .init(scale: 2), width: Probe.canvasWidth,
                                height: Probe.canvasHeight, background: background))
    }

    /// Draws `frame` on a drawable `width` × `height` pixels cleared to `background`, or to the view's own color. It
    /// returns nil when the atlas started over instead.
    private func encode(_ frame: Viewport.Frame?, keys: (UInt32) -> GlyphKey, metrics: GridMetrics, width: Int,
                        height: Int, background: Terminal.RGB? = nil) throws -> Pixels? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width,
                                                                 height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .renderTarget
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        let attachment = try #require(pass.colorAttachments[0])
        attachment.texture = target
        attachment.loadAction = .clear
        attachment.storeAction = .store
        attachment.clearColor = background.map {
            MTLClearColor(red: Double($0.red) / 255, green: Double($0.green) / 255, blue: Double($0.blue) / 255, alpha: 1)
        } ?? view.clearColor
        guard let (buffer, uploads) = try renderer.encode(frame, keys: keys, metrics: metrics,
                                                          fontFamily: fontFamily, pass: pass) else { return nil }

        let size = width * height * 4
        let memory = try #require(device.makeBuffer(length: size, options: .storageModeShared))
        let blit = try #require(buffer.makeBlitCommandEncoder())
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: memory, destinationOffset: 0, destinationBytesPerRow: width * 4,
                  destinationBytesPerImage: size)
        blit.endEncoding()
        buffer.commit()
        return Pixels(width: width, rowsPrepared: frame?.rowsBuilt ?? 0, uploads: uploads, commands: buffer, memory: memory)
    }

    /// Waits until the texture of an image the renderer is decoding is ready.
    func imageReady() async {
        await withCheckedContinuation { ready in
            renderer.imageReady = { [renderer] in
                renderer.imageReady = nil
                ready.resume()
            }
        }
    }
}

private func pack(_ color: Terminal.RGB) -> UInt32 {
    UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
}

private let escape = "\u{1b}["

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func wideningADrawableRevealsTheRestOfACachedRow() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lABCDEFGZ").utf8)
    let snapshot = terminal.snapshot()
    let narrow = try host.draw(snapshot, theme: .dark, width: 128)
    #expect(narrow.colors(in: 0..<1).contains(0xe3eaf0))
    let wide = try host.draw(snapshot, theme: .dark)
    #expect(wide.colors(in: 7..<8).contains(0xe3eaf0))
    #expect(try host.draw(snapshot, theme: .dark).rowsPrepared == 0)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func newMetricsRasterizeEveryGlyphAgain() async throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lAb─" + escape + "1mAb").utf8)
    let snapshot = terminal.snapshot()
    let host = try await OffscreenTerminal()
    // A size no other test draws at, so no other renderer has filled these atlases.
    let metrics = GridMetrics(scale: 2, pointSize: 17), sharper = GridMetrics(scale: 3, pointSize: 17)
    let first = try host.draw(snapshot, theme: .dark, metrics: metrics)
    // Without discarding its resources first, as a view does when its font or scale changes.
    let changed = try host.draw(snapshot, theme: .dark, metrics: sharper)
    let fresh = try await OffscreenTerminal().draw(snapshot, theme: .dark, metrics: sharper)
    #expect(first.uploads == 5 && changed.uploads == 5)
    #expect(changed.bytes == fresh.bytes)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aBlankFrameAtOtherMetricsStartsTheRowsOver() async throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lAb─").utf8)
    let snapshot = terminal.snapshot()
    let host = try await OffscreenTerminal()
    let first = try host.draw(snapshot, theme: .dark)
    // The renderer drops its glyphs for the new metrics while the rows that draw nothing keep theirs.
    _ = try host.draw(nil, theme: .dark, metrics: GridMetrics(scale: 3))
    let again = try host.draw(snapshot, theme: .dark)
    #expect(again.rowsPrepared == first.rowsPrepared)
    #expect(again.bytes == first.bytes)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aFontFamilyDrawsInItsOwnFacesAndOneItCantUseDrawsTheSystemFont() async throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lAb0l" + escape + "1mAb").utf8)
    let snapshot = terminal.snapshot()
    // A size no other test draws at, so no other renderer has filled these atlases.
    let system = GridMetrics(scale: 2, pointSize: 19), menlo = GridMetrics(scale: 2, fontFamily: "Menlo", pointSize: 19)
    #expect(CTFontCopyPostScriptName(GridMetrics.font(family: "Menlo", size: 19, bold: true)) as String == "Menlo-Bold")
    // The system font's view holds its atlas while the other view draws.
    let systemView = try await OffscreenTerminal(), host = try await OffscreenTerminal()
    let systemDrawing = try systemView.draw(snapshot, theme: .dark, metrics: system)
    // Each family keeps its own atlas, so drawing Menlo rasterizes every glyph in it.
    let menloDrawing = try host.draw(snapshot, theme: .dark, metrics: menlo, fontFamily: "Menlo")
    #expect(systemDrawing.uploads == 6 && menloDrawing.uploads == 6)
    #expect(menloDrawing.bytes != systemDrawing.bytes)
    // A family that measures as another does, as a patched copy of a font does, still draws its own glyphs.
    #expect(try host.draw(snapshot, theme: .dark, metrics: system, fontFamily: "Menlo").uploads == 6)
    // One family isn't installed, and the other can't draw the digit and letter the grid is measured by.
    for family in ["No Such Mono", "Geeza Pro"] {
        let fallback = GridMetrics(scale: 2, fontFamily: family, pointSize: 19)
        #expect(fallback == system)
        #expect(try host.draw(snapshot, theme: .dark, metrics: fallback, fontFamily: family).bytes == systemDrawing.bytes)
    }
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func rowsDrawPartWayUpAndClipAtThePadding() async throws {
    let host = try await OffscreenTerminal()
    // Five rows of different backgrounds, for a canvas where three whole rows fit.
    let fills: [UInt32] = [0x400000, 0x004000, 0x000040, 0x404000, 0x004040]
    func screen(rows: Int) -> Terminal {
        var terminal = Terminal(size: .init(columns: 8, rows: rows))
        var output = ""
        for (row, fill) in fills.prefix(rows).enumerated() {
            output += escape + "\(row + 1);1H" + escape + "48;2;\(fill >> 16);\(fill >> 8 & 255);\(fill & 255)m "
        }
        _ = terminal.write(output.utf8)
        return terminal.snapshot()
    }
    let x = Probe.edges[0] + 1
    let clip = Probe.top..<(Probe.canvasHeight - Probe.top)
    func expectRows(_ pixels: Pixels, part: Int, rows: Int) {
        for y in 0..<Probe.canvasHeight {
            let row = (y - Probe.top + part) / Probe.height
            let expected = clip.contains(y) && row < rows ? fills[row] : 0x131d27
            #expect(pixels[x, y] == expected, "Pixel row \(y) at part \(part)")
        }
    }

    // Live, the strip under the last whole row stays background.
    expectRows(try await OffscreenTerminal().draw(screen(rows: 3), theme: .dark), part: 0, rows: 3)
    // Reading, the next row fills that strip and stops at the padding.
    let reading = screen(rows: 5)
    let rest = try host.draw(reading, theme: .dark)
    expectRows(rest, part: 0, rows: 5)
    #expect(rest.rowsPrepared == 4)
    // Rows move up by whole pixels, the padding stays clear, and only the row that enters is built.
    // The cursor in that row moves with it.
    let scrolled = try host.draw(reading, theme: .dark, part: 20)
    expectRows(scrolled, part: 20, rows: 5)
    #expect(scrolled.rowsPrepared == 1)
    #expect(scrolled[Probe.edges[1] + 1, clip.upperBound - 1] == 0xfd9a01)
}

#if os(macOS)
/// Text carries the ink an app's own text does, as Core Text smooths it onto an opaque view, within 1% in both themes
/// at either scale, in regular, bold at the font's bold weight and an ANSI color. The ink is how far each pixel goes
/// from the background to the text's color, summed.
@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func textCarriesTheInkOfAnAppsOwnText() async throws {
    let lines = ["The quick brown fox jumps over the lazy dog 0123456789", "~/src main $ git log --oneline -3 | cat -A"]
    let styles: [(name: String, pen: String, weight: NSFont.Weight, ansi: Int?)] = [
        ("Regular", "", .regular, nil), ("Bold", "\u{1B}[1m", .bold, nil), ("Red", "\u{1B}[31m", .regular, 1),
    ]
    for scale in [1.0, 2.0] {
        let metrics = GridMetrics(scale: scale)
        let (width, height) = (Int(480 * scale), Int(64 * scale))
        for theme in [TerminalTheme.dark, .light] {
            for style in styles {
                let background = theme.palette.background
                let foreground = style.ansi.map { theme.palette.ansi[$0] } ?? theme.palette.foreground
                func color(_ color: Terminal.RGB) -> CGColor {
                    CGColor(srgbRed: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255,
                            blue: CGFloat(color.blue) / 255, alpha: 1)
                }
                /// The ink of BGRA pixels.
                func ink(_ bytes: [UInt8]) -> Double {
                    let ends = [(foreground.blue, background.blue), (foreground.green, background.green),
                                (foreground.red, background.red)].map { (Double($0), Double($1)) }
                    return stride(from: 0, to: bytes.count, by: 4).reduce(0) { sum, pixel in
                        sum + ends.enumerated().reduce(0) { sum, end in
                            let (channel, (to, from)) = end
                            return sum + min(1, max(0, (Double(bytes[pixel + channel]) - from) / (to - from))) / 3
                        }
                    }
                }
                var terminal = Terminal(size: .init(columns: 56, rows: 2))
                _ = terminal.write((style.pen + lines.joined(separator: "\r\n")).utf8)
                // A renderer keeps the rows it drew for one terminal.
                let drawn = try await OffscreenTerminal().draw(terminal.snapshot(), theme: theme, metrics: metrics,
                                                                width: width, height: height, showsCursor: false)
                var own = [UInt8](repeating: 0, count: width * height * 4)
                try own.withUnsafeMutableBytes { bytes in
                    let context = try #require(CGContext(
                        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
                    context.setFillColor(color(background))
                    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    context.setShouldSmoothFonts(true)
                    context.scaleBy(x: scale, y: scale)
                    context.setFillColor(color(foreground))
                    let attributes: [NSAttributedString.Key: Any] = [
                        .font: NSFont.monospacedSystemFont(ofSize: metrics.pointSize, weight: style.weight),
                        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                    ]
                    for (index, line) in lines.enumerated() {
                        context.textPosition = CGPoint(x: 12, y: 40 - Double(index) * 18)
                        CTLineDraw(CTLineCreateWithAttributedString(
                            NSAttributedString(string: line, attributes: attributes)), context)
                    }
                }
                let change = ink(drawn.bytes) / ink(own) - 1
                #expect(abs(change) < 0.01, """
                    \(style.name) text in the \(theme == .dark ? "dark" : "light") theme at \(scale)× is \
                    \(change * 100)% off
                    """)
            }
        }
    }
}
#endif

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func dimInkMaintainsContrastOnCodexComposerBackgrounds() async throws {
    // Foreground and composer background bytes from the dark and light themes.
    // Expected glyph interiors use 70% foreground and 30% background in the UNORM target.
    let cases: [(TerminalTheme, String, UInt32, UInt32, UInt32)] = [
        (.dark, "47;56;64", 0x2f3840, 0xe3eaf0, 0xadb5bb),
        (.light, "240;242;243", 0xf0f2f3, 0x233442, 0x616d77),
    ]
    func channels(_ color: UInt32) -> [Int] {
        [Int(color >> 16), Int(color >> 8 & 255), Int(color & 255)]
    }
    func luminance(_ color: UInt32) -> Double {
        let linear = channels(color).map {
            let value = Double($0) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    for (theme, sgrBackground, background, foreground, expectedDim) in cases {
        let host = try await OffscreenTerminal()
        var terminal = Terminal(size: .init(columns: 8, rows: 2))
        _ = terminal.write((escape + "?25l" + escape + "48;2;" + sgrBackground + "mH").utf8)
        let normal = try host.draw(terminal.snapshot(), theme: theme)
        // Locate a fully covered stem in the undimmed H, then sample the same pixel.
        let stem = try #require((Probe.top..<(Probe.top + Probe.height)).compactMap { y in
            (Probe.edges[0]..<Probe.edges[1]).first { normal[$0, y] == foreground }.map { ($0, y) }
        }.first)
        _ = terminal.write((escape + "H" + escape + "2mH").utf8)
        let dim = try host.draw(terminal.snapshot(), theme: theme)
        let ink = dim[stem.0, stem.1]
        let fill = dim[Probe.edges[0], Probe.top]
        #expect(fill == background)
        // Fixed-function blend precision can shift a channel by one code value.
        #expect(zip(channels(ink), channels(expectedDim)).allSatisfy { abs($0 - $1) <= 1 })
        let a = luminance(ink), b = luminance(fill)
        let contrast = (max(a, b) + 0.05) / (min(a, b) + 0.05)
        #expect(contrast >= 4.5, "Measured ink \(channels(ink)) on \(channels(fill))")
    }
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func livePaletteChangesRecolorCachedRows() async throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    // The first row includes direct RGB and a color-cube index. The next two rows
    // put each customizable ANSI background through the shader and into the readback.
    var output = "H" + escape + "41m " + escape + "48;2;22;53;84m " + escape + "48;5;196m "
    for index in 0..<16 {
        if index.isMultiple(of: 8) { output += escape + "\(2 + index / 8);1H" }
        output += escape + "48;5;\(index)m "
    }
    _ = terminal.write((output + escape + "0m" + escape + "?25l").utf8)
    let screen = terminal.snapshot()
    var custom = TerminalTheme.dark
    let ansi = (UInt8(0)..<16).map { Terminal.RGB(red: $0, green: 180, blue: 140) }
    custom.palette = .init(foreground: .init(red: 255, green: 224, blue: 36),
                           background: .init(red: 10, green: 12, blue: 14), ansi: ansi)
    let host = try await OffscreenTerminal()
    let dark = try host.draw(screen, theme: .dark)
    // Only the letter is a glyph, which another view may already have uploaded to the atlas they share.
    #expect(dark.rowsPrepared > 0 && dark.uploads <= 1)
    #expect(dark[0, 0] == 0x131d27)
    #expect(dark.colors(in: 0..<1).contains(0xe3eaf0))
    #expect(dark[Probe.edges[1] + 1, Probe.top + 1] == 0xff6f74)

    for theme in [TerminalTheme.light, custom, .dark] {
        let shot = try host.draw(screen, theme: theme)
        #expect(shot.rowsPrepared == 0)
        #expect(shot.uploads == 0)
        #expect(shot[0, 0] == pack(theme.palette.background))
        #expect(shot.colors(in: 0..<1).contains(pack(theme.palette.foreground)))
        #expect(shot[Probe.edges[1] + 1, Probe.top + 1] == pack(theme.palette.ansi[1]))
        #expect(shot[Probe.edges[2] + 1, Probe.top + 1] == 0x163554)
        #expect(shot[Probe.edges[3] + 1, Probe.top + 1] == 0xff0000)
        for index in 0..<16 {
            let x = Probe.edges[index % 8] + 1
            let y = Probe.top + (1 + index / 8) * Probe.height + 1
            #expect(shot[x, y] == pack(theme.palette.ansi[index]))
        }
    }
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func programColorsPaintTheCanvasWhileItsChromeAndSelectionKeepTheTheme() async throws {
    let host = try await OffscreenTerminal()
    let canvas = CanvasView(metalView: host.view)
    // A mounted view displays each copy of the terminal as it arrives. A dark title bar overlaps the canvas on the Mac, and a
    // navigation bar does on iPhone.
    #if os(macOS)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 402, height: 550), styleMask: [.titled, .closable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = canvas
    canvas.layoutSubtreeIfNeeded()
    #else
    let controller = UIViewController()
    controller.additionalSafeAreaInsets.top = 54
    let window = testWindow(CGRect(x: 0, y: 0, width: 402, height: 550))
    window.rootViewController = controller
    canvas.frame = controller.view.bounds
    controller.view.addSubview(canvas)
    window.isHidden = false
    defer { window.isHidden = true }
    window.layoutIfNeeded()
    #endif
    defer { withExtendedLifetime(window) {} }
    func color(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lH" + escape + "41m " + escape + "48;5;196m " + escape + "0m").utf8)
    let theme = TerminalTheme.dark
    _ = try host.draw(terminal.snapshot(), theme: theme)
    #if os(macOS)
    #expect(canvas.titlebarAppearance == nil)
    #else
    #expect(canvas.barScheme == .dark)
    #endif

    let osc = "\u{1b}]"
    _ = terminal.write((osc + "11;#faf0e6\u{7}" + osc + "10;rgb:20/20/20\u{7}" + osc + "4;1;#336699\u{7}").utf8)
    let program = terminal.snapshot()
    host.view.display(program)
    let shot = try host.draw(program, theme: theme)
    // The program's colors decide which are the theme's, and so which text keeps its contrast, so its rows build
    // again, from the glyphs the atlas holds.
    #expect(shot.rowsPrepared == 2 && shot.uploads == 0)
    #expect(shot[0, 0] == 0xfaf0e6)
    #expect(shot.colors(in: 0..<1).contains(0x202020))
    #expect(shot[Probe.edges[1] + 1, Probe.top + 1] == 0x336699)
    #expect(shot[Probe.edges[2] + 1, Probe.top + 1] == 0xff0000)
    #expect(canvas.backingColor == color(0xfaf0e6))
    #if os(macOS)
    // The dark window's title bar takes the light canvas's appearance, so its title stays readable over it.
    #expect(canvas.titlebarAppearance == .aqua)
    #expect(canvas.toolbarCoverColor == nil)
    #else
    // The navigation bar takes the light canvas's scheme, so its title stays readable over it.
    #expect(canvas.barScheme == .light)
    #endif

    let selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 0))
    let selected = try host.draw(program, theme: theme, selection: selection)
    #expect(selected[Probe.edges[0], Probe.top + 1] == pack(theme.selection))
    #expect(selected.colors(in: 0..<1).contains(0xffffff))

    _ = terminal.write((osc + "111\u{7}").utf8)
    let restored = terminal.snapshot()
    host.view.display(restored)
    let reset = try host.draw(restored, theme: theme)
    #expect(reset[0, 0] == pack(theme.palette.background))
    #expect(reset[Probe.edges[1] + 1, Probe.top + 1] == 0x336699)
    #expect(canvas.backingColor == color(pack(theme.palette.background)))
    #if os(macOS)
    #expect(canvas.titlebarAppearance == nil)
    // A hidden canvas, or one the title bar no longer overlaps, gives the title bar back to the window.
    _ = terminal.write((osc + "11;#faf0e6\u{7}").utf8)
    host.view.display(terminal.snapshot())
    #expect(canvas.titlebarAppearance == .aqua)
    canvas.isHidden = true
    #expect(canvas.titlebarAppearance == nil)
    canvas.isHidden = false
    #expect(canvas.titlebarAppearance == .aqua)
    window.styleMask.remove(.fullSizeContentView)
    canvas.layoutSubtreeIfNeeded()
    #expect(canvas.titlebarAppearance == nil)
    #expect(canvas.toolbarCoverColor == nil)
    #else
    #expect(canvas.barScheme == .dark)
    // Below the bars, the canvas reports no scheme.
    canvas.frame.origin.y = controller.view.safeAreaInsets.top
    window.layoutIfNeeded()
    #expect(canvas.barScheme == nil)
    #endif
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aTranslucentBackgroundShowsTheGridAsTheOpaqueThemeDoes() async throws {
    let host = try await OffscreenTerminal()
    let canvas = CanvasView(metalView: host.view)
    func layerIsOpaque() -> Bool? { (host.view.layer as CALayer?)?.isOpaque }
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lHi" + escape + "41m x" + escape + "0m \u{2502}" + escape + "1mB" + escape + "0m").utf8)
    for theme in [TerminalTheme.dark, .light] {
        var glass = theme
        glass.backgroundOpacity = 0.7
        let opaque = try await OffscreenTerminal().draw(terminal, theme: theme)
        // The machine's Reduce Transparency and Increase Contrast never reach the checks.
        host.view.drawsOpaque = false
        let clear = try host.draw(terminal, theme: glass)
        // The canvas draws the background at the theme's opacity, and the drawable holds only the grid's cells.
        let backing = try #require(canvas.backingColor)
        #expect(abs(backing.alpha - 0.7) < 0.001 && backing.copy(alpha: 1) == theme.palette.background.cgColor)
        #expect(layerIsOpaque() == false && clear.bytes[3] == 0)
        #expect(clear.bytes[((Probe.top + 1) * clear.width + Probe.edges[2] + 1) * 4 + 3] == 255)
        // So over the theme's background, every pixel is the opaque theme's, text edges included.
        let paper = theme.palette.background
        var differing = 0
        for pixel in stride(from: 0, to: clear.bytes.count, by: 4) {
            let alpha = Int(clear.bytes[pixel + 3])
            for (channel, under) in [paper.blue, paper.green, paper.red].enumerated() {
                let over = Int(clear.bytes[pixel + channel]) + (Int(under) * (255 - alpha) + 127) / 255
                if abs(over - Int(opaque.bytes[pixel + channel])) > 1 { differing += 1 }
            }
        }
        #expect(differing == 0)

        // Under either setting, the same theme draws exactly as the opaque one.
        host.view.drawsOpaque = true
        let solid = try host.draw(terminal, theme: glass)
        #expect(canvas.backingColor?.alpha == 1 && layerIsOpaque() == true && solid.bytes == opaque.bytes)
    }

    // A background the program sets draws opaque, even the theme's own color, once a window shows it.
    host.view.drawsOpaque = false
    #expect(host.view.clearColor.alpha == 0 && layerIsOpaque() == false)
    #if os(macOS)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 402, height: 550), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = canvas
    #else
    let window = testWindow(CGRect(x: 0, y: 0, width: 402, height: 550))
    window.addSubview(canvas)
    window.isHidden = false
    defer { window.isHidden = true }
    #endif
    defer { withExtendedLifetime(window) {} }
    _ = terminal.write("\u{1b}]11;#fbfdfe\u{7}".utf8)
    host.view.display(terminal.snapshot())
    #expect(host.view.clearColor.alpha == 1 && layerIsOpaque() == true)
    #expect(canvas.backingColor?.alpha == 1)
}

/// While a window's live resize steps the drawable up, each frame lays out at the view's size in the drawable's top-left
/// corner, which is all the view shows, so a resize looks as it would with a drawable of the view's own size.
@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aDrawableLargerThanTheViewShowsWhatOneItsSizeWould() async throws {
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "41mHi" + escape + "0m \u{2502}" + escape + "1mB\r\n" + escape + "4mline").utf8)
    let rowBytes = Probe.canvasWidth * 4
    for theme in [TerminalTheme.dark, .light] {
        for opacity in [1, 0.7] {
            var glass = theme
            glass.backgroundOpacity = opacity
            func draw(in drawable: (width: Int, height: Int)?) async throws -> Pixels {
                let host = try await OffscreenTerminal()
                host.view.drawsOpaque = opacity == 1
                return try host.draw(terminal, theme: glass, drawable: drawable)
            }
            let exact = try await draw(in: nil)
            let stepped = try await draw(in: (Probe.canvasWidth + 128, Probe.canvasHeight + 128))
            let differing = (0..<Probe.canvasHeight).filter { y in
                let start = y * stepped.width * 4
                return stepped.bytes[start..<(start + rowBytes)] != exact.bytes[(y * rowBytes)..<((y + 1) * rowBytes)]
            }
            #expect(differing.isEmpty, "\(theme.palette.background) at \(opacity) differs in rows \(differing)")
        }
    }
}

@MainActor @Observable private final class Translucency { var opacity = 0.7 }

@MainActor private struct TranslucentTerminal: View {
    let client: TerminalClient
    let translucency: Translucency
    var body: some View {
        var theme = TerminalTheme.dark
        theme.backgroundOpacity = translucency.opacity
        return TerminalView(client, theme: theme)
    }
}

/// An app fades a terminal's background by changing the theme's opacity in an animated transaction, as a split
/// does when it takes or loses focus, and a change outside one shows at once, as a theme's preview does.
@MainActor @Test func theBackgroundFadesToANewOpacityInAnAnimatedTransaction() async throws {
    func canvas(in view: PlatformView) -> CanvasView? {
        if let canvas = view as? CanvasView { return canvas }
        return view.subviews.lazy.compactMap { canvas(in: $0) }.first
    }
    let translucency = Translucency()
    let terminal = TranslucentTerminal(client: TerminalClient(pty: { _ in ControlledPTY() }), translucency: translucency)
    let rect = CGRect(x: 0, y: 0, width: 440, height: 300)
    #if os(macOS)
    _ = NSApplication.shared
    let host = NSHostingView(rootView: terminal)
    host.sizingOptions = []
    let window = UncoveredWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    let root: PlatformView = host
    #else
    let host = UIHostingController(rootView: terminal)
    let window = testWindow(rect)
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }
    let root: PlatformView = host.view
    #endif
    try await waitFor("The view mounted.") { canvas(in: root) != nil }
    let mounted = try #require(canvas(in: root))
    // The machine's Reduce Transparency and Increase Contrast never reach the checks.
    mounted.metalView.drawsOpaque = false
    /// What the background shows now. Core Animation reads one time for a whole transaction, so this starts another.
    func shown() -> CGFloat {
        CATransaction.flush()
        return mounted.backingColor?.alpha ?? 0
    }
    try await waitFor("The background shows at the theme's opacity.") { abs(shown() - 0.7) < 0.001 }
    /// Takes the opacity in the view and puts it on screen, as the next frame would, without waiting for one.
    func change(_ opacity: Double, with animation: Animation?) throws {
        withAnimation(animation) { translucency.opacity = opacity }
        #if os(macOS)
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        #else
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        #endif
        CATransaction.flush()
        try #require(mounted.metalView.theme?.backgroundOpacity == opacity)
    }

    // The canvas's own clock stands still and moves only when the checks move it, so a busy machine never shifts
    // what they read. A fade the main thread steps would never move with it.
    let clock = try #require(mounted.layer as CALayer?)
    clock.timeOffset = clock.convertTime(CACurrentMediaTime(), from: nil)
    clock.speed = 0
    func advance(_ seconds: CFTimeInterval) { clock.timeOffset += seconds }

    // The fade is Thrush's own, whatever the transaction's animation, and runs in the render server, so a main
    // thread busy right through it doesn't hold it partway.
    try change(0.86, with: .linear(duration: 1000))
    #expect(abs(shown() - 0.7) < 0.001)
    advance(0.3)
    #expect(abs(shown() - 0.86) < 0.001)

    // A fade that interrupts another starts from what the background shows, so focus flipping back never jumps.
    try change(0.5, with: .default)
    advance(0.075)
    let shownMidFade = shown()
    #expect(shownMidFade > 0.55 && shownMidFade < 0.81)
    try change(0.86, with: .default)
    #expect(abs(shown() - shownMidFade) < 0.001)

    // A change with no animation ends the fade where it stands.
    try change(0.5, with: nil)
    #expect(abs(shown() - 0.5) < 0.001)
    advance(0.3)
    #expect(abs(shown() - 0.5) < 0.001)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func boxDrawingCharactersMeetTheirNeighborsWithNoSeam() async throws {
    let host = try await OffscreenTerminal()
    let theme = TerminalTheme.dark
    let ink = pack(theme.palette.foreground)
    let half = Probe.height / 2
    func inked(_ shot: Pixels, column: Int, y: Int) -> [Int] {
        (Probe.edges[column]..<Probe.edges[column + 1]).filter { shot[$0, y] == ink }
    }

    // Copilot CLI's band: a capped heavy bar beside half-block pads around a solid row. The advance is fractional,
    // so one column is a pixel wider than the rest.
    var band = Terminal(size: .init(columns: 8, rows: 3))
    _ = band.write((escape + "?25l╻▄▄▄▄▄▄▄\r\n┃███████\r\n╹▀▀▀▀▀▀▀").utf8)
    let shot = try host.draw(band.snapshot(), theme: theme)
    let solid = (Probe.top + half + 1)..<(Probe.top + 2 * Probe.height + half - 1)
    let gaps = solid.reduce(0) { gaps, y in gaps + (Probe.edges[1]..<Probe.edges[8]).count { shot[$0, y] != ink } }
    #expect(gaps == 0, "The band leaves \(gaps) pixels unfilled")
    let bar = inked(shot, column: 0, y: Probe.top + Probe.height + half)
    let barX = try #require(bar.first)
    #expect(solid.allSatisfy { inked(shot, column: 0, y: $0) == bar }, "The bar breaks or shifts between rows")
    func span(_ x: Int) -> [Int] { (Probe.top..<(Probe.top + 3 * Probe.height)).filter { shot[x, $0] == ink } }
    #expect(span(barX) == span(Probe.edges[1]), "The bar doesn't end level with the band")

    // A light line runs on unbroken at the same height through every column, a heavy line is twice as thick, and
    // the block cursor keeps a half block's shape in its ink.
    var lines = Terminal(size: .init(columns: 8, rows: 2))
    _ = lines.write(("────────\r\n│┃▄" + escape + "2;3H").utf8)
    let drawn = try await OffscreenTerminal().draw(lines.snapshot(), theme: theme)
    func rows(_ x: Int) -> [Int] { (Probe.top..<(Probe.top + Probe.height)).filter { drawn[x, $0] == ink } }
    let line = rows(Probe.edges[0])
    #expect(!line.isEmpty)
    #expect((Probe.edges[0]..<Probe.edges[8]).allSatisfy { rows($0) == line }, "The line breaks or shifts between columns")
    let light = inked(drawn, column: 0, y: Probe.top + Probe.height + half)
    #expect(!light.isEmpty)
    #expect(inked(drawn, column: 1, y: Probe.top + Probe.height + half).count == 2 * light.count)
    #expect(drawn[Probe.edges[2] + 1, Probe.top + Probe.height + 1] == pack(theme.cursor))
    #expect(drawn[Probe.edges[2] + 1, Probe.top + 2 * Probe.height - 1] == 0x000000)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func powerlineSeparatorsCarryASegmentsColorIntoTheNextWithNoSeam() async throws {
    let host = try await OffscreenTerminal()
    let (blue, green) = (pack(.init(red: 0, green: 0, blue: 255)), pack(.init(red: 0, green: 255, blue: 0)))
    // Blue segments end in an arrow and a half circle, each drawn in blue on the green segment after them, and a
    // green segment starts with a left arrow drawn in green on the blue before it.
    let (onBlue, onGreen) = (escape + "48;2;0;0;255m", escape + "48;2;0;255;0m")
    let (inBlue, inGreen) = (escape + "38;2;0;0;255m", escape + "38;2;0;255;0m")
    var terminal = Terminal(size: .init(columns: 8, rows: 1))
    _ = terminal.write((escape + "?25l" + onBlue + " " + inBlue + onGreen + "\u{E0B0} " + onBlue + " " + inBlue
        + onGreen + "\u{E0B4}" + inGreen + onBlue + "\u{E0B2}" + onGreen + " ").utf8)
    let shot = try host.draw(terminal.snapshot(), theme: .dark)
    // Each flat side fills the row's height but its tapered ends, where it meets its own color in the next cell.
    let flat = (Probe.top + 2)..<(Probe.top + Probe.height - 2)
    for (x, ink) in [(Probe.edges[1], blue), (Probe.edges[4], blue), (Probe.edges[6] - 1, green)] {
        #expect(flat.allSatisfy { shot[x, $0] == ink }, "A seam at x = \(x)")
    }
    // The arrow's point and the half circle's curve reach the far edge only at the middle of the row.
    let (top, middle, bottom) = (Probe.top, Probe.top + Probe.height / 2, Probe.top + Probe.height - 1)
    for x in [Probe.edges[2] - 1, Probe.edges[5] - 1] {
        #expect(shot[x, middle] != green && shot[x, top] == green && shot[x, bottom] == green, "At x = \(x)")
    }
    #expect(shot[Probe.edges[5], middle] != blue && shot[Probe.edges[5], top] == blue)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aGlyphWiderThanItsCellCrossesABlankNextCellOrShrinksIntoItsOwn() async throws {
    let host = try await OffscreenTerminal()
    // A pepper a program counts as one column, before a blank cell and before a letter.
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write("🌶 \r\n🌶b".utf8)
    let shot = try host.draw(terminal.snapshot(), theme: .dark, showsCursor: false)
    func pepper(row: Int) throws -> (x: ClosedRange<Int>, height: Int) {
        let top = Probe.top + row * Probe.height
        let red = (top..<(top + Probe.height)).flatMap { y in
            (Probe.edges[0]..<Probe.edges[3]).compactMap { x in
                Int(shot[x, y] >> 16) - Int(shot[x, y] & 255) > 45 ? (x: x, y: y) : nil
            }
        }
        let x = try #require(red.map(\.x).min())...(try #require(red.map(\.x).max()))
        return (x, red.map(\.y).max()! - red.map(\.y).min()! + 1)
    }
    let crossing = try pepper(row: 0), shrunk = try pepper(row: 1)
    #expect(crossing.x.lowerBound < Probe.edges[1] && crossing.x.upperBound > (Probe.edges[1] + Probe.edges[2]) / 2)
    #expect(crossing.x.upperBound < Probe.edges[2])
    #expect(shrunk.x.lowerBound >= Probe.edges[0] && shrunk.x.upperBound < Probe.edges[1])
    #expect(shrunk.height * 5 < crossing.height * 3)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func wideCellsAndSelectionCoverTheirPhysicalColumns() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write("A翼🐦Z".utf8)
    let snapshot = terminal.snapshot()
    let dark = try host.draw(snapshot, theme: .dark)
    // A at 0, CJK spanning 1–2, color bird spanning 3–4, Z at 5, cursor at 6.
    for span in [0..<1, 1..<3, 5..<6] {
        #expect(dark.colors(in: span).contains(0xe3eaf0))
    }
    let bird = dark.colors(in: 3..<5)
    #expect(bird.contains { color in
        abs(Int(color >> 16) - Int(color & 255)) > 45
    })
    let y = Probe.top + 1
    #expect(dark[Probe.edges[6] - 1, y] == 0x131d27)
    #expect(dark[Probe.edges[6], y] == 0xfd9a01)
    #expect(dark[Probe.edges[7], y] == 0x131d27)

    // Both endpoints lie on the *continuation* of 翼.
    let selection = Selection(anchor: .init(row: 0, column: 2), head: .init(row: 0, column: 2))
    let selected = try host.draw(snapshot, theme: .dark, selection: selection)
    #expect(selected[Probe.edges[1] - 1, y] == 0x131d27)
    #expect(selected[Probe.edges[1], y] == 0x466b85)
    #expect(selected[Probe.edges[3] - 1, y] == 0x466b85)
    #expect(selected[Probe.edges[3], y] == 0x131d27)
    #expect(selected.colors(in: 1..<3).contains(0xffffff))
    #expect(selected.colors(in: 3..<5) == bird)

    var hostTheme = TerminalTheme.light
    hostTheme.selection = .init(red: 15, green: 86, blue: 65)
    hostTheme.selectionForeground = .init(red: 247, green: 230, blue: 200)
    let tinted = try host.draw(snapshot, theme: hostTheme, selection: selection)
    #expect(tinted.rowsPrepared == 0 && tinted.uploads == 0)
    #expect(tinted[Probe.edges[1], y] == 0x0f5641)
    #expect(tinted.colors(in: 1..<3).contains(0xf7e6c8))
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func cursorShapeMovesWithItsCopy() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    var theme = TerminalTheme.dark
    theme.cursor = .init(red: 130, green: 32, blue: 48)
    theme.cursorForeground = .init(red: 255, green: 224, blue: 0)
    _ = terminal.write(("H" + escape + "1;1H").utf8)
    let first = terminal.snapshot()
    // Change the first row and simultaneously move the cursor to a different row.
    _ = terminal.write((escape + "42m " + escape + "0m" + escape + "2;3H" + escape + "6 q").utf8)
    let second = terminal.snapshot()
    _ = terminal.write((escape + "4 q").utf8)
    let third = terminal.snapshot()

    let block = try host.draw(first, theme: theme)
    #expect(block[Probe.edges[0], Probe.top] == 0x822030)
    #expect(block.colors(in: 0..<1).contains(0xffe000))
    let bar = try host.draw(second, theme: theme)
    #expect(bar.rowsPrepared == 1)
    #expect(bar[Probe.edges[0], Probe.top] == 0x74d392)
    let x = Probe.edges[2]
    let y = Probe.top + Probe.height
    #expect(bar[x, y] == 0x822030)
    #expect(bar[x + 3, y + 12] == 0x822030)
    #expect(bar[x + 4, y + 12] == 0x131d27)

    let underline = try host.draw(third, theme: theme)
    #expect(underline.rowsPrepared == 0 && underline.uploads == 0)
    #expect(underline[x, y + Probe.height - 5] == 0x131d27)
    #expect(underline[x, y + Probe.height - 4] == 0x822030)
    #expect(underline[Probe.edges[3] - 1, y + Probe.height - 1] == 0x822030)

    // Draw the first copy again after the newer ones. Its H and block must return together.
    let retained = try host.draw(first, theme: theme)
    #expect(retained.bytes == block.bytes)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func unfocusedBlockCursorOutlinesItsCellAndLeavesTheGlyphsColors() async throws {
    let host = try await OffscreenTerminal()
    var theme = TerminalTheme.dark
    theme.cursor = .init(red: 130, green: 32, blue: 48)
    theme.cursorForeground = .init(red: 255, green: 224, blue: 0)
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write(("H" + escape + "1;1H").utf8)
    let block = terminal.snapshot()

    // A 1 pt ring just inside the cell takes the cursor's color, and every other pixel is drawn as if no
    // cursor were there, so the H keeps its ink and its cell its canvas.
    let outlined = try host.draw(block, theme: theme, focused: false)
    let uncovered = try host.draw(block, theme: theme, showsCursor: false)
    let cell = (x: Probe.edges[0]..<Probe.edges[1], y: Probe.top..<(Probe.top + Probe.height))
    func ring(_ x: Int, _ y: Int) -> Bool {
        cell.x.contains(x) && cell.y.contains(y)
            && (x - cell.x.lowerBound < 2 || cell.x.upperBound - x <= 2 || y - cell.y.lowerBound < 2 || cell.y.upperBound - y <= 2)
    }
    var stray = 0
    for y in 0..<Probe.canvasHeight {
        for x in 0..<Probe.canvasWidth where outlined[x, y] != (ring(x, y) ? 0x822030 : uncovered[x, y]) { stray += 1 }
    }
    #expect(stray == 0)
    #expect(outlined.colors(in: 0..<1).contains(0xe3eaf0))

    // Inside a selection the ring takes the selection foreground, as bars and underlines do.
    let selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 0))
    let selected = try host.draw(block, theme: theme, selection: selection, focused: false)
    #expect(selected[Probe.edges[0], Probe.top] == 0xffffff)
    #expect(selected[Probe.edges[0] + 4, Probe.top + 4] == 0x466b85)

    // Bars and underlines draw the same either way.
    for shape in ["6", "4"] {
        _ = terminal.write((escape + shape + " q").utf8)
        let snapshot = terminal.snapshot()
        #expect(try host.draw(snapshot, theme: theme, focused: false).bytes == host.draw(snapshot, theme: theme).bytes)
    }
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func concealedTextKeepsItsCellsAndCopyButDrawsNoInk() async throws {
    let host = try await OffscreenTerminal()
    var theme = TerminalTheme.dark
    theme.cursor = .init(red: 130, green: 32, blue: 48)
    theme.cursorForeground = .init(red: 255, green: 224, blue: 0)
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    // Concealed H on red, concealed underlined and struck H, a visible H, then the block cursor on a concealed H.
    _ = terminal.write((escape + "8;41mH" + escape + "49;4;9mH" + escape + "0mH" + escape + "8mH"
                          + escape + "0m" + escape + "1;4H").utf8)
    let snapshot = terminal.snapshot()
    let shot = try host.draw(snapshot, theme: theme)
    #expect(shot.colors(in: 0..<1) == [0xff6f74])
    #expect(shot.colors(in: 1..<2) == [0x131d27])
    #expect(shot.colors(in: 2..<3).contains(0xe3eaf0))
    #expect(shot.colors(in: 3..<4) == [0x822030])

    let selection = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 1))
    let selected = try host.draw(snapshot, theme: theme, selection: selection)
    #expect(selected.colors(in: 0..<2) == [0x466b85])
    #expect(snapshot.text(in: selection) == "HH")
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func underlineStylesDrawInTheirOwnColorAndRunOnAcrossCells() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    // Red single, double and curly underlines, then dotted and dashed ones, then an overlined and struck H
    // beside a selected curly underline.
    _ = terminal.write((escape + "58:2::255:0:0;4m  " + escape + "4:2m  " + escape + "4:3m    \r\n"
                          + escape + "4:4m    " + escape + "4:5m    " + escape + "0m\r\n"
                          + escape + "53;9mH" + escape + "0;4:3;58:2::255:0:0m ").utf8)
    let selection = Selection(anchor: .init(row: 2, column: 1), head: .init(row: 2, column: 1))
    let shot = try host.draw(terminal.snapshot(), theme: .dark, selection: selection)
    let red: UInt32 = 0xff0000, paper: UInt32 = 0x131d27
    func rows(_ color: UInt32, x: Int, row: Int = 0) -> [Int] {
        (0..<Probe.height).filter { shot[x, Probe.top + row * Probe.height + $0] == color }
    }
    func runs(_ on: [Bool]) -> Int { zip([false] + on, on).filter { !$0 && $1 }.count }

    #expect(rows(red, x: Probe.edges[0] + 3) == [Probe.underline, Probe.underline + 1])
    #expect(rows(red, x: Probe.edges[1] + 3) == rows(red, x: Probe.edges[0] + 3))
    let double = rows(red, x: Probe.edges[2] + 3)
    #expect(double.first == Probe.underline && runs((0..<Probe.height).map(double.contains)) == 2)

    // The curl inks every pixel column across its cells, waves, and stays below the text inside its row.
    let curl = (Probe.edges[4]..<Probe.edges[8]).map { x in
        (0..<Probe.height).filter { shot[x, Probe.top + $0] != paper }
    }
    #expect(curl.allSatisfy { !$0.isEmpty && $0.first! >= Probe.underline })
    let centers = curl.map { Double($0.reduce(0, +)) / Double($0.count) }
    #expect(centers.max()! - centers.min()! >= 2)

    let line = Probe.top + Probe.height + Probe.underline
    // Dots and gaps are each a stroke wide, even though cells aren't a whole number of pixels.
    let dots = (Probe.edges[0]..<Probe.edges[4]).map { shot[$0, line] == red }
    let changes = dots.indices.dropFirst().filter { dots[$0] != dots[$0 - 1] }
    #expect(runs(dots) >= 12 && Set(zip(changes, changes.dropFirst()).map { $1 - $0 }) == [2])
    let dashes = (Probe.edges[4]..<Probe.edges[8]).map { shot[$0, line] == red }
    // Dashes bridge each pair of cells, with half a dash at either end of the run.
    #expect(runs(dashes) == 5 && dashes.first! && dashes.last!)

    // Overlines and strikethroughs take the text's ink, and selection inks its curl like its text.
    let ink: UInt32 = 0xe3eaf0
    let struck = rows(ink, x: Probe.edges[0] + 1, row: 2)
    #expect(struck.first! < Probe.height / 4 && runs((0..<Probe.height).map(struck.contains)) == 2)
    #expect(shot.colors(in: 1..<2, row: 2).contains(0xffffff) && !shot.colors(in: 1..<2, row: 2).contains(red))
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func linksCarryAQuietMarkOnTouchUntilEngagedOrPressed() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 3))
    // A program's link, then a plain address the view found. Below them, a link the program underlines in red.
    let link = "\u{1b}]8;;https://example.com\u{1b}\\"
    _ = terminal.write((link + "HHHH\u{1b}]8;;\u{1b}\\ HHH\r\n" + escape + "4;58:2::255:0:0m" + link + "HHHH").utf8)
    let snapshot = terminal.snapshot()
    let ink: UInt32 = 0xe3eaf0, paper: UInt32 = 0x131d27, red: UInt32 = 0xff0000
    func line(_ shot: Pixels, _ columns: Range<Int>, row: Int = 0) -> [UInt32] {
        (Probe.edges[columns.lowerBound]..<Probe.edges[columns.upperBound]).map { shot[$0, Probe.top + row * Probe.height + Probe.underline] }
    }
    func runs(_ on: [Bool]) -> Int { zip([false] + on, on).filter { !$0 && $1 }.count }

    let resting = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8])])
    // Dashes in the text's ink at half strength, bridging cells like a dashed underline.
    let mark = line(resting, 0..<4)
    let faint = try #require(mark.first { $0 != paper })
    let channels = [faint >> 16, faint >> 8 & 255, faint & 255].map(Int.init)
    #expect(zip(channels, [123, 132, 140]).allSatisfy { abs($0 - $1) <= 1 }, "Measured \(channels)")
    #expect(Set(mark) == [faint, paper] && runs(mark.map { $0 == faint }) == 5)
    #expect(Set(line(resting, 5..<8)) == [faint, paper] && Set(line(resting, 4..<5)).count == 1)
    // The program's own underline wins.
    #expect(Set(line(resting, 0..<4, row: 1)) == [red])

    let engaged = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8], engaged: [0..<4]), RowLinks(engaged: [0..<4])])
    #expect(engaged.rowsPrepared == 2)
    #expect(Set(line(engaged, 0..<4)) == [ink] && Set(line(engaged, 0..<4, row: 1)) == [ink])
    #expect(line(engaged, 5..<8) == line(resting, 5..<8))

    // Where a pointer finds links, only the engaged one shows, and the program's own underline still draws.
    let held = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8], engaged: [0..<4], restingMark: .none)])
    #expect(Set(line(held, 0..<4)) == [ink] && Set(line(held, 5..<8)) == [paper])
    let pointer = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8], restingMark: .none),
                                                               RowLinks(restingMark: .none)])
    #expect(Set(line(pointer, 0..<8)) == [paper] && Set(line(pointer, 0..<4, row: 1)) == [red])

    let pressed = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8], engaged: [5..<8], engagedMark: .pressed)])
    let wash = pressed[Probe.edges[5] + 1, Probe.top + 2]
    #expect(wash != paper && pressed[Probe.edges[4] + 1, Probe.top + 2] == paper)
    #expect(Set(line(pressed, 5..<8)) == [ink] && pressed.colors(in: 5..<6).contains(ink))
    #expect(line(pressed, 0..<4) == mark)

    // While a copy is lifted into its menu, the link leaves its cells empty.
    let lifted = try host.draw(snapshot, theme: .dark, links: [RowLinks(found: [5..<8], engaged: [5..<8], engagedMark: .lifted)])
    #expect(lifted.colors(in: 5..<8) == [paper] && line(lifted, 0..<4) == mark)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func blinkingInkFadesOverSteadyCellsWithoutRebuildingRows() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    // A blinking underlined H on the program's own red, a steady H, then a blinking H under the block cursor.
    _ = terminal.write((escape + "5;4;38;2;227;234;240;48;2;255;111;116mH" + escape + "0mH" + escape + "5mH"
                        + escape + "0m" + escape + "1;3H").utf8)
    let snapshot = terminal.snapshot()
    let underline = (x: Probe.edges[0] + 2, y: Probe.top + Probe.underline)
    let shown = try host.draw(snapshot, theme: .dark)
    #expect(shown.colors(in: 0..<1).contains(0xe3eaf0))
    #expect(shown[underline.x, underline.y] == 0xe3eaf0)

    // Midway through the hidden part of its cycle.
    let hidden = try host.draw(snapshot, theme: .dark, at: 0.85)
    #expect(hidden.rowsPrepared == 0 && hidden.uploads == 0)
    #expect(hidden.colors(in: 0..<1) == [0xff6f74])
    #expect(hidden.colors(in: 1..<2) == shown.colors(in: 1..<2))
    // The cursor keeps the cell being edited legible.
    #expect(hidden.colors(in: 2..<3) == shown.colors(in: 2..<3))

    // Midway through its fade out.
    let half = try host.draw(snapshot, theme: .dark, at: 0.6)
    let blend = half[underline.x, underline.y]
    let channels = [blend >> 16, blend >> 8 & 255, blend & 255].map(Int.init)
    #expect(zip(channels, [241, 172, 178]).allSatisfy { abs($0 - $1) <= 1 }, "Measured \(channels)")
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func blinkingCursorHidesInItsOwnDrawWithoutRebuildingRows() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write(("HH" + escape + "1;1H").utf8)
    let snapshot = terminal.snapshot()
    let bare = try host.draw(snapshot, theme: .dark, showsCursor: false)
    let shown = try host.draw(snapshot, theme: .dark, at: 0, cursorBlinks: true)
    #expect(shown.colors(in: 0..<1).contains(0xfd9a01))

    let hidden = try host.draw(snapshot, theme: .dark, at: CursorBlink.interval, cursorBlinks: true)
    #expect(hidden.rowsPrepared == 0 && hidden.uploads == 0)
    #expect(hidden.colors(in: 0..<2) == bare.colors(in: 0..<2))
    // A blank frame, as after a reset, starts the blink over.
    _ = try host.draw(nil, theme: .dark, at: CursorBlink.interval, cursorBlinks: true)
    #expect(try host.draw(snapshot, theme: .dark, at: CursorBlink.interval + 0.1, cursorBlinks: true)
        .colors(in: 0..<1).contains(0xfd9a01))
    // An unfocused view holds its outline steady.
    let outline = try host.draw(snapshot, theme: .dark, focused: false, at: CursorBlink.interval, cursorBlinks: true)
    #expect(outline.colors(in: 0..<1).contains(0xfd9a01))

    _ = terminal.write((escape + "?25l").utf8)
    #expect(try host.draw(terminal.snapshot(), theme: .dark).colors(in: 0..<2) == bare.colors(in: 0..<2))
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func findsPopGrowsPastTheGridIntoThePaddingAndACopysGlowLightsTheSelection() async throws {
    let host = try await OffscreenTerminal()
    var terminal = Terminal(size: .init(columns: 8, rows: 2))
    _ = terminal.write((escape + "?25lAB  CD").utf8)
    var viewport = viewport(terminal)
    // Find shows a match on the top row before the view's first frame, which draws it at its own size.
    viewport.findNext("AB", matchCase: true)
    let still = try host.draw(&viewport, theme: .dark)
    let paper = still[Probe.edges[0] + 1, Probe.top + 1]
    let above = (x: Probe.edges[1], y: Probe.top - 2), left = (x: Probe.edges[0] - 2, y: Probe.top + Probe.height / 2)
    #expect(still[above.x, above.y] == 0x131d27 && still[left.x, left.y] == 0x131d27 && paper != 0x131d27)
    // Four refreshes of a 60 Hz display later, it has grown by about 18%, over the padding on every side.
    var grown = still
    for refresh in 1...4 {
        grown = try host.draw(&viewport, theme: .dark, at: Double(refresh) / 60)
    }
    #expect(grown[above.x, above.y] == paper && grown[left.x, left.y] == paper)

    // A copy lights the selection in its text's color, at 0.45 over its paper in the glow's first frame.
    viewport.endFind()
    viewport.selection = Selection(anchor: .init(row: 0, column: 2), head: .init(row: 0, column: 3))
    let blank = (x: Probe.edges[2] + 4, y: Probe.top + 4)
    let selected = try host.draw(&viewport, theme: .dark, at: 1)[blank.x, blank.y]
    viewport.copyGlow.start()
    let glow = try host.draw(&viewport, theme: .dark, at: 2)[blank.x, blank.y]
    let ink = pack(host.view.resolvedTheme.resolvedSelectionForeground)
    for shift in [16, 8, 0] as [UInt32] {
        let (under, over) = (Double(selected >> shift & 255), Double(ink >> shift & 255))
        #expect(abs(Double(glow >> shift & 255) - (under * 0.55 + over * 0.45)) <= 1, "Measured \(glow)")
    }
}

#if os(macOS)
@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func motionAndOutputTickAtTheDisplaysRateAndAFadeAtSixtyHertz() throws {
    let view = TerminalMetalView(frame: .zero)
    let pacer = FramePacer(view: view)
    defer { pacer.stop() }
    // The rate the link ticks at, or nil while there's none.
    func rate() -> CAFrameRateRange? { pacer.link?.preferredFrameRateRange }
    let fade = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60), past = CACurrentMediaTime() - 1
    pacer.drew(next: past, moves: false)
    #expect(rate() == fade)
    pacer.drew(next: past, moves: true)
    #expect(rate() == .default)
    // With nothing to tick for, it lets its link go after a refresh, since a paused one still wakes the main thread.
    // A change at every refresh, as a window's resize makes, keeps the one link.
    pacer.drew(next: nil)
    let link = try #require(pacer.link)
    for _ in 1...3 {
        pacer.tick(link)
        pacer.frameChanged()
        pacer.drew(next: nil)
    }
    pacer.tick(link)
    #expect(pacer.link === link)
    pacer.tick(link)
    #expect(pacer.link == nil)
    // Output takes the display's rate until the refresh after it arrives, whatever the frame said.
    pacer.drew(next: past, moves: false)
    #expect(rate() == fade)
    pacer.outputChanged()
    #expect(rate() == .default)
}
#endif

@Test func outputDrawsOncePerRefreshAfterItsWritesPause() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 60
    // Before the link reports a refresh, a frame draws at once.
    #expect(schedule.drawTime(for: schedule.refresh(after: 50, past: nil), change: 50, output: 50) == 50)
    schedule.observe(target: 100, duration: interval)
    schedule.observe(target: 100 + interval, duration: interval)
    let next = 100 + 2 * interval, margin = schedule.margin, deadline = next - margin, output = 100 + interval + 0.002
    func near(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-9 } ?? false }

    // Output draws for the next refresh once its writes pause, but never past the deadline.
    #expect(near(schedule.refresh(after: output, past: nil), next))
    #expect(near(schedule.drawTime(for: next, change: output, output: output), output + FramePacer.Schedule.quiet))
    #expect(near(schedule.drawTime(for: next, change: output, output: deadline - 0.0001), deadline))
    // A frame for a grid its program hasn't answered waits for the answer until the deadline.
    #expect(near(schedule.drawTime(for: next, change: output, output: output, awaitsAnswer: true), deadline))
    // Output past the deadline waits for the following refresh.
    #expect(near(schedule.refresh(after: deadline + 0.0001, past: nil), next + interval))
    // So does output for a refresh that already has a frame, which draws no earlier than that
    // refresh's deadline, so it can't share it.
    #expect(near(schedule.refresh(after: output, past: next), next + interval))
    #expect(near(schedule.drawTime(for: next + interval, change: output, output: output), deadline))
}

@Test func scheduleKeepsTheDisplayCadenceWhileTheLinkPauses() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 120
    // Each tick's own duration jitters. The interval comes from the whole run, across a pause.
    for beat in [0, 1, 2, 50, 51] {
        schedule.observe(target: 5 + Double(beat) * interval, duration: interval * 1.01)
    }
    #expect(abs(schedule.interval - interval) < 1e-9)
    #expect(abs(schedule.refresh(after: 5 + 51 * interval, past: nil) - (5 + 52 * interval)) < 1e-9)
    // A new rate starts over.
    schedule.observe(target: 5 + 51 * interval + 1.0 / 60, duration: 1.0 / 60)
    #expect(abs(schedule.interval - 1.0 / 60) < 1e-9)
}

@Test func outputDeadlineFollowsTheSlowestRecentFrame() {
    var schedule = FramePacer.Schedule()
    schedule.drew(cost: 0.008)
    #expect(abs(schedule.margin - 0.008 - FramePacer.Schedule.slack) < 1e-9)
    for _ in 0..<16 { schedule.drew(cost: 0.001) }
    #expect(schedule.margin < 0.003)
    // A frame slower than a refresh couldn't make one, so the margin stops at three quarters of it.
    schedule.drew(cost: 0.5)
    #expect(abs(schedule.margin - 0.75 / 60) < 1e-9)
}

@Test func scrollFramesKeepTheMarginNearTheirOwnCost() {
    var schedule = FramePacer.Schedule()
    let interval = 1.0 / 60, work = 0.0015
    var drawn: Double?
    // A scroll event arrives just after each tick, and its frame draws at once for the coming refresh. Its cost
    // runs from its draw time until its GPU work ends, so it never takes in the margin before the event.
    for beat in 1...30 {
        let refresh = 100 + Double(beat) * interval, event = refresh - interval + 0.001
        schedule.observe(target: refresh, duration: interval)
        let next = schedule.refresh(after: event, past: drawn)
        let time = schedule.drawTime(for: next, change: event, output: 0)
        #expect(abs(next - refresh) < 1e-9 && time <= event)
        schedule.drew(cost: event + work - time)
        drawn = next
    }
    #expect(schedule.margin < work + FramePacer.Schedule.slack + 0.0001)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func simultaneousViewsShareTheDevicePipeline() async throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let cache = ShaderPipelines()
    async let first = cache.pipeline(for: device)
    async let next = cache.pipeline(for: device)
    let (a, b) = try await (first, next)
    let warmed = try await cache.pipeline(for: device)
    #expect(a === b && b === warmed && cache.finished(for: device) === a)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func viewsShareAnAtlasWithItsMetricsAndBuildTheirRowsAgainWhenAnotherStartsItOver() async throws {
    // A size no other test draws at, so this test's views are the only ones on the atlas, and large enough that
    // two rows of letters fill its page.
    let metrics = GridMetrics(scale: 2, pointSize: 96)
    let (width, height) = (3200, 640)
    var terminal = Terminal(size: .init(columns: 26, rows: 2))
    _ = terminal.write((escape + "?25lAbc").utf8)
    let screen = terminal.snapshot()
    _ = terminal.write((escape + "HABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz").utf8)
    let letters = terminal.snapshot()
    weak var atlas: GlyphAtlas?
    do {
        let host = try await OffscreenTerminal(), other = try await OffscreenTerminal()
        let first = try host.draw(screen, theme: .dark, metrics: metrics, width: width, height: height)
        let shared = try other.draw(screen, theme: .dark, metrics: metrics, width: width, height: height)
        #expect(first.uploads == 3 && shared.uploads == 0)
        #expect(shared.bytes == first.bytes)
        // A view that draws the same font and scale takes the atlas's metrics rather than measuring them.
        #expect(GlyphAtlas.metrics(scale: 2, fontFamily: nil, pointSize: 96) == metrics)
        #expect(GlyphAtlas.metrics(scale: 1, fontFamily: nil, pointSize: 96) == nil)
        #expect(GlyphAtlas.metrics(scale: 2, fontFamily: "Menlo", pointSize: 96) == nil)

        atlas = try GlyphAtlas.shared(on: host.device, for: metrics)
        // Three of the first view's frames are still drawing as the second view's starts the atlas over.
        let inFlight = try (0..<3).map { _ in
            try host.draw(screen, theme: .dark, metrics: metrics, width: width, height: height)
        }
        _ = try other.draw(letters, theme: .dark, metrics: metrics, width: width, height: height)
        // An empty page couldn't hold the letters, so it's twice as wide and tall until it next starts over.
        #expect(atlas?.generation == 2 && atlas?.dimension == 2048)
        try atlas?.startOver(growing: false)
        #expect(atlas?.dimension == 1024)
        #expect(inFlight.allSatisfy { $0.bytes == first.bytes })
        // The first view's next frame builds its rows again on the page that started over.
        let rebuilt = try host.draw(screen, theme: .dark, metrics: metrics, width: width, height: height)
        #expect(rebuilt.rowsPrepared == first.rowsPrepared && rebuilt.bytes == first.bytes)
    }
    #expect(atlas == nil)
    #expect(GlyphAtlas.metrics(scale: 2, fontFamily: nil, pointSize: 96) == nil)
}

/// A shell's session at 20 × 4 where `ls` prints a line, `false` fails and a prompt waits, with the cursor hidden.
/// Unless `marked`, the shell doesn't mark its commands.
private func commandSession(marked: Bool = true) -> Terminal {
    let a = marked ? "\u{1b}]133;A\u{7}" : "", c = marked ? "\u{1b}]133;C\u{7}" : ""
    func d(_ status: Int) -> String { marked ? "\u{1b}]133;D;\(status)\u{7}" : "" }
    var terminal = Terminal(size: .init(columns: 20, rows: 4))
    _ = terminal.write((escape + "?25l\(a)$ ls\r\n\(c)x\r\n\(d(0))\(a)$ false\r\n\(c)\(d(1))\(a)$ ").utf8)
    return terminal
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func aSessionThatMarksItsCommandsDrawsAsOneThatDoesntUntilOneFailsWhichDrawsARedDot() async throws {
    // In the Mac's 12 points of padding, the dot's left edge falls 3, 7 and 10 pixels in, and in the iPhone's 10
    // points, 2, 5 and 7.
    #if os(macOS)
    let lefts = [(1.0, 3), (2.0, 7), (3.0, 10)]
    #else
    let lefts = [(1.0, 2), (2.0, 5), (3.0, 7)]
    #endif
    for (scale, left) in lefts {
        let metrics = GridMetrics(scale: scale)
        let bar = try #require(metrics.commandBar)
        let size = Int(5 * scale)
        #expect(Int(bar.dot.x) == left && Int(bar.dot.size) == size && Int(bar.x) == left + Int(scale))
        // The dot and the bar share a middle, with no half pixel between them.
        #expect(2 * bar.x + bar.width == 2 * bar.dot.x + bar.dot.size)
        let canvas = metrics.canvas(for: .init(columns: 20, rows: 4))
        func draw(marked: Bool) async throws -> Pixels {
            try await OffscreenTerminal().draw(commandSession(marked: marked), theme: .dark, metrics: metrics,
                                               width: canvas.width, height: canvas.height)
        }
        let marked = try await draw(marked: true), plain = try await draw(marked: false)
        // Only the dot differs, square in the middle of `false`'s prompt row.
        let top = Int(metrics.y(2)) + (metrics.rowHeightPixels - size) / 2
        let differing = (0..<canvas.height).flatMap { y in
            (0..<canvas.width).compactMap { x in marked[x, y] != plain[x, y] ? (x, y) : nil }
        }
        #expect(differing.map(\.0).min() == left && differing.map(\.0).max() == left + size - 1)
        #expect(differing.map(\.1).min() == top && differing.map(\.1).max() == top + size - 1)
        let red = pack(TerminalTheme.dark.palette.ansi[1]), middle = left + size / 2
        #expect(marked[middle, top + size / 2] == red)
        // It's round, so a corner of its square takes less of the red than the middle of the edge beside it.
        func redness(_ x: Int, _ y: Int) -> Int { Int(marked[x, y] >> 16) - Int(plain[x, y] >> 16) }
        #expect(redness(left, top) < redness(middle, top) && redness(left, top + size - 1) < redness(left, top + size / 2))
    }
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func anAppearanceSwitchRecolorsAFailedCommandsDotWithoutBuildingItsRow() async throws {
    let host = try await OffscreenTerminal()
    let terminal = commandSession()
    let metrics = GridMetrics(scale: 2)
    let dot = try #require(metrics.commandBar?.dot)
    let x = Int(dot.x + dot.size / 2), y = Int(metrics.y(2) + dot.y + dot.size / 2)
    #expect(try host.draw(terminal, theme: .dark)[x, y] == pack(TerminalTheme.dark.palette.ansi[1]))
    let light = try host.draw(terminal, theme: .light)
    #expect(light.rowsPrepared == 0 && light[x, y] == pack(TerminalTheme.light.palette.ansi[1]))
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
func theHoveredBarShowsFaintlyAndTheLandedOneInTheAccentWhileAFailedCommandsHangsFromItsRedDot() async throws {
    let terminal = commandSession()
    let metrics = GridMetrics(scale: 2)
    let bar = try #require(metrics.commandBar)
    let x = Int(bar.x + bar.width / 2)
    func middle(_ row: Int) -> Int { Int(metrics.y(row)) + metrics.rowHeightPixels / 2 }
    let red = pack(TerminalTheme.dark.palette.ansi[1]), pink = Terminal.RGB(red: 255, green: 45, blue: 85)
    let plain = try await OffscreenTerminal().draw(terminal, theme: .dark)
    // White at 22% over the background, as the label color shows on a dark canvas.
    func hovering(_ row: Int) async throws -> Pixels {
        var viewport = viewport(terminal, metrics: metrics)
        viewport.hoverCommand(at: (1, Double(middle(row))))
        let host = try await OffscreenTerminal()
        // The bar fades in over 0.1 s, and a frame moves an animation on by at most half that.
        for time in [0, 1.0] { _ = try host.draw(&viewport, theme: .dark, at: time) }
        return try host.draw(&viewport, theme: .dark, at: 2)
    }
    let hovered = try await hovering(0)
    func faint(_ drawn: Pixels, _ y: Int) -> Bool {
        [0, 8, 16].allSatisfy { (shift: UInt32) in
            let blended = (Double(plain[x, y] >> shift & 0xff) * 0.78 + 255 * 0.22).rounded()
            return abs(Int(drawn[x, y] >> shift & 0xff) - Int(blended)) <= 1
        }
    }
    #expect(faint(hovered, middle(0)) && faint(hovered, middle(1)))
    var landing = viewport(terminal, metrics: metrics)
    landing.landedCommand = .init(prompt: 0)
    let landed = try await OffscreenTerminal().draw(&landing, theme: .dark, accent: pink)
    #expect(landed[x, middle(0)] == pack(pink) && landed[x, middle(1)] == pack(pink))
    // `false` failed, so its bar starts under its dot rather than at the top of its row, and the dot stays red.
    let failed = try await hovering(2)
    let dot = try #require(metrics.commandBar?.dot), top = Int(metrics.y(2))
    #expect(failed[x, top + Int(bar.inset)] == plain[x, top + Int(bar.inset)])
    #expect(failed[x, top + Int(dot.y + dot.size / 2)] == red && faint(failed, top + Int(dot.y + dot.size) + 1))
}

/// A frame of image 7 in a box 4 columns wide and 2 rows tall at the grid's top left, whose second row is selected.
/// Its rows bring their quads unless the renderer `kept` them.
private func imageFrame(_ images: [Viewport.Frame.Image], kept: Bool = false,
                        metrics: GridMetrics = .init(scale: 2)) -> Viewport.Frame {
    var frame = Viewport.Frame(glyphs: 0..<0, clip: metrics.clip(height: Probe.canvasHeight))
    frame.rows = (0..<2).map { row in
        let quad = Quad(x: metrics.x(0), y: 0, width: metrics.x(4) - metrics.x(0),
                        height: Float(metrics.rowHeightPixels), paint: UInt32(row * metrics.rowHeightPixels) << 16,
                        material: Material.image, effects: row == 1 ? Effect.dim : 0, glyph: 7)
        return .init(id: UInt32(row), top: metrics.y(row), quads: kept ? nil : [quad])
    }
    frame.images = images
    return frame
}

/// Each texel of a picture its own opaque color.
private func texel(_ x: Int, _ y: Int) -> Terminal.RGB {
    Terminal.RGB(red: UInt8(40 + x * 3), green: UInt8(40 + y * 3), blue: 200)
}

/// A PNG of `width` × `height` texels in sRGB, each the color and opacity `pixel` gives it.
private func picture(width: Int, height: Int,
                     pixel: (Int, Int) -> (color: Terminal.RGB, alpha: UInt8) = { (texel($0, $1), 255) }) throws -> [UInt8] {
    let bytes = (0..<height).flatMap { y in
        (0..<width).flatMap { x -> [UInt8] in
            let (color, alpha) = pixel(x, y)
            return [color.red, color.green, color.blue].map { UInt8(Int($0) * Int(alpha) / 255) } + [alpha]
        }
    }
    let image = try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let data = NSMutableData()
    let png = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(png, image, nil)
    #expect(CGImageDestinationFinalize(png))
    return [UInt8](data as Data)
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"), .timeLimit(.minutes(1)))
func anImageDrawsEachPixelFromItsTexelOnceItsTextureIsReady() async throws {
    let host = try await OffscreenTerminal()
    let metrics = GridMetrics(scale: 2), black = Terminal.RGB(red: 0, green: 0, blue: 0)
    let left = Int(metrics.x(0)), top = Int(metrics.y(0))
    let box = (width: Int(metrics.x(4)) - left, height: 2 * metrics.rowHeightPixels)
    // The picture is narrower than its box, so it sits 4 pixels in from each side.
    let width = box.width - 8
    let image = Viewport.Frame.Image(id: 7, version: 1, x: 4, y: 0, width: width, height: box.height,
                                     textureWidth: width, textureHeight: box.height,
                                     png: try picture(width: width, height: box.height))
    let waiting = try host.render(imageFrame([image]), background: black)
    #expect((0..<box.height).allSatisfy { y in (0..<box.width).allSatisfy { waiting[left + $0, top + y] == 0 } })
    await host.imageReady()
    let listed = Viewport.Frame.Image(id: 7, version: 1, x: 4, y: 0, width: width, height: box.height,
                                      textureWidth: width, textureHeight: box.height, png: nil)
    let drawn = try host.render(imageFrame([listed], kept: true), background: black)
    var wrong: [(x: Int, y: Int)] = []
    for y in 0..<box.height {
        for x in 0..<box.width {
            let color = (4..<(4 + width)).contains(x) ? texel(x - 4, y) : black
            // The selected row shows the picture at 70%.
            let opacity = y < metrics.rowHeightPixels ? 1 : 0.7
            let expected = [color.red, color.green, color.blue].map { Int((Double($0) * opacity).rounded()) }
            let pixel = drawn[left + x, top + y]
            let channels = [Int(pixel >> 16), Int(pixel >> 8 & 0xff), Int(pixel & 0xff)]
            if zip(channels, expected).contains(where: { abs($0 - $1) > 1 }) { wrong.append((x, y)) }
        }
    }
    #expect(wrong.isEmpty, "\(wrong.count) pixels differ, first at \(wrong.first.map { "\($0)" } ?? "")")
}

@MainActor
@Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"), .timeLimit(.minutes(1)))
func anImageKeepsItsTextureThroughAStartOverAndItsBuffersNewPictureUntilItDecodesAndGoesOnceUnlisted() async throws {
    let host = try await OffscreenTerminal()
    let metrics = GridMetrics(scale: 2), black = Terminal.RGB(red: 0, green: 0, blue: 0)
    let width = Int(metrics.x(4) - metrics.x(0)), height = 2 * metrics.rowHeightPixels
    let image = Viewport.Frame.Image(id: 7, version: 1, x: 0, y: 0, width: width, height: height,
                                     textureWidth: width, textureHeight: height,
                                     png: try picture(width: width, height: height))
    let (x, y) = (Int(metrics.x(0)), Int(metrics.y(0)))
    _ = try host.render(imageFrame([image]), background: black)
    await host.imageReady()
    // A resize starts the rows over, and the frame after it carries the PNG again, which draws at once.
    host.renderer.startOver()
    #expect(try host.render(imageFrame([image]), background: black)[x, y] == pack(texel(0, 0)))

    // A new picture for the image draws the old one until it decodes. Its texture is half the size of its rectangle,
    // as a smaller PNG's is, and stretches over the whole of it.
    let pink = Terminal.RGB(red: 230, green: 60, blue: 140)
    let replaced = Viewport.Frame.Image(id: 7, version: 2, x: 0, y: 0, width: width, height: height,
                                        textureWidth: width / 2, textureHeight: height / 2,
                                        png: try picture(width: width / 2, height: height / 2) { _, _ in (pink, 255) })
    #expect(try host.render(imageFrame([replaced], kept: true), background: black)[x, y] == pack(texel(0, 0)))
    await host.imageReady()
    let stretched = try host.render(imageFrame([replaced], kept: true), background: black)
    let corners = [(x, y), (x + width - 1, y), (x, y + metrics.rowHeightPixels - 1),
                   (x + width - 1, y + metrics.rowHeightPixels - 1)]
    #expect(corners.allSatisfy { stretched[$0.0, $0.1] == pack(pink) })

    // The other buffer's image with the id is a different picture, so nothing draws until it decodes.
    let covering = Viewport.Frame.Image(id: 7, version: 3, x: 0, y: 0, width: width, height: height,
                                        textureWidth: width, textureHeight: height, alternate: true,
                                        png: try picture(width: width, height: height))
    #expect(try host.render(imageFrame([covering], kept: true), background: black)[x, y] == 0)
    await host.imageReady()
    #expect(try host.render(imageFrame([covering], kept: true), background: black)[x, y] == pack(texel(0, 0)))
    #expect(try host.render(imageFrame([replaced], kept: true), background: black)[x, y] == 0)

    _ = try host.render(imageFrame([], kept: true), background: black)
    #expect(try host.render(imageFrame([image], kept: true), background: black)[x, y] == 0)
}

#if os(macOS)
/// A program capture from Tests/Fixtures/reference, with the events the browser view's comparison plays.
private struct Capture: Decodable {
    struct Event: Decodable {
        struct Size: Decodable { let columns, rows: Int }
        let bytes: String?
        let resize: Size?
        let checkpoint: Bool?
    }
    let columns, rows: Int
    let events: [Event]?
}

private let browserReferences = ProcessInfo.processInfo.environment["THRUSH_BROWSER_REFERENCES"]

/// Draws every program capture at each checkpoint as the Mac view does, in both default themes, for
/// Wasm/test/browser to compare the browser view with. Each frame is a PNG at the capture's path, then its event's
/// index and theme, such as `workflows/git/12-dark.png`. Find's pop and a copy's glow, part way through, a failed
/// command and an image are `animations/pop-dark.png` and the like. `font.css` gives a browser without the system's monospaced
/// font its four styles from their files, at the weight and variations Core Text draws them with.
@MainActor
@Test(.enabled(if: browserReferences != nil, "Set THRUSH_BROWSER_REFERENCES to a directory to write them"))
func writesTheBrowserViewsReferences() async throws {
    let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/reference")
    let output = URL(filePath: try #require(browserReferences))
    let metrics = GridMetrics(scale: 2)
    let faces = [(false, false), (true, false), (false, true), (true, true)].map { bold, italic in
        let font = GridMetrics.font(family: nil, size: metrics.pointSize, bold: bold, italic: italic)
        // The system font doesn't say where its files are, and these are the ones in /System/Library/Fonts.
        let file = italic ? "SFNSMonoItalic.ttf" : "SFNSMono.ttf"
        let axes = (CTFontCopyVariation(font) as? [NSNumber: NSNumber] ?? [:]).map { axis, value in
            (tag: String(decoding: withUnsafeBytes(of: axis.uint32Value.bigEndian) { Array($0) }, as: UTF8.self),
             value: value.doubleValue)
        }.sorted { $0.tag < $1.tag }
        return """
            @font-face { font-family: "SF Mono"; src: url("/fonts/\(file)"); \
            font-weight: \(axes.first { $0.tag == "wght" }?.value ?? 400); \
            font-style: \(italic ? "italic" : "normal"); \
            font-variation-settings: \(axes.map { "\"\($0.tag)\" \($0.value)" }.joined(separator: ", ")); }

            """
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    try faces.joined().write(to: output.appending(path: "font.css"), atomically: true, encoding: .utf8)
    let paths = try FileManager.default.subpathsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".capture.json") }
    for path in paths {
        let capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: fixtures.appending(path: path)))
        guard let events = capture.events else { continue }
        let directory = output.appending(path: String(path.dropLast(".capture.json".count)))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // A renderer keeps the rows it drew for one terminal.
        let host = try await OffscreenTerminal()
        var terminal = Terminal(size: .init(columns: capture.columns, rows: capture.rows))
        for (index, event) in events.enumerated() {
            if let size = event.resize { terminal.resize(to: .init(columns: size.columns, rows: size.rows)) }
            if let bytes = event.bytes { _ = terminal.write(try #require(Data(base64Encoded: bytes))) }
            guard event.checkpoint == true else { continue }
            let snapshot = terminal.snapshot()
            let canvas = metrics.canvas(for: terminal.size)
            for (name, theme) in [("dark", TerminalTheme.dark), ("light", .light)] {
                // The view clears with the background a program sets, once it takes the copy in a window.
                let background = snapshot.programColors.resolve(.background, palette: theme.palette, cursor: theme.cursor)
                let pixels = try host.draw(snapshot, theme: theme, width: canvas.width, height: canvas.height,
                                           background: background)
                try write(pixels, width: canvas.width, height: canvas.height,
                          to: directory.appending(path: "\(index)-\(name).png"))
            }
        }
    }
    // Find's pop on the bottom row four refreshes of a 60 Hz display in, then a copy's glow over the match find
    // selects as it ends, as the browser's page draws them, each theme on a view of its own. Then a failed command's
    // part of the command bar, on another. Last, an image beside text once its texture is ready, on another. It's as
    // tall as its box and narrower, so it draws at its own size and the browser resamples nothing, 5 pixels in from
    // each side. Its quarters differ, so a flip shows, and the bottom right lets half the background through.
    // `animations/image.png` is the PNG it shows, for the browser to send.
    let animations = output.appending(path: "animations")
    try FileManager.default.createDirectory(at: animations, withIntermediateDirectories: true)
    let box = (width: Int((6 * metrics.advancePixels).rounded()), height: 3 * metrics.rowHeightPixels)
    let image = try picture(width: box.width - 10, height: box.height) { x, y in
        switch (x < (box.width - 10) / 2, y < box.height / 2) {
        case (true, true): (Terminal.RGB(red: 230, green: 50, blue: 50), 255)
        case (false, true): (Terminal.RGB(red: 40, green: 190, blue: 90), 255)
        case (true, false): (Terminal.RGB(red: 50, green: 90, blue: 230), 255)
        case (false, false): (Terminal.RGB(red: 255, green: 255, blue: 255), 128)
        }
    }
    try Data(image).write(to: animations.appending(path: "image.png"))
    for (name, theme) in [("dark", TerminalTheme.dark), ("light", .light)] {
        let host = try await OffscreenTerminal()
        var terminal = Terminal(size: .init(columns: 20, rows: 2))
        // The arrow draws across the space after it, which the match covers too.
        _ = terminal.write((escape + "?25la \u{2192} b\r\nok \u{2192} go").utf8)
        let canvas = metrics.canvas(for: terminal.size)
        var viewport = viewport(terminal, metrics: metrics)
        _ = try host.draw(&viewport, theme: theme, width: canvas.width, height: canvas.height, at: 6)
        viewport.findNext("\u{2192} go", matchCase: true)
        var pop: Pixels?
        for refresh in 0...4 {
            pop = try host.draw(&viewport, theme: theme, width: canvas.width, height: canvas.height,
                                at: 12 + Double(refresh) / 60)
        }
        try write(try #require(pop), width: canvas.width, height: canvas.height,
                  to: animations.appending(path: "pop-\(name).png"))
        viewport.endFind()
        viewport.copyGlow.start()
        let glow = try host.draw(&viewport, theme: theme, width: canvas.width, height: canvas.height, at: 18)
        try write(glow, width: canvas.width, height: canvas.height, to: animations.appending(path: "glow-\(name).png"))
        let commands = metrics.canvas(for: .init(columns: 20, rows: 4))
        let failed = try await OffscreenTerminal().draw(commandSession(), theme: theme, width: commands.width,
                                                        height: commands.height)
        try write(failed, width: commands.width, height: commands.height,
                  to: animations.appending(path: "failed-\(name).png"))
        let pictured = try await OffscreenTerminal()
        var session = Terminal(size: .init(columns: 20, rows: 4))
        _ = session.write(imageSession(image).utf8)
        _ = try pictured.draw(session.snapshot(), theme: theme, width: commands.width, height: commands.height)
        await pictured.imageReady()
        let shown = try pictured.draw(session.snapshot(), theme: theme, width: commands.width, height: commands.height)
        try write(shown, width: commands.width, height: commands.height, to: animations.appending(path: "image-\(name).png"))
    }
}

/// What toy sends to show `png` as image 42 in a box 6 columns wide and 3 rows tall: the PNG, then a row of
/// placeholders for each row of the box, which take their columns from the first, with text beside and under it.
private func imageSession(_ png: [UInt8]) -> String {
    let marks = ["\u{305}", "\u{30D}", "\u{30E}"]
    let rows = (0..<3).map { row in "\u{1b}[38;5;42m\u{10EEEE}\(marks[row])\(marks[0])" + String(repeating: "\u{10EEEE}", count: 5) }
    return escape + "?25l\u{1b}_Ga=T,U=1,f=100,q=2,i=42,c=6,r=3;\(Data(png).base64EncodedString())\u{1b}\\"
        + rows[0] + escape + "m Ada\r\n" + rows[1] + escape + "m " + escape + "1mbold\r\n" + rows[2] + escape + "m\r\nunder it"
}

/// Writes the Metal view's BGRA pixels, opaque and in sRGB, as a PNG.
private func write(_ pixels: Pixels, width: Int, height: Int, to file: URL) throws {
    let image = try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little),
        provider: CGDataProvider(data: Data(pixels.bytes) as CFData)!, decode: nil, shouldInterpolate: false,
        intent: .defaultIntent))
    let png = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(png, image, nil)
    #expect(CGImageDestinationFinalize(png))
}
#endif
