import Testing
@testable import ThrushCore
import ThrushFixtures

// Parameters are read where they arrived when their header came whole, and stored when it came in pieces.
// These tests read each run of parameters the way its definition does, field by field, and expect every
// split and every lend to read the same.

/// The reading of parameters under the 32-parameter and 32-subparameter limits, with saturated values.
private struct Reading: Equatable {
    var parameters: [Int] = []
    var subparameters: [[Int?]] = []
    /// Bytes past a limit change nothing until the next semicolon, or ever after the 32nd one.
    var ignoresDigits = false
    var ignoresRest = false

    init(_ bytes: [UInt8]) {
        let fields = bytes.split(separator: Parameters.semicolon, omittingEmptySubsequences: false)
        ignoresRest = fields.count > Parameters.limit
        var remainingSubparameters = Parameters.limit
        for field in fields.prefix(Parameters.limit) {
            let numbers = field.split(separator: Parameters.colon, omittingEmptySubsequences: false).map { digits in
                digits.isEmpty ? nil : min(Parameters.maximum, Int(String(decoding: digits, as: UTF8.self)) ?? .max)
            }
            parameters.append(numbers[0] ?? 0)
            subparameters.append(Array(numbers.dropFirst().prefix(remainingSubparameters)))
            ignoresDigits = numbers.count - 1 > remainingSubparameters
            remainingSubparameters -= subparameters[subparameters.count - 1].count
        }
    }

    /// The same reading written without anything the limits ignore, short enough to store whole.
    var text: String {
        zip(parameters, subparameters).map { value, subparameters in
            String(value) + subparameters.map { ":" + ($0.map { String($0) } ?? "") }.joined()
        }.joined(separator: ";")
    }
}

private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Mostly zeros and nines, so leading zeros and saturation come up often, with colons and semicolons.
private func randomParameters(length: Int, using random: inout SplitMix) -> [UInt8] {
    let alphabet = Array("0000123999;;;:::".utf8)
    return (0..<length).map { _ in alphabet.randomElement(using: &random)! }
}

/// Reads `ESC [ parameters m` in two reads split at `split`, and returns the parameters the SGR reads.
private func readSplit(_ parameters: [UInt8], at split: Int) -> [UInt8] {
    let sequence = Array("\(esc)[".utf8) + parameters + Array("m".utf8)
    var parser = Parser()
    var read: [UInt8] = []
    for chunk in [Array(sequence[..<split]), Array(sequence[split...])] {
        var index = 0
        while let token = parser.next(in: chunk.span, from: &index) {
            guard case .function(.csi(.graphicRendition)) = token else { continue }
            read = parser.parameters.withBytes(in: chunk.span) { bytes in bytes.indices.map { bytes[$0] } }
        }
    }
    return read
}

/// Stores parameters, as the parser stores those of a header that arrives in pieces.
private func stored(_ bytes: [UInt8]) -> Parameters {
    var parameters = Parameters()
    parameters.store(bytes[...])
    return parameters
}

/// Lends parameters from the chunk they arrived in, as the parser lends those of a header that arrives whole.
private func lent(_ bytes: [UInt8]) -> Parameters {
    var parameters = Parameters()
    parameters.lend(bytes.indices)
    return parameters
}

/// Expects parameters to read as the reference reads the bytes that arrived.
private func expectReading(_ parameters: Parameters, in chunk: [UInt8] = [], of arrived: [UInt8],
                           sourceLocation: SourceLocation = #_sourceLocation) {
    let reference = Reading(arrived)
    let bytes = parameters.withBytes(in: chunk.span) { bytes in bytes.indices.map { bytes[$0] } }
    #expect(Reading(bytes) == reference, "read \(bytes.count) bytes", sourceLocation: sourceLocation)
    #expect(parameters.count(in: chunk.span) == reference.parameters.count, sourceLocation: sourceLocation)
    let values = (0...Parameters.limit + 1).map { parameters.value($0, in: chunk.span, default: -1) }
    let expected = (0...Parameters.limit + 1).map { index in
        index < reference.parameters.count && reference.parameters[index] != 0 ? reference.parameters[index] : -1
    }
    #expect(values == expected, sourceLocation: sourceLocation)
    var style = Terminal.Style(), expectedStyle = Terminal.Style()
    parameters.withBytes(in: chunk.span) { style.applySGR($0) }
    expectedStyle.applySGR(Array(reference.text.utf8).span)
    #expect(style == expectedStyle, sourceLocation: sourceLocation)
}

@Test func parametersReadTheSameAtEverySplit() {
    var random = SplitMix(state: 1)
    var runs = (0..<400).map { _ in randomParameters(length: Int.random(in: 0...48, using: &random), using: &random) }
    runs += ["", ";", ":", "0", "00:00", "38:2::255:128:0;1", "65535;65536;2147483648;99999999999"].map { Array($0.utf8) }
    for bytes in runs {
        for split in 0...bytes.count + 3 { #expect(readSplit(bytes, at: split) == bytes) }
        expectReading(lent(bytes), in: bytes, of: bytes)
        expectReading(stored(bytes), of: bytes)
    }
}
