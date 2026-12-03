import Foundation
import ThrushFixtures

/// Serves the differential harness: reads one JSON request per line and writes one JSON result per line.
///
/// The harness keeps one process open, so each case costs only its replay.
@main
enum ConformanceRunner {
    enum Request: Decodable {
        /// A case to run, answered with where Thrush's checkpoints differ from the case's reference checkpoints.
        case run(ConformanceCase)
        /// `{ replays: case, probe: [part] }`, answered with ThrushCore's replays of the case, where a
        /// terminal resumed from each first differs from the live one, and the live terminal's checkpoints.
        case replays(ConformanceCase, probe: [[UInt8]])

        private enum CodingKeys: String, CodingKey { case replays, probe }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.replays) {
                self = .replays(try container.decode(ConformanceCase.self, forKey: .replays),
                                probe: try container.decode([Data].self, forKey: .probe).map { [UInt8]($0) })
            } else {
                self = .run(try ConformanceCase(from: decoder))
            }
        }
    }

    static func main() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            let result: any Encodable
            switch try decoder.decode(Request.self, from: Data(line.utf8)) {
            case .run(let testCase):
                result = ["differences": testCase.differences(in: testCase.run())]
            case .replays(let testCase, let probe):
                result = testCase.replays(probe: probe)
            }
            FileHandle.standardOutput.write(try encoder.encode(result) + Data("\n".utf8))
        }
    }
}
