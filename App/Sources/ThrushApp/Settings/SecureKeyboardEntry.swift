import AppKit
import Carbon

/// Secure Keyboard Entry, a checked item in the Thrush menu as it is in Terminal's, saved like any setting. While it's
/// on and Thrush has the keys, in a window or the quick terminal's sheet, macOS keeps every other app from reading what's
/// typed. It turns off whenever Thrush loses the keys, so no other app inherits it.
@MainActor @Observable final class SecureKeyboardEntry {
    static let shared = SecureKeyboardEntry()
    private static let key = "secureKeyboardEntry"

    var isOn = UserDefaults.standard.bool(forKey: key) {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Self.key)
            update()
        }
    }
    /// Whether Thrush holds the system's secure input, which counts each enable, so Thrush holds it at most once.
    @ObservationIgnored private var isHeld = false

    private init() {}

    /// Follows the keys as they come to Thrush and leave it.
    func start() {
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The next turn reads where the keys went, once AppKit has finished moving them.
                DispatchQueue.main.async { self?.update() }
            }
        }
        update()
    }

    private func update() {
        // The quick terminal's sheet takes the keys without making Thrush the active app.
        let holds = isOn && (NSApp.isActive || NSApp.keyWindow != nil)
        guard holds != isHeld else { return }
        isHeld = holds
        if holds { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }
}
