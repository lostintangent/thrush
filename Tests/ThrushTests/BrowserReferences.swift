#if os(macOS)
import ImageIO
import SwiftUI
import Testing
@testable import ThrushCore
import ThrushFixtures
@testable import Thrush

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

nonisolated private let browserReferences = ProcessInfo.processInfo.environment["THRUSH_BROWSER_REFERENCES"]

/// Draws every program capture at each checkpoint as the Mac view does, in both default themes, for
/// Wasm/test/browser to compare the browser view with. Each frame is a PNG at the capture's path, then its event's
/// index and theme, such as `workflows/git/12-dark.png`. Find's pop and a copy's glow, part way through, a failed
/// command and an image are `animations/pop-dark.png` and the like. `font.css` gives a browser without the system's monospaced
/// font its four styles from their files, at the weight and variations Core Text draws them with.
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
        var terminal = Terminal(columns: capture.columns, rows: capture.rows)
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
        var terminal = Terminal(columns: 20, rows: 2)
        // The arrow draws across the space after it, which the match covers too.
        terminal.write("\(esc)[?25la \u{2192} b\r\nok \u{2192} go")
        let canvas = metrics.canvas(for: terminal.size)
        var viewport = viewport(terminal, metrics: metrics)
        _ = try host.draw(&viewport, theme: theme, width: canvas.width, height: canvas.height, at: 6)
        viewport.find("\u{2192} go", matchCase: true, next: true)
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
        let session = Terminal(columns: 20, rows: 4, imageSession(image))
        _ = try pictured.draw(session, theme: theme, width: commands.width, height: commands.height)
        await pictured.imageReady()
        let shown = try pictured.draw(session, theme: theme, width: commands.width, height: commands.height)
        try write(shown, width: commands.width, height: commands.height, to: animations.appending(path: "image-\(name).png"))
    }
}

/// What toy sends to show `png` as image 42 in a box 6 columns wide and 3 rows tall: the PNG, then a row of
/// placeholders for each row of the box, which take their columns from the first, with text beside and under it.
private func imageSession(_ png: [UInt8]) -> String {
    let marks = ["\u{305}", "\u{30D}", "\u{30E}"]
    let rows = marks.map { row in
        "\(esc)[38;5;42m\u{10EEEE}\(row)\(marks[0])" + String(repeating: "\u{10EEEE}", count: 5)
    }
    return "\(esc)[?25l\(esc)_Ga=T,U=1,f=100,q=2,i=42,c=6,r=3;\(Data(png).base64EncodedString())\(esc)\\"
        + rows[0] + "\(esc)[m Ada\r\n" + rows[1] + "\(esc)[m \(esc)[1mbold\r\n" + rows[2] + "\(esc)[m\r\nunder it"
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
