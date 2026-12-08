import AppKit
import CoreText
import SwiftUI
import Testing
import Thrush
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

    /// Glass costs no ink its contrast, and moves only the inks that need it, as design.md's Glass gives them.
    @Test func glassDeepensJustTheInksItWouldCostContrast() {
        func rgb(_ hex: UInt32) -> Terminal.RGB {
            .init(red: UInt8(hex >> 16), green: UInt8(truncatingIfNeeded: hex >> 8), blue: UInt8(truncatingIfNeeded: hex))
        }
        #expect(Theme.thrush.onGlass(.dark) == .dark)
        var whites = TerminalTheme.light.palette.ansi
        (whites[7], whites[15]) = (rgb(0x646C72), rgb(0x6B6B6B))
        #expect(Theme.thrush.onGlass(.light).palette.ansi == whites)
        #expect(Theme.thrush.onGlass(.light).palette.foreground == TerminalTheme.light.palette.foreground)

        // Solarized Light's yellow keeps the 2.98:1 it has on its own background. Its orange rounds to `#BC4413`,
        // just short of its 4.27:1, so it takes the next color along the move.
        let solarized = [0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
                         0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3]
        let light = TerminalTheme(palette: .init(foreground: rgb(0x657B83), background: rgb(0xFDF6E3),
                                                 ansi: solarized.map { rgb(UInt32($0)) }),
                                  cursor: rgb(0x586E75), selection: rgb(0xEEE8D5)).deepenedForGlass()
        #expect(light.palette.ansi[3] == rgb(0xA87F00))
        #expect(light.palette.ansi[9] == rgb(0xBB4413))
    }

    /// Font's page shows each family on every terminal as the selection moves, keeps the one chosen, and puts back
    /// the one in use when it closes without a choice.
    @Test func fontsShowTheSelectedFamilyAndPutBackTheOneInUse() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "fontFamily")
        defer { defaults.set(saved, forKey: "fontFamily") }
        defaults.set("Monaco", forKey: "fontFamily")
        let list = try #require(Setting.font.choices)
        let rows = list.sections("").flatMap(\.rows)
        #expect(rows.first?.title == "SF Mono" && list.chosen == "Monaco")
        let menlo = try #require(rows.first { $0.id == "Menlo" })
        list.preview?(menlo)
        #expect(TerminalSettings().fontFamily == "Menlo")
        list.cancel?()
        #expect(TerminalSettings().fontFamily == "Monaco")
        menlo.perform(false)
        #expect(TerminalSettings().fontFamily == "Menlo")
    }
}
