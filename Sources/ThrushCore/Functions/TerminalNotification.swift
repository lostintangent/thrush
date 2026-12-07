// A program posts a notification for a person who may be looking elsewhere, such as a coding agent that finished
// its turn or a long build. iTerm2 began OSC 9 with the notification's text, and urxvt's notify extension added
// OSC 777, which also gives it a title. Each is something that happened rather than something the program set, so
// the terminal keeps only what the last write posted and a replay carries none.

/// A notification a program posted, with OSC 9 or OSC 777.
public struct TerminalNotification: Sendable {
    /// What the notification is about, such as the program's name. OSC 9 gives none, so it's empty.
    public var title: String
    public var body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

extension Terminal {
    /// The notifications the last write posted, in order.
    package var notifications: [TerminalNotification] {
        guard !notificationText.isEmpty else { return [] }
        let fields = notificationText.split(separator: 0, omittingEmptySubsequences: false)
        return stride(from: 0, to: fields.count - 1, by: 2).map {
            TerminalNotification(title: String(decoding: fields[$0], as: UTF8.self),
                                 body: String(decoding: fields[$0 + 1], as: UTF8.self))
        }
    }

    /// Posts a notification with its title and body in UTF-8. It stays out of line, so OSC 9 and OSC 777 share it.
    @inline(never)
    mutating func post(title: ArraySlice<UInt8>, body: ArraySlice<UInt8>) {
        notificationText += title
        notificationText.append(0)
        notificationText += body
        notificationText.append(0)
    }

    /// Whether an OSC 9 payload is a ConEmu command, which starts with a number, alone or before a semicolon.
    static func isCommand(_ payload: [UInt8]) -> Bool {
        let number = payload.prefix { $0 != UInt8(ascii: ";") }
        return !number.isEmpty && number.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
    }

    /// The title and body an OSC 777 payload posts, `notify ; title ; body`, where the body runs to the end,
    /// semicolons and all. Another command, or a notification with neither a title nor a body, posts nothing.
    static func notification(_ payload: [UInt8]) -> (title: ArraySlice<UInt8>, body: ArraySlice<UInt8>)? {
        let command = "notify;".utf8
        guard payload.starts(with: command) else { return nil }
        let fields = payload.dropFirst(command.count)
        let title = fields.prefix { $0 != UInt8(ascii: ";") }
        let body = fields.dropFirst(title.count + 1)
        return title.isEmpty && body.isEmpty ? nil : (title, body)
    }
}
