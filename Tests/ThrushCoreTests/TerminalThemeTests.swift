import Foundation
import Testing
@testable import ThrushCore

@Test func luminanceFollowsWCAGForEveryComponent() {
    for component in 0...255 {
        let value = Double(component) / 255
        let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        let gray = UInt8(component), wcag = 0.2126 * linear + 0.7152 * linear + 0.0722 * linear
        // The core finds the power without pow, so it agrees to 15 significant digits.
        #expect(abs(Terminal.RGB(red: gray, green: gray, blue: gray).luminance - wcag) <= 1e-15 * wcag)
    }
}

/// A background the program sets draws opaque, from a frame that setting or restoring it draws, and asking for it
/// draws none.
@Test func aBackgroundTheProgramSetsDrawsOpaque() {
    var terminal = Terminal(size: .init(columns: 4, rows: 1))
    let glass = TerminalTheme(palette: TerminalTheme.dark.palette, cursor: TerminalTheme.dark.cursor,
                              selection: TerminalTheme.dark.selection, backgroundOpacity: 0.7)
    func drew(_ text: String) -> Bool {
        let generation = terminal.generation
        _ = terminal.write(text.utf8)
        return terminal.generation != generation
    }
    #expect(glass.backgroundOpacity(under: terminal.programColors) == 0.7)
    #expect(drew("\u{1b}]11;rgb:13/1d/27\u{7}") && glass.backgroundOpacity(under: terminal.programColors) == 1)
    #expect(!drew("\u{1b}]11;?\u{7}"))
    #expect(drew("\u{1b}]111\u{7}") && glass.backgroundOpacity(under: terminal.programColors) == 0.7)
}
