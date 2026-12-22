#if os(iOS)
import Testing
import ThrushCore
@testable import Thrush
import UIKit

@MainActor
@Test func phoneTextInputCommitsMarkedTextExactlyOnce() throws {
    let terminal = Terminal(size: .init(columns: 40, rows: 20))
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let input = view.phoneInput
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(terminal.encode($0)) }
    input.synchronize(cursorRect: .init(x: 92, y: 44, width: 8, height: 18), fontFamily: nil, pointSize: 13,
                      theme: .dark, ink: TerminalTheme.dark.palette.foreground, paper: TerminalTheme.dark.palette.background)

    input.setMarkedText("つ", selectedRange: NSRange(location: 1, length: 0))
    input.setMarkedText("つばさ", selectedRange: NSRange(location: 3, length: 0))
    #expect(input.markedTextRange != nil)
    #expect(input.frame.minX == 92 && input.frame.minY == 44)
    #expect(sent.isEmpty)
    input.synchronize(cursorRect: .init(x: 92, y: 44, width: 8, height: 18), fontFamily: nil, pointSize: 13,
                      theme: .light, ink: TerminalTheme.light.palette.foreground, paper: TerminalTheme.light.palette.background)
    #expect(input.markedTextRange != nil && input.text == "つばさ")
    input.insertText("翼")
    input.unmarkText()
    #expect(sent == [Array("翼".utf8)])
    #expect(input.markedTextRange == nil && input.text.isEmpty)

    input.setMarkedText("鳥", selectedRange: NSRange(location: 1, length: 0))
    input.unmarkText()
    input.unmarkText()
    #expect(sent == [Array("翼".utf8), Array("鳥".utf8)])

    input.setMarkedText("とり", selectedRange: NSRange(location: 2, length: 0))
    input.cancelPendingInput()
    input.unmarkText()
    #expect(sent.count == 2)

    input.insertText("🐦")
    input.deleteBackward()
    input.insertText("\n")
    #expect(Array(sent.suffix(3)) == [Array("🐦".utf8), [0x7F], [0x0D]])
}

@MainActor
@Test func phoneTextInputOffersNothingToUndo() throws {
    let terminal = Terminal(size: .init(columns: 40, rows: 20))
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    view.display(terminal)
    window.makeKeyAndVisible()
    try #require(view.focusInput())
    let input = view.phoneInput
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(terminal.encode($0)) }
    // Shake to Undo and ⌘Z look for a responder that can undo. UIKit's own steps would
    // describe text the shell already has, and undoing them throws.
    let undo = Selector(("undo:"))
    input.insertText("a")
    input.setMarkedText("つ", selectedRange: NSRange(location: 1, length: 0))
    #expect(input.target(forAction: undo, withSender: nil) == nil)
    input.unmarkText()
    #expect(input.target(forAction: undo, withSender: nil) == nil)
    #expect(sent == [Array("a".utf8), Array("つ".utf8)])
}

@MainActor
@Test func phoneKeyRowAndHardwareKeysUseTerminalModes() throws {
    var terminal = Terminal(size: .init(columns: 40, rows: 20))
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let input = view.phoneInput
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(terminal.encode($0)) }
    let keyRow = try #require(input.inputAccessoryView)
    let stack = try #require(buttonStack(keyRow))
    let buttons = stack.arrangedSubviews.compactMap { $0 as? UIButton }
    let control = try #require(buttons.first { $0.accessibilityLabel == "Control" })
    let arrow = try #require(buttons.first { $0.accessibilityLabel == "Up arrow" })
    #expect(buttons.count == 8)
    keyRow.frame = .init(x: 0, y: 0, width: 320, height: KeyRow.height(compact: false))
    keyRow.layoutIfNeeded()
    #expect(buttons.allSatisfy { $0.bounds.width >= 44 && $0.bounds.height >= 44 })

    control.sendActions(for: .touchUpInside)
    #expect(control.accessibilityTraits.contains(.selected))
    input.insertText("c")
    #expect(!control.accessibilityTraits.contains(.selected))
    arrow.sendActions(for: .touchUpInside)
    _ = terminal.write(Array("\u{1B}[?1h".utf8))
    arrow.sendActions(for: .touchUpInside)
    control.sendActions(for: .touchUpInside)
    arrow.sendActions(for: .touchUpInside)
    #expect(sent == [[3], [27, 91, 65], [27, 79, 65], [27, 91, 49, 59, 53, 65]])

    control.sendActions(for: .touchUpInside)
    input.cancelPendingInput()
    #expect(!control.accessibilityTraits.contains(.selected))

    let (key, modifiers) = try #require(PhoneTerminalInput.hardwareKey(.keyboardLeftArrow, characters: "", flags: [.alternate, .shift]))
    #expect(terminal.encode(.key(key, modifiers: modifiers)) == [27, 91, 49, 59, 52, 68])
    #expect(PhoneTerminalInput.hardwareKey(.keyboardE, characters: "e", flags: [.alternate]) == nil)
    let lineStart = try #require(input.keyCommands?.first {
        $0.input == UIKeyCommand.inputLeftArrow && $0.modifierFlags == .command
    })
    _ = input.perform(try #require(lineStart.action), with: lineStart)
    #expect(sent.last == [1])
    _ = terminal.write(Array("\u{1B}[?1049h".utf8))
    view.display(terminal)
    let selectToEnd = try #require(input.keyCommands?.first {
        $0.input == UIKeyCommand.inputRightArrow && $0.modifierFlags == [.command, .shift]
    })
    _ = input.perform(try #require(selectToEnd.action), with: selectToEnd)
    #expect(sent.last == Array("\u{1B}[1;2F".utf8))
    let shortcut = try #require(input.keyCommands?.first { $0.input == "a" && $0.modifierFlags == .control })
    #expect(shortcut.wantsPriorityOverSystemBehavior)
    let action = try #require(shortcut.action)
    _ = input.perform(action, with: shortcut)
    #expect(sent.last == [1])
    input.setMarkedText("つ", selectedRange: NSRange(location: 1, length: 0))
    #expect(!input.canPerformAction(action, withSender: shortcut))
}

@MainActor
@Test func phonePasteUsesThePastePath() async throws {
    var terminal = Terminal(size: .init(columns: 40, rows: 20))
    _ = terminal.write(Array("\u{1B}[?2004h".utf8))
    let view = TerminalMetalView(frame: .zero)
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(terminal.encode($0)) }
    // Exercise UIKit's paste coordinator without touching the user's system pasteboard.
    let provider = NSItemProvider(object: "a\nb" as NSString)
    view.phoneInput.paste(itemProviders: [provider])
    try await waitFor("the paste") { !sent.isEmpty }
    #expect(sent == [Array("\u{1B}[200~a\rb\u{1B}[201~".utf8)])
}

@MainActor
@Test func theModifierKeyRaisesAChooserThatArmsOneModifier() throws {
    let window = testWindow(.init(x: 0, y: 0, width: 402, height: 874))
    let host = UIView(frame: window.bounds)
    // The row floats in the keyboard's own window, here lower on the screen than the terminal's.
    let keyboard = testWindow(.init(x: 0, y: 100, width: 402, height: 874))
    let keyRow = KeyRow(host: host, onKey: { _ in }, onHide: {}, onMove: {})
    window.addSubview(host)
    keyboard.addSubview(keyRow)
    window.isHidden = false
    keyboard.isHidden = false
    defer { window.isHidden = true; keyboard.isHidden = true }
    keyRow.frame = .init(x: 0, y: 400, width: 402, height: KeyRow.height(compact: false))
    keyRow.layoutIfNeeded()
    let modifier = try #require(buttonStack(keyRow)?.arrangedSubviews.first { $0.accessibilityIdentifier == "terminal.modifier" } as? UIButton)
    func choice(_ name: String) -> UIButton? {
        func find(_ view: UIView) -> UIButton? {
            view.accessibilityIdentifier == "terminal.modifier.\(name)" ? view as? UIButton : view.subviews.lazy.compactMap(find).first
        }
        return window.subviews.lazy.compactMap(find).first
    }
    func onScreen(_ view: UIView) throws -> CGRect {
        try #require(view.window).convert(view.convert(view.bounds, to: nil), to: nil as UIWindow?)
    }
    #expect(choice("shift") == nil)

    modifier.sendActions(for: .touchUpInside)
    #expect(keyRow.armed == .control)
    let control = try #require(choice("control")), shift = try #require(choice("shift"))
    let chooser = try #require(control.superview?.superview?.superview)
    window.layoutIfNeeded()
    // The chooser floats 8 points over the row with its Ctrl over the modifier key, and every choice is a full target.
    let (ctrl, key, raised) = (try onScreen(control), try onScreen(modifier), try onScreen(chooser))
    #expect(abs(ctrl.midX - key.midX) < 0.5 && abs(raised.maxY - 492) < 0.5)
    #expect(control.accessibilityTraits.contains(.selected) && !shift.accessibilityTraits.contains(.selected))
    for button in [control, shift] { #expect(button.bounds.width >= 44 && button.bounds.height >= 44) }

    shift.sendActions(for: .touchUpInside)
    #expect(keyRow.armed == .shift && modifier.configuration?.title == "Shift" && modifier.accessibilityLabel == "Shift")
    #expect(shift.accessibilityTraits.contains(.selected) && !control.accessibilityTraits.contains(.selected))
    try #require(choice("option")).sendActions(for: .touchUpInside)
    #expect(keyRow.armed == .alt && modifier.configuration?.title == "Opt" && modifier.accessibilityLabel == "Option")

    // Tapping the armed choice, or the modifier key, disarms and lowers the chooser.
    try #require(choice("option")).sendActions(for: .touchUpInside)
    #expect(keyRow.armed.isEmpty && chooser.hitTest(shift.center, with: nil) == nil)
    modifier.sendActions(for: .touchUpInside)
    #expect(keyRow.armed == .control && chooser.hitTest(shift.center, with: nil) === shift)
    modifier.sendActions(for: .touchUpInside)
    #expect(keyRow.armed.isEmpty && modifier.configuration?.title == "Ctrl")
}

@MainActor
@Test func hideKeyboardResignsTheTerminalAndDisarmsControl() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    view.display(Terminal(size: .init(columns: 28, rows: 4)))
    window.makeKeyAndVisible()
    view.layoutIfNeeded()
    try #require(view.focusInput())
    let row = try #require(view.phoneInput.inputAccessoryView as? KeyRow)
    let buttons = try #require(buttonStack(row)?.arrangedSubviews.compactMap { $0 as? UIButton })
    try #require(buttons.first { $0.accessibilityLabel == "Control" }).sendActions(for: .touchUpInside)
    try #require(buttons.last { $0.accessibilityLabel == "Hide Keyboard" }).sendActions(for: .touchUpInside)
    #expect(!view.phoneInput.isFirstResponder && row.armed.isEmpty)
}

@MainActor
@Test func hidingTheKeyRowOrBlockingInputDisarmsControl() throws {
    let view = TerminalMetalView(frame: .zero)
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    let row = try #require(view.phoneInput.inputAccessoryView as? KeyRow)
    let modifier = try #require(buttonStack(row)?.arrangedSubviews.compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == "terminal.modifier" })
    modifier.sendActions(for: .touchUpInside)
    #expect(row.armed == .control)
    view.showsKeyRow = false
    #expect(view.phoneInput.inputAccessoryView == nil && row.armed.isEmpty)
    view.showsKeyRow = true
    #expect(view.phoneInput.inputAccessoryView === row)
    modifier.sendActions(for: .touchUpInside)
    view.setInputAvailability(.blocked, dismissKeyboard: false)
    #expect(row.armed.isEmpty)
}

@MainActor
@Test func aDisplacedPhoneShellKeepsSelectionAndRejectsNewInput() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
    let window = mountTestView(view)
    defer { withExtendedLifetime(window) {} }
    var term = Terminal(size: .init(columns: 40, rows: 20))
    _ = term.write("Final output.".utf8)
    view.display(term)
    let selected = Selection(anchor: .init(row: 0, column: 0), head: .init(row: 0, column: 12))
    view.selection = selected
    var sent: [[UInt8]] = []
    view.onInput = { sent.append(term.encode($0)) }
    let input = view.phoneInput
    input.setMarkedText("つばさ", selectedRange: .init(location: 3, length: 0))
    view.setInputAvailability(.blocked, dismissKeyboard: true)
    #expect(!input.canBecomeFirstResponder)
    #expect(input.canPerformAction(#selector(UIResponderStandardEditActions.copy(_:)), withSender: nil))
    input.insertText("ignored")
    input.setMarkedText("鳥", selectedRange: .init(location: 1, length: 0))
    input.unmarkText()
    input.deleteBackward()
    input.pasteText("old paste")
    #expect(input.markedTextRange == nil && input.text.isEmpty)
    #expect(view.selection == selected && view.selectedText == "Final output.")
    #expect(sent.isEmpty)
    view.setInputAvailability(.live, dismissKeyboard: false)
    input.insertText("w")
    #expect(sent == [[119]])
}

@MainActor
@Test func accessibilityTypesIntoThePhoneInputWhileTheTerminalTakesInput() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    view.display(Terminal(size: .init(columns: 40, rows: 20)))
    window.makeKeyAndVisible()
    let input = view.phoneInput
    // Full Keyboard Access, a braille keyboard and UI tests type into the element accessibility reports as focused.
    #expect(input.isAccessibilityElement && !input.accessibilityElementsHidden)
    #expect(input.accessibilityActivate() && input.isFirstResponder)
    view.setInputAvailability(.blocked, dismissKeyboard: true)
    #expect(input.accessibilityElementsHidden && !input.accessibilityActivate())
    view.setInputAvailability(.live, dismissKeyboard: false)
    #expect(!input.accessibilityElementsHidden)
}

@MainActor private func buttonStack(_ view: UIView) -> UIStackView? {
    view as? UIStackView ?? view.subviews.lazy.compactMap(buttonStack).first
}
#endif
