import AppKit
import Carbon.HIToolbox
import Testing
@testable import ThrushApp

@MainActor struct QuickTerminalTests {
    /// A laptop's screen with a 33 pt menu bar and the Dock along its bottom, and a larger screen above and to its
    /// right.
    let laptop = (frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                  visible: CGRect(x: 0, y: 70, width: 1512, height: 879))
    let above = (frame: CGRect(x: 1512, y: 982, width: 2560, height: 1440),
                 visible: CGRect(x: 1512, y: 982, width: 2560, height: 1415))

    @Test func theSheetHangsUnderTheMenuBarInsideTheScreensSides() {
        #expect(QuickTerminal.frame(on: laptop.frame, visible: laptop.visible, share: 0.45)
            == CGRect(x: 8, y: 943 - 442, width: 1496, height: 442))
        #expect(QuickTerminal.frame(on: above.frame, visible: above.visible, share: 0.45)
            == CGRect(x: 1520, y: 2391 - 648, width: 2544, height: 648))
    }

    @Test func aDraggedHeightStaysBetweenAFewRowsAndTheDock() {
        let short = QuickTerminal.frame(on: laptop.frame, visible: laptop.visible, share: 0.01)
        #expect(short.height == QuickTerminal.minimumHeight && short.maxY == 943)
        let tall = QuickTerminal.frame(on: laptop.frame, visible: laptop.visible, share: 1.5)
        #expect(tall.minY == 76 && tall.maxY == 943)
    }

    @Test func aHotkeyNeedsAModifierOtherThanShiftOrAFunctionKey() throws {
        func press(_ keyCode: Int, _ characters: String, _ modifiers: NSEvent.ModifierFlags) -> Hotkey? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters,
                             isARepeat: false, keyCode: UInt16(keyCode)).flatMap(Hotkey.init)
        }
        #expect(press(kVK_ANSI_Grave, "`", .control)?.description == "⌃`")
        #expect(press(kVK_ANSI_T, "t", [.command, .option])?.description == "⌥⌘T")
        #expect(press(kVK_F5, "\u{F708}", [])?.description == "F5")
        #expect(press(kVK_Space, " ", .option)?.description == "⌥Space")
        #expect(press(kVK_ANSI_A, "a", []) == nil && press(kVK_ANSI_A, "A", .shift) == nil)
    }

    @Test func settingsKeepAHotkeyAsItsKeyCodeAndHowItReads() throws {
        let hotkey = Hotkey(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.shift, .control], key: "`")
        #expect(hotkey.rawValue == "50 ⌃⇧`")
        #expect(Hotkey(rawValue: hotkey.rawValue) == hotkey)
        // A key that reads as a modifier's symbol is still the key.
        #expect(Hotkey(rawValue: "50 ⌃⌘")?.key == "⌘")
        #expect(Hotkey(rawValue: "⌃`") == nil)
    }
}
