import CoreText
import Foundation
import Testing
@testable import ThrushApp

@MainActor struct TerminalSettingsTests {
    @Test func theFamilyPickerListsOnlyMonospacedFontsWithLetters() throws {
        let symbols = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Resources/Fonts/SymbolsNerdFontMono-Regular.ttf").standardizedFileURL
        CTFontManagerRegisterFontsForURL(symbols as CFURL, .process, nil)
        defer { CTFontManagerUnregisterFontsForURL(symbols as CFURL, .process, nil) }

        let families = TerminalSettings.monospacedFamilies()
        #expect(families.contains("Menlo") && families.contains("Monaco"))
        #expect(!families.contains("Helvetica"), "A proportional font draws a ragged grid.")
        #expect(!families.contains("Symbols Nerd Font Mono"), "The app's icon font has no letters to type in.")
    }
}
