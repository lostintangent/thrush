/// A control sequence's parameters: numbers separated by semicolons, each of which can carry colon
/// subparameters, as in `38:2::255:128:0;1`. They're read from the bytes that arrived, when a function
/// asks for them. A whole header is read in the chunk it arrived in, and one that arrives in pieces or
/// with an intermediate byte, such as DECSCUSR's space, is stored, so a header reads the same either way.
struct Parameters: Sendable, CustomStringConvertible {
    private typealias Storage = InlineArray<1024, UInt8>
    /// Readers take at most 32 parameters, and 32 subparameters across the whole header.
    static let limit = 32
    /// Numbers saturate here, past any grid, color or mode, so adding a count to a position can't overflow
    /// even where `Int` has 32 bits, as in WebAssembly.
    static let maximum = 65_535
    static let semicolon = UInt8(ascii: ";")
    static let colon = UInt8(ascii: ":")

    private var storage = Storage(repeating: 0)
    private var length = 0
    /// A whole header, left in the chunk it arrived in rather than copied.
    private var lent: Range<Int>?

    /// The number of parameters, counting the empty one after a trailing semicolon.
    mutating func count(in chunk: Span<UInt8>) -> Int {
        withBytes(in: chunk) { bytes in
            var count = 1
            for index in bytes.indices where bytes[index] == Self.semicolon { count += 1 }
            return min(count, Self.limit)
        }
    }

    /// The parameter at `index`. Both omitted and zero parameters select the control function's default.
    @inline(__always)
    mutating func value(_ index: Int, in chunk: Span<UInt8>, default fallback: Int = 0) -> Int {
        if let lent { return Self.value(index, in: chunk.extracting(lent), default: fallback) }
        return storedValue(index, default: fallback)
    }

    /// A stored header is read out of line, so each reader inlines one scan, the lent one, and not two.
    @inline(never)
    private mutating func storedValue(_ index: Int, default fallback: Int) -> Int {
        Self.value(index, in: storage.span.extracting(0..<length), default: fallback)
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

    /// Lends the digits, colons and semicolons for a reader that takes the numbers in order, from the
    /// chunk a whole header arrived in or from storage. Readers are mutating, so reading never copies
    /// the storage.
    @inline(__always)
    mutating func withBytes<Result>(in chunk: Span<UInt8>, _ body: (Span<UInt8>) -> Result) -> Result {
        if let lent { return body(chunk.extracting(lent)) }
        return body(storage.span.extracting(0..<length))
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

    /// The stored header as it'd be written on the wire, which a replay sends for a sequence the last
    /// read ended inside.
    var description: String {
        String(decoding: (0..<length).map { storage[$0] }, as: UTF8.self)
    }

    mutating func removeAll() {
        length = 0
        lent = nil
    }

    /// Leaves a whole header in the chunk it arrived in, for a reader that comes before the chunk changes.
    mutating func lend(_ range: Range<Int>) { lent = range }

    /// Stores the parameter bytes 0x30–0x3B of a header that arrives in pieces or with an intermediate.
    @inline(__always)
    mutating func append(_ byte: UInt8) {
        if length == Storage.count { compact() }
        storage[length] = byte
        length += 1
    }

    /// Drops what no reader can see, so a header of any length fits: leading zeros, digits past the
    /// sixth, which already saturate, and fields past the limits. At most 544 bytes remain (64
    /// numbers of up to 7 digits, 32 semicolons and 64 colons), and any bytes that follow read as
    /// they would have after the original ones.
    private mutating func compact() {
        var kept = 0
        var parameters = 1
        var subparameters = 0
        var digits = 0
        var keptZero = false
        // A subparameter past the limit keeps its colon, so digits that follow still land in it.
        var keepsDigits = true
        var markedPastLimit = false
        func keep(_ byte: UInt8) {
            storage[kept] = byte
            kept += 1
        }
        scan: for index in 0..<length {
            let byte = storage[index]
            switch byte {
            case Self.semicolon:
                keep(byte)
                // Everything after the semicolon that would start a 33rd parameter is ignored.
                if parameters == Self.limit { break scan }
                parameters += 1
                (digits, keptZero, keepsDigits, markedPastLimit) = (0, false, true, false)
            case Self.colon:
                subparameters += 1
                (digits, keptZero, keepsDigits) = (0, false, subparameters <= Self.limit)
                if keepsDigits || !markedPastLimit { keep(byte) }
                markedPastLimit = markedPastLimit || !keepsDigits
            default:
                guard keepsDigits else { continue }
                if digits == 0, byte == UInt8(ascii: "0") {
                    // An omitted subparameter differs from zero, so one zero stays.
                    if !keptZero { keep(byte) }
                    keptZero = true
                } else if digits < 6 {
                    keep(byte)
                    digits += 1
                }
            }
        }
        length = kept
    }
}
