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
    input.synchronize(cursorRect: .init(x: 92, y: 44, width: 8, height: 18), pointSize: 13, theme: .dark,
                      ink: TerminalTheme.dark.palette.foreground, paper: TerminalTheme.dark.palette.background)

    input.setMarkedText("つ", selectedRange: NSRange(location: 1, length: 0))
    input.setMarkedText("つばさ", selectedRange: NSRange(location: 3, length: 0))
    #expect(input.markedTextRange != nil)
    #expect(input.frame.minX == 92 && input.frame.minY == 44)
    #expect(sent.isEmpty)
    input.synchronize(cursorRect: .init(x: 92, y: 44, width: 8, height: 18), pointSize: 13, theme: .light,
                      ink: TerminalTheme.light.palette.foreground, paper: TerminalTheme.light.palette.background)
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

    // Shift and Option arm the same way and carry into text, Return and keys alike.
    func arm(_ name: String) throws {
        let action = try #require(control.accessibilityCustomActions?.first { $0.name == name })
        #expect(action.actionHandler?(action) == true)
        #expect(control.accessibilityLabel == name && control.accessibilityValue == "Armed")
    }
    sent.removeAll()
    try arm("Shift")
    input.insertText("a")
    try arm("Shift")
    input.insertText("\n")
    try arm("Option")
    input.insertText("b")
    try arm("Option")
    input.insertText("\n")
    _ = terminal.write(Array("\u{1B}[>1u".utf8))
    try arm("Shift")
    input.insertText("\n")
    try arm("Control")
    input.insertText("\n")
    #expect(sent == [Array("A".utf8), [13], Array("\u{1B}b".utf8), [27, 13],
                     Array("\u{1B}[13;2u".utf8), Array("\u{1B}[13;5u".utf8)])
    #expect(control.accessibilityLabel == "Control" && control.accessibilityValue == "Off")
    _ = terminal.write(Array("\u{1B}[<u".utf8))

    let (key, modifiers) = try #require(PhoneTerminalInput.hardwareKey(.keyboardLeftArrow, characters: "", flags: [.alternate, .shift]))
    #expect(terminal.encode(.key(key, modifiers: modifiers)) == [27, 91, 49, 59, 52, 68])
    #expect(PhoneTerminalInput.hardwareKey(.keyboardE, characters: "e", flags: [.alternate]) == nil)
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
    let deadline = ContinuousClock.now + .seconds(3)
    while sent.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(sent == [Array("\u{1B}[200~a\rb\u{1B}[201~".utf8)])
}

@MainActor
@Test(arguments: [false, true])
func phoneKeyRowUsesOnlyTheKeyboardHostResizeAnimation(opaque: Bool) throws {
    let window = UIWindow(frame: .init(x: 0, y: 0, width: 874, height: 402))
    let host = UIView(frame: window.bounds)
    let keyRow = KeyRow(host: nil, onKey: { _ in }, onHide: {}, onMove: {})
    window.addSubview(host)
    host.addSubview(keyRow)
    window.isHidden = false
    defer { window.isHidden = true }

    keyRow.frame = .init(x: 0, y: 0, width: 750, height: keyRow.intrinsicContentSize.height)
    keyRow.layoutIfNeeded()
    let stack = try #require(buttonStack(keyRow))
    let buttons = stack.arrangedSubviews
    #expect(buttons.count == 8)
    // Reduce Transparency takes the effect off the glass, which then lays out its content on its own.
    let glass = try #require(stack.superview?.superview as? UIVisualEffectView)
    if opaque { glass.effect = nil }
    CATransaction.flush()

    // UIKit gives the key row its destination bounds and animates the keyboard host.
    // Auto Layout still runs with the host's inherited animation context.
    UIView.animate(withDuration: 5, delay: 0, options: .curveLinear) {
        host.transform = .init(scaleX: 0.6, y: 1)
        UIView.performWithoutAnimation { keyRow.bounds.size.width = 402 }
        keyRow.layoutIfNeeded()
    }
    CATransaction.flush()

    #expect(!(host.layer.animationKeys() ?? []).isEmpty)
    for view in glass.contentView.subviews + buttons {
        let presented = try #require(view.layer.presentation())
        #expect(abs(presented.bounds.width - view.bounds.width) <= 1)
        #expect(abs(presented.position.x - view.layer.position.x) <= 1)
    }
    #expect(buttons.allSatisfy { $0.bounds.width >= 44 })
}

@MainActor
@Test(arguments: [CGSize(width: 466, height: 678), CGSize(width: 678, height: 466)])
func theKeyRowCentersOverTheKeyboardBesideTheDuosCamera(window size: CGSize) throws {
    // The iPhone Duo's vertical status bar and camera inset one side of the safe area, while the
    // keyboard spans the window.
    let controller = UIViewController()
    controller.additionalSafeAreaInsets.right = 84
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    window.rootViewController = controller
    window.isHidden = false
    defer { window.isHidden = true }
    let keyRow = KeyRow(host: nil, onKey: { _ in }, onHide: {}, onMove: {})
    controller.view.addSubview(keyRow)
    keyRow.frame = .init(x: 0, y: size.height / 2, width: size.width, height: keyRow.intrinsicContentSize.height)
    controller.view.layoutIfNeeded()

    #expect(keyRow.safeAreaInsets.right == 84)
    let glass = try #require(buttonStack(keyRow)?.superview?.superview)
    #expect(glass.frame.midX == size.width / 2 && glass.frame.width == 380)
}

@MainActor
@Test func compactKeyRowKeysReachIntoTheFloat() throws {
    let window = UIWindow(frame: .init(x: 0, y: 0, width: 874, height: 402))
    let keyRow = KeyRow(host: nil, onKey: { _ in }, onHide: {}, onMove: {})
    window.addSubview(keyRow)
    window.isHidden = false
    defer { window.isHidden = true }
    keyRow.traitOverrides.verticalSizeClass = .compact
    keyRow.updateTraitsIfNeeded()
    #expect(keyRow.intrinsicContentSize.height == 44)
    keyRow.frame = .init(x: 0, y: 0, width: 750, height: 44)
    keyRow.layoutIfNeeded()

    let buttons = try #require(buttonStack(keyRow)?.arrangedSubviews)
    for button in buttons {
        let bottom = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.maxY), to: keyRow)
        #expect(bottom.y == 36)
        #expect(keyRow.hitTest(CGPoint(x: bottom.x, y: 43.5), with: nil) === button)
    }
}

@MainActor
@Test func theModifierKeyRaisesAChooserThatArmsOneModifier() throws {
    let window = UIWindow(frame: .init(x: 0, y: 0, width: 402, height: 874))
    let host = UIView(frame: window.bounds)
    // The row floats in the keyboard's own window, here lower on the screen than the terminal's.
    let keyboard = UIWindow(frame: .init(x: 0, y: 100, width: 402, height: 874))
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

    // The compact chooser is 36 points tall but takes taps 44 points tall.
    keyRow.traitOverrides.verticalSizeClass = .compact
    keyRow.updateTraitsIfNeeded()
    keyRow.frame.size.height = KeyRow.height(compact: true)
    keyRow.layoutIfNeeded()
    modifier.sendActions(for: .touchUpInside)
    window.layoutIfNeeded()
    let compact = try onScreen(chooser)
    #expect(compact.height == 36 && abs(compact.maxY - 492) < 0.5)
    #expect(chooser.hitTest(CGPoint(x: shift.center.x, y: -3.5), with: nil) === shift)
    #expect(chooser.hitTest(CGPoint(x: shift.center.x, y: 39.5), with: nil) === shift)
    #expect(chooser.hitTest(CGPoint(x: 1, y: 18), with: nil) === control)
    keyRow.clearModifier()
    #expect(chooser.hitTest(shift.center, with: nil) == nil)
}

@MainActor
@Test func keyRowTakesTheTerminalWindowsSizeClassBeforeTheKeyboardShowsIt() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 750, height: 300))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    view.display(Terminal(size: .init(columns: 60, rows: 4)))
    window.traitOverrides.verticalSizeClass = .regular
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    window.updateTraitsIfNeeded()
    let row = try #require(view.phoneInput.inputAccessoryView as? KeyRow)
    #expect(row.window == nil && row.frame.height == 60 && row.intrinsicContentSize.height == 60)

    // The window turns to landscape before focus. UIKit first sizes a row that joins the keyboard
    // from its frame, so the detached row's frame has to shrink with it.
    window.traitOverrides.verticalSizeClass = .compact
    window.updateTraitsIfNeeded()
    #expect(row.window == nil && row.intrinsicContentSize.height == 44)
    #expect(row.frame.height == 44)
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
@Test func theKeyboardCountsTheKeyRowOnlyWhileItsOnTheScreen() throws {
    let view = TerminalMetalView(frame: .init(x: 0, y: 0, width: 402, height: 420))
    let window = try #require(mountTestView(view) as? UIWindow)
    defer { withExtendedLifetime(window) {} }
    view.display(Terminal(size: .init(columns: 28, rows: 4)))
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    view.layoutIfNeeded()
    try #require(view.focusInput())
    let input = view.phoneInput
    let row = try #require(input.inputAccessoryView as? KeyRow)
    let height = row.intrinsicContentSize.height
    // The test host shows no keyboard, so the row sits where the test puts it in a keyboard's window.
    try #require(row.window == nil)
    let keyboard = UIWindow(frame: window.bounds)
    defer { withExtendedLifetime(keyboard) {} }

    // A software keyboard's guide counts the row only once it joins the window, a moment into the show.
    UIView.animate(withDuration: 0.25) {
        #expect(input.keyboardHeight(fromGuide: 265) == 265 + height)
        #expect(input.keyboardHeight(fromGuide: height) == 0)
    }
    // Over a hardware keyboard the row is all of the keyboard, and it counts from its arrival on the screen.
    #expect(input.keyboardHeight(fromGuide: height) == 0)
    row.frame = CGRect(x: 0, y: keyboard.bounds.maxY, width: keyboard.bounds.width, height: height)
    keyboard.addSubview(row)
    #expect(input.keyboardHeight(fromGuide: height) == 0)
    // A row below the screen comes up with a software keyboard, so the whole guide counts.
    #expect(input.keyboardHeight(fromGuide: 265 + height) == 265 + height)
    row.frame.origin.y -= height
    #expect(input.keyboardHeight(fromGuide: height) == height)

    // A row the app turns on over a software keyboard joins the window at the keyboard's top, and counts as it rises.
    row.frame.origin.y = keyboard.bounds.maxY - 265
    #expect(input.keyboardHeight(fromGuide: 265 + height) == 265)
    row.frame.origin.y -= height / 2
    #expect(input.keyboardHeight(fromGuide: 265 + height) == 265 + height / 2)
    row.frame.origin.y -= height / 2
    #expect(input.keyboardHeight(fromGuide: 265 + height) == 265 + height)
    // Inside the keyboard's animation the row is on its way, as when a software keyboard rises under the row a
    // hardware keyboard left at the screen's bottom, so the whole guide counts.
    row.frame.origin.y = keyboard.bounds.maxY - height
    UIView.animate(withDuration: 0.25) {
        #expect(input.keyboardHeight(fromGuide: 265 + height) == 265 + height)
    }

    // The guide counts the row until it leaves the window, after it has left the screen.
    view.showsKeyRow = false
    try #require(row.window === keyboard)
    #expect(input.keyboardHeight(fromGuide: height) == 0)
    #expect(input.keyboardHeight(fromGuide: 325) == 325)
    view.showsKeyRow = true
    _ = input.resignFirstResponder()
    #expect(input.keyboardHeight(fromGuide: height) == 0)
}

@MainActor
@Test func theKeyRowSaysItMovedInTheKeyboardsAnimationOrAsItReachesTheScreen() throws {
    var moves = 0
    let row = KeyRow(host: nil, onKey: { _ in }, onHide: {}, onMove: { moves += 1 })
    let keyboard = UIWindow(frame: .init(x: 0, y: 0, width: 402, height: 874))
    defer { withExtendedLifetime(keyboard) {} }
    func place(_ y: CGFloat) {
        row.frame.origin.y = y
        row.setNeedsLayout()
        row.layoutIfNeeded()
    }
    row.frame = CGRect(x: 0, y: 874, width: 402, height: 60)
    keyboard.addSubview(row)
    place(874)
    #expect(moves == 0)
    // UIKit moves the row onto the screen without an animation when animations are off.
    place(814)
    #expect(moves == 1)
    place(814)
    #expect(moves == 1)
    UIView.animate(withDuration: 0.25) { place(814) }
    #expect(moves == 2)
    // A hide moves the row off the screen without its layout, and its frame change comes inside the animation.
    row.frame.origin.y = 874
    NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    #expect(moves == 3)
    // A focus during the hide brings the row back.
    place(814)
    #expect(moves == 4)
    // A row that comes back on the screen after leaving the window says so again.
    row.removeFromSuperview()
    keyboard.addSubview(row)
    place(814)
    #expect(moves == 5)
}

@MainActor
@Test func aDisplacedPhoneShellKeepsSelectionAndRejectsNewInput() throws {
    let view = TerminalMetalView(frame: CGRect(x: 0, y: 0, width: 390, height: 500))
    let window = UIWindow(frame: view.bounds)
    window.addSubview(view)
    defer { withExtendedLifetime(window) {} }
    var term = Terminal(size: .init(columns: 40, rows: 20))
    _ = term.write("Final output.".utf8)
    view.display(term)
    let selected = Selection(anchorRow: 0, anchorColumn: 0, headRow: 0, headColumn: 12)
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

@MainActor private func buttonStack(_ view: UIView) -> UIStackView? {
    view as? UIStackView ?? view.subviews.lazy.compactMap(buttonStack).first
}
#endif
