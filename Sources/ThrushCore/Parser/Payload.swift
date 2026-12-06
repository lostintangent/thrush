/// A control string's text, kept as the UTF-8 that arrived. A string Thrush doesn't perform keeps
/// none, and one longer than 10M UTF-16 code units has no effect.
struct Payload: Sendable {
    private static let limit = 10_000_000
    /// The text so far.
    private(set) var bytes: [UInt8] = []
    /// The string's function, while Thrush performs it and its text is within the limit.
    private(set) var function: ControlFunction?
    private var remainingCodeUnits = 0

    /// The text, for the functions that read it as a string. It stays out of line, so they share one UTF-8 decoder
    /// and the browser's module stays smaller.
    @inline(never) var text: String { String(decoding: bytes, as: UTF8.self) }

    /// Starts a string, which keeps its text only for a function Thrush performs.
    mutating func start(_ function: ControlFunction?) {
        // A large payload's storage goes back, and a small one's is reused.
        bytes.removeAll(keepingCapacity: bytes.capacity <= 4096)
        self.function = function
        remainingCodeUnits = Self.limit
    }

    /// Appends a run of printable ASCII, each byte one UTF-16 code unit.
    mutating func append(_ run: Span<UInt8>) {
        guard function != nil else { return }
        remainingCodeUnits -= run.count
        guard remainingCodeUnits >= 0 else { return drop() }
        bytes.append(addingCapacity: run.count) { text in
            for index in run.indices { text.append(run[index]) }
        }
    }

    /// Appends one scalar.
    mutating func append(_ code: UInt32) {
        guard function != nil, let scalar = Unicode.Scalar(code) else { return }
        remainingCodeUnits -= scalar.utf16.count
        guard remainingCodeUnits >= 0 else { return drop() }
        bytes.append(contentsOf: scalar.utf8)
    }

    private mutating func drop() {
        function = nil
        bytes = []
    }
}

/// One of a payload's semicolon-separated fields.
typealias Field = ArraySlice<UInt8>

/// A payload's semicolon-separated fields, including empty ones.
struct Fields: Sequence, IteratorProtocol {
    /// The bytes after the last field read, or nil after the final field.
    private(set) var rest: Field?

    init(_ payload: Field) { rest = payload }

    mutating func next() -> Field? {
        guard let field = rest else { return nil }
        guard let semicolon = field.firstIndex(of: UInt8(ascii: ";")) else {
            rest = nil
            return field
        }
        rest = field[(semicolon + 1)...]
        return field[..<semicolon]
    }
}
