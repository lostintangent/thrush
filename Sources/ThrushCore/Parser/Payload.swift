/// A control string's text, kept as the UTF-8 that arrived. A string Thrush doesn't perform keeps
/// none, and one longer than 10 MB has no effect.
struct Payload: Sendable {
    private static let limit = 10_000_000
    /// The text so far.
    private(set) var bytes: [UInt8] = []
    /// The function the string performs once it ends, or nil for a string that's ignored.
    private(set) var function: ControlFunction?

    /// The text, for the functions that read it as a string. It stays out of line, so they share one UTF-8 decoder
    /// and the browser's module stays smaller.
    @inline(never) var text: String { String(decoding: bytes, as: UTF8.self) }

    /// Starts a string, which keeps its text only for a function Thrush performs.
    mutating func start(_ function: ControlFunction?) {
        // A large payload's storage goes back, and a small one's is reused.
        bytes.removeAll(keepingCapacity: bytes.capacity <= 4096)
        self.function = function
    }

    /// Appends a run of printable ASCII.
    mutating func append(_ run: Span<UInt8>) {
        guard hasRoom(for: run.count) else { return }
        bytes.append(addingCapacity: run.count) { text in
            for index in run.indices { text.append(run[index]) }
        }
    }

    /// Appends one scalar.
    mutating func append(_ scalar: UInt32) {
        guard let scalar = Unicode.Scalar(scalar), hasRoom(for: scalar.utf8.count) else { return }
        bytes.append(contentsOf: scalar.utf8)
    }

    /// Whether the text takes `count` more bytes. One that outgrows the limit is dropped with its function.
    private mutating func hasRoom(for count: Int) -> Bool {
        if function == nil || function == .unsupported { return false }
        if bytes.count + count <= Self.limit { return true }
        function = .unsupported
        bytes = []
        return false
    }
}

/// One of a payload's semicolon-separated fields.
typealias Field = ArraySlice<UInt8>

extension Field {
    /// The decimal number the field holds, or nil when it's empty or holds anything else. It stops at 2^32, past every
    /// number a payload gives, so digits never overflow it.
    var number: UInt64? {
        guard !isEmpty else { return nil }
        var number: UInt64 = 0
        for digit in self {
            guard 0x30...0x39 ~= digit else { return nil }
            number = Swift.min(number * 10 + UInt64(digit - 0x30), 1 << 32)
        }
        return number
    }
}

/// A payload's semicolon-separated fields, including empty ones.
struct Fields: Sequence, IteratorProtocol {
    /// The bytes after the last field read, semicolons and all, or nil after the final field.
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
