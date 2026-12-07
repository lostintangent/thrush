import AppKit

/// Asks before a paste runs lines in a program that can't tell it from typing, in the system's alert as a sheet on the
/// terminal's window. Cancel is the default, because a Return typed out of habit after ⌘V mustn't run anything.
@MainActor enum Pasting {
    /// Whether to paste `text` into `program`, which would take each of its lines as if typed and pressed Return.
    static func ask(_ text: String, into program: String, fontFamily: String?, on window: NSWindow?) async -> Bool {
        // A sheet that's up already answers for the window, so a second paste waits for nothing and drops.
        guard window?.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.messageText = title(pasting: text, into: program)
        alert.informativeText = "\(program) takes each line as if you’d typed it and pressed Return."
        alert.accessoryView = box(showing: lines(of: text), fontFamily: fontFamily)
        // An alert gives Return to its first button unless it's Cancel, which takes Esc instead. Here Cancel is the
        // default, so it takes Return, and Esc presses it too while the alert is up.
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let paste = alert.addButton(withTitle: "Paste")
        paste.keyEquivalent = "v"
        paste.keyEquivalentModifierMask = .command
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again"
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === alert.window else { return event }
            cancel.performClick(nil)
            return nil
        }
        let response = if let window {
            await withCheckedContinuation { answer in
                alert.beginSheetModal(for: window) { answer.resume(returning: $0) }
            }
        } else {
            alert.runModal()
        }
        escape.map(NSEvent.removeMonitor)
        guard response == .alertSecondButtonReturn else { return false }
        if alert.suppressionButton?.state == .on { TerminalSettings().asksBeforePasting = false }
        return true
    }

    /// The sheet's title, which counts the lines, or asks about Return for one line that ends with a new line.
    static func title(pasting text: String, into program: String) -> String {
        let count = lines(of: text).count
        return count == 1 && text.last?.isNewline == true
            ? "Paste into \(program) and press Return?"
            : "Paste \(count) lines into \(program)?"
    }

    /// The lines a terminal would take from `text`, each ended by a carriage return, a line feed or both, with a
    /// character that wouldn't show drawn as its control picture, such as ␛ for an escape.
    static func lines(of text: String) -> [String] {
        var lines: [String] = []
        var line = ""
        var afterReturn = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0a where afterReturn:
                afterReturn = false
                continue
            case 0x0a, 0x0d:
                lines.append(line)
                line = ""
                afterReturn = scalar.value == 0x0d
                continue
            case 0x09: line.unicodeScalars.append(scalar)
            case 0x00..<0x20: line.unicodeScalars.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case 0x7f: line.unicodeScalars.append("\u{2421}")
            default: line.unicodeScalars.append(scalar)
            }
            afterReturn = false
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }

    /// The paste in the terminal's font at 12 pt, in a box 8 lines tall that scrolls, with lines that don't wrap.
    static func box(showing lines: [String], fontFamily: String?) -> NSView {
        let font = fontFamily.flatMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 12) }
            ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        // The box shows 8 whole lines, and its margins hold the space above and below them, since a text container's
        // inset scrolls with the text and would leave room for a sliver of the ninth line under the eighth.
        let line = NSLayoutManager().defaultLineHeight(for: font)
        let inset = CGSize(width: 6, height: 5), border: CGFloat = 1
        let frame = CGRect(x: 0, y: 0, width: 360, height: line * 8 + (inset.height + border) * 2)

        let scroll = NSTextView.scrollableTextView()
        scroll.frame = frame
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let text = scroll.documentView as! NSTextView
        text.string = lines.joined(separator: "\n")
        text.font = font
        text.textColor = .labelColor
        text.drawsBackground = false
        // A box that took the keyboard would take Return from Cancel and scroll to its selection.
        text.isEditable = false
        text.isSelectable = false
        text.textContainerInset = CGSize(width: inset.width, height: 0)
        text.isHorizontallyResizable = true
        text.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                   height: CGFloat.greatestFiniteMagnitude)

        let box = NSBox(frame: frame)
        box.boxType = .custom
        box.cornerRadius = 6
        box.borderWidth = border
        box.borderColor = .separatorColor
        box.fillColor = NSColor(name: nil) { appearance in
            .black.withAlphaComponent(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.18 : 0.04)
        }
        box.contentViewMargins = CGSize(width: 0, height: inset.height)
        box.contentView = scroll
        return box
    }
}
