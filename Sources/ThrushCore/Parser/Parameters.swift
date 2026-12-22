/// A control sequence's parameters: numbers separated by semicolons, each of which can carry colon
/// subparameters, as in `38:2::255:128:0;1`. They're read from the bytes that arrived, when a function
/// asks for them, from the chunk when the sequence arrived whole and from a copy when it didn't.
struct Parameters: Sendable {
    /// Readers take at most 32 parameters, and 32 subparameters across all of them.
    static let limit = 32
    /// Numbers saturate here, past any grid, color or mode, so adding a count to a position can't overflow
    /// even where `Int` has 32 bits, as in WebAssembly.
    static let maximum = 65_535
    static let semicolon = UInt8(ascii: ";")
    static let colon = UInt8(ascii: ":")

    private var stored: [UInt8] = []
    /// Where they are in the chunk, for a sequence that arrived whole.
    private var lent: Range<Int>?

    /// Leaves them in the chunk they arrived in, for a reader that comes before the chunk changes.
    mutating func lend(_ range: Range<Int>) { lent = range }

    /// Keeps those of a sequence that arrived in pieces.
    mutating func store(_ bytes: ArraySlice<UInt8>) {
        stored.removeAll(keepingCapacity: true)
        stored.append(contentsOf: bytes)
        lent = nil
    }

    /// The number of parameters, counting the empty one after a trailing semicolon.
    func count(in chunk: Span<UInt8>) -> Int {
        withBytes(in: chunk) { bytes in
            var count = 1
            for index in bytes.indices where bytes[index] == Self.semicolon { count += 1 }
            return min(count, Self.limit)
        }
    }

    /// The parameter at `index`. Both omitted and zero parameters select the control function's default.
    @inline(__always)
    func value(_ index: Int, in chunk: Span<UInt8>, default fallback: Int = 0) -> Int {
        if let lent { return Self.value(index, in: chunk.extracting(lent), default: fallback) }
        return storedValue(index, default: fallback)
    }

    /// Stored parameters are read out of line, so each reader inlines one scan, the lent one, and not two.
    @inline(never)
    private func storedValue(_ index: Int, default fallback: Int) -> Int {
        Self.value(index, in: stored.span, default: fallback)
    }

    @inline(__always)
    private static func value(_ index: Int, in bytes: Span<UInt8>, default fallback: Int) -> Int {
        guard index < limit else { return fallback }
        var position = 0
        for _ in 0..<index {
            while position < bytes.count, bytes[position] != semicolon { position += 1 }
            guard position < bytes.count else { return fallback }
            position += 1
        }
        let value = number(in: bytes, at: &position) ?? 0
        return value == 0 ? fallback : value
    }

    /// Lends the digits, colons and semicolons to a reader that takes the numbers in order.
    @inline(__always)
    func withBytes<Result>(in chunk: Span<UInt8>, _ body: (Span<UInt8>) -> Result) -> Result {
        if let lent { return body(chunk.extracting(lent)) }
        return body(stored.span)
    }

    /// Reads the number at `index`, saturating at ``maximum``. An omitted number is nil.
    @inline(__always)
    static func number(in bytes: Span<UInt8>, at index: inout Int) -> Int? {
        guard index < bytes.count, bytes[index] <= UInt8(ascii: "9") else { return nil }
        var value = 0
        repeat {
            // Saturating at every digit keeps the value far from overflow.
            value = min(Self.maximum, value &* 10 &+ Int(bytes[index] &- UInt8(ascii: "0")))
            index += 1
        } while index < bytes.count && bytes[index] <= UInt8(ascii: "9")
        return value
    }
}
