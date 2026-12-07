import AppKit
import Carbon.HIToolbox

/// A key and its modifiers that reach Thrush from any app, as the quick terminal's hotkey does. Settings saves it as
/// its key code and the way it reads, such as `50 ⌃``, so a launch argument can set one as well.
struct Hotkey: Equatable, RawRepresentable {
    /// The key's virtual key code, which names its place on the keyboard rather than what it types.
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags
    /// What the key reads as, such as ` or F5.
    var key: String

    /// The modifiers in the order a Mac shows them.
    private static let symbols: [(NSEvent.ModifierFlags, String)] =
        [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]

    /// The keys that type nothing a menu could show, by key code.
    private static let names: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_DownArrow: "↓", kVK_UpArrow: "↑", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command])
        self.key = key
    }

    /// The hotkey a key press makes. It needs a modifier other than Shift, or a function key, so typing alone never
    /// makes one.
    init?(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
        let name = Self.names[Int(event.keyCode)]
        guard let key = name ?? event.characters(byApplyingModifiers: [])?.uppercased(), !key.isEmpty,
              key.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              !modifiers.subtracting(.shift).isEmpty || name?.hasPrefix("F") == true else { return nil }
        self.init(keyCode: event.keyCode, modifiers: modifiers, key: key)
    }

    /// The hotkey as Settings and the menus show it, such as ⌃`.
    var description: String {
        Self.symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + key
    }

    var rawValue: String { "\(keyCode) \(description)" }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let keyCode = UInt16(parts[0]) else { return nil }
        var key = parts[1], modifiers: NSEvent.ModifierFlags = []
        while key.count > 1, let (modifier, symbol) = Self.symbols.first(where: { key.hasPrefix($0.1) }) {
            modifiers.insert(modifier)
            key = key.dropFirst(symbol.count)
        }
        self.init(keyCode: keyCode, modifiers: modifiers, key: String(key))
    }

    // MARK: Listening

    @MainActor private static var registered: EventHotKeyRef?
    @MainActor private static var handler: EventHandlerRef?
    @MainActor private static var action: (@MainActor () -> Void)?

    /// Makes `hotkey` the one key that calls `action`, from any app, or with none leaves no hotkey. It goes through the
    /// system's hotkeys, which need no Accessibility permission. Returns false when the system keeps the key from
    /// Thrush, as when another app has it.
    @MainActor @discardableResult
    static func listen(for hotkey: Hotkey?, action: @escaping @MainActor () -> Void) -> Bool {
        if handler == nil {
            var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                // The system calls it on the main thread, from the app's event loop.
                MainActor.assumeIsolated { Hotkey.action?() }
                return noErr
            }, 1, &pressed, nil, &handler)
        }
        if let registered { UnregisterEventHotKey(registered) }
        registered = nil
        Self.action = action
        guard let hotkey else { return true }
        // The signature is Thrush's own, "Thsh", and the app has only the one hotkey.
        let id = EventHotKeyID(signature: 0x5468_7368, id: 1)
        return RegisterEventHotKey(UInt32(hotkey.keyCode), hotkey.carbonModifiers, id, GetApplicationEventTarget(), 0,
                                   &registered) == noErr
    }

    private var carbonModifiers: UInt32 {
        var flags = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }
}
