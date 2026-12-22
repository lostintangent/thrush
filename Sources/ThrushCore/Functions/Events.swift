// Some output is something that happens rather than something a program sets, such as a bell. The terminal keeps
// only what the last write made happen, so an app that takes the events after every write hears each one once, and a
// terminal nobody asks holds nothing.

extension Terminal {
    /// What a write made happen, or several did.
    package struct Events: Sendable {
        /// How many times the program rang the bell with BEL.
        package internal(set) var bells = 0
        /// The notifications the program posted with OSC 9 or OSC 777, in order, as each one's title and then its body
        /// in UTF-8, each ended by a NUL, which a string's text never holds. The browser's view hands it to JavaScript
        /// as it is, which spares its build a second encoder, and ``notifications`` reads it natively.
        package internal(set) var notificationText: [UInt8] = []
        /// The commands that started and ended, in order. Starts and ends alternate, so a command that started before
        /// the write can end first.
        package var commands: [CommandEvent] = []
        /// The text the program last copied with OSC 52.
        package internal(set) var copiedText: String?

        package init() {}

        package var isEmpty: Bool {
            bells == 0 && notificationText.isEmpty && commands.isEmpty && copiedText == nil
        }

        /// Adds what a later write made happen. Its copy replaces an earlier one.
        package mutating func append(_ later: Events) {
            bells += later.bells
            notificationText += later.notificationText
            commands += later.commands
            copiedText = later.copiedText ?? copiedText
        }
    }
}
