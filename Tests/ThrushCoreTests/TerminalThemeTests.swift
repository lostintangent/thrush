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

/// A theme's text reads on the opaque backing its controls take under Reduce Transparency, light or dark.
@Test func anyThemesTextReadsOnItsOpaqueBacking() {
    func theme(_ text: Terminal.RGB, on background: Terminal.RGB) -> TerminalTheme {
        TerminalTheme(palette: .init(foreground: text, background: background, ansi: TerminalTheme.dark.palette.ansi),
                      cursor: text, selection: text)
    }
    let ink = Terminal.RGB(red: 0x1f, green: 0x23, blue: 0x28), paper = Terminal.RGB(red: 255, green: 255, blue: 255)
    for theme in [.dark, .light, theme(ink, on: paper), theme(paper, on: ink)] {
        let levels = [theme.palette.foreground, theme.opaqueBacking].map { $0.luminance + 0.05 }
        #expect(levels.max()! / levels.min()! > 4.5)
    }
}
