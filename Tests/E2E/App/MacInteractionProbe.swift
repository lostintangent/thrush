#if os(macOS)
import AppKit
import Thrush

/// Exercise Cocoa's real first responder, text input client, accessibility text ranges and pasteboard.
@MainActor
struct NativeInteractionProbe {
    private let view: TerminalMetalView
    private let client: any NSTextInputClient
    private let surface: NSView
    private let unspecified = NSRange(location: NSNotFound, length: 0)

    init(view: TerminalMetalView) throws {
        guard view.focusInput(), let surface = view.window?.firstResponder as? NSView,
              let client = surface as? any NSTextInputClient else {
            throw Failure("The terminal's text input client could not receive focus.")
        }
        self.view = view
        self.client = client
        self.surface = surface
    }

    var accessibleText: String { surface.accessibilityValue() as? String ?? "" }
    var selection: String? {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        view.copySelection(to: board)
        return board.string(forType: .string)
    }

    func commit(_ text: String) throws {
        client.insertText(text, replacementRange: unspecified)
        client.unmarkText()
        guard !client.hasMarkedText() else { throw Failure("The input client retained a committed mark.") }
    }

    func paste(_ text: String) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard board.setString(text, forType: .string) else { throw Failure("Could not populate the pasteboard.") }
        view.paste(from: board)
    }

    func select(_ range: NSRange, in fullText: String) throws {
        surface.setAccessibilitySelectedTextRange(range)
        guard surface.accessibilitySelectedTextRange() == range,
              surface.accessibilitySelectedText() == (fullText as NSString).substring(with: range) else {
            throw Failure("VoiceOver and the terminal selection disagree.")
        }
    }
}
#endif
