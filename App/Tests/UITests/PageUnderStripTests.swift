import AppKit
import XCTest

/// A page beside a terminal runs up under the strip, with its content starting below it, and the strip's row above it
/// takes the page's own color: a dark page's, a page that sets none, a page whose color is on an inner element and a
/// sticky header's. Each is kept at rest and scrolled, so the seam with the terminal can be judged.
final class PageUnderStripTests: AppTestCase {
    func testThePagesColorRunsUpUnderTheStrip() throws {
        try launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        app.typeText("site=$(mktemp -d); python3 - $site <<'EOF'\n")
        for line in [
            "import sys",
            "lines = ''.join(f'<p>Line {i}, long enough to scroll.</p>' for i in range(80))",
            "style = '<style>p, h1 { max-width: 200px }</style>'",
            "pages = {'dark': '<style>html { background: #0E1620; color: #D8E0EA }</style><h1>Dark page</h1>' + lines,",
            "  'bare': '<h1>Bare page</h1>' + lines,",
            "  'inner': '<style>body { margin: 0 } main { background: #1F4D3A; color: #fff; padding: 1px 16px }</style><main><h1>Inner page</h1>' + lines + '</main>',",
            "  'sticky': '<style>body { margin: 0 } header { position: sticky; top: 0; background: #24292F; color: #fff; padding: 16px }</style><header>Sticky header</header><h1>Sticky page</h1>' + lines}",
            "for name, body in pages.items(): open(f'{sys.argv[1]}/{name}.html', 'w').write(f'<!doctype html><meta charset=utf-8><title>{name}</title>{style}{body}')",
            "EOF",
        ] { app.typeText(line + "\n") }
        // http.server without the name lookup it makes as it binds, which can raise macOS's local network prompt.
        app.typeText("port=$(python3 -c 'import socket; s = socket.socket(); s.bind((\"127.0.0.1\", 0)); " +
                     "print(s.getsockname()[1])'); python3 -c 'import runpy, socket; socket.getfqdn = lambda name: name; " +
                     "runpy.run_module(\"http.server\", run_name=\"__main__\")' $port --bind 127.0.0.1 --directory $site " +
                     "2> /dev/null & echo \"port=$port.\"\n")
        var port = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            port = text.firstMatch(of: /port=(\d+)\./).map { String($0.1) } ?? ""
            return !port.isEmpty
        }, "The shell should print a free port. \(app.debugDescription)")
        Thread.sleep(forTimeInterval: 1)
        for (index, name) in ["Dark", "Bare", "Inner", "Sticky"].enumerated() {
            app.typeKey("l", modifierFlags: .command)
            XCTAssertTrue(window.textFields.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            app.typeKey("a", modifierFlags: .command)
            app.typeText("http://127.0.0.1:\(port)/\(name.lowercased()).html")
            // The first page opens in a split beside the terminal, and each after it in its place.
            app.typeKey(.return, modifierFlags: index == 0 ? .option : [])
            let heading = app.webViews.staticTexts["\(name) page"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 20), app.debugDescription)
            XCTAssertGreaterThanOrEqual(heading.frame.minY, window.frame.minY + 52, "A page's content should start below the strip.")
            let page = app.webViews.firstMatch.frame
            save("under-strip-\(name.lowercased())")
            // The page runs up under the strip, so the row above a page whose own background shows below the strip is
            // that color, not the gray or white WebKit paints there without the app's private call.
            if name == "Dark" || name == "Bare" {
                let shot = window.screenshot()
                let x = page.maxX - window.frame.minX - 16
                let row = color(at: CGPoint(x: x, y: 26), in: shot, of: window)
                let below = color(at: CGPoint(x: x, y: 112), in: shot, of: window)
                XCTAssertTrue(matches(row, below), "The row over the \(name.lowercased()) page should be its color: \(row) over \(below).")
            }
            app.typeKey(.pageDown, modifierFlags: [])
            save("under-strip-\(name.lowercased())-scrolled")
        }
    }

    /// The color at a point in the window, in its points from its top left.
    private func color(at point: CGPoint, in shot: XCUIScreenshot, of window: XCUIElement) -> String {
        guard let data = shot.image.tiffRepresentation, let image = NSBitmapImageRep(data: data),
              let color = image.colorAt(x: Int(point.x * CGFloat(image.pixelsWide) / window.frame.width),
                                        y: Int(point.y * CGFloat(image.pixelsHigh) / window.frame.height))?
                .usingColorSpace(.sRGB) else { return "none" }
        return String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()),
                      Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
    }

    /// Whether two colors differ by at most 3 in each channel.
    private func matches(_ a: String, _ b: String) -> Bool {
        func channels(_ hex: String) -> [Int] {
            stride(from: 1, to: 7, by: 2).compactMap { Int(hex.dropFirst($0).prefix(2), radix: 16) }
        }
        let (x, y) = (channels(a), channels(b))
        return x.count == 3 && y.count == 3 && zip(x, y).allSatisfy { abs($0 - $1) <= 3 }
    }
}
