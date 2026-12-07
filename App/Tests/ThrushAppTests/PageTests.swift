import Foundation
import Testing
@testable import ThrushApp

@MainActor struct PageTests {
    @Test func onlyALocalServerThatIsntUpYetIsWaitedFor() {
        let refused = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
        #expect(Page.waits(on: refused, at: URL(string: "http://localhost:5173/")!))
        #expect(Page.waits(on: refused, at: URL(string: "http://app.localhost/")!))
        #expect(!Page.waits(on: refused, at: URL(string: "https://example.com/")!), "Only a local server is ours to start.")
        let missing = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)
        #expect(!Page.waits(on: missing, at: URL(string: "http://localhost:5173/")!), "A name that doesn't resolve won't.")
    }

    @Test func waitingTriesAgainSoonThenEveryTwoSeconds() {
        #expect((0..<6).map(Page.delay(afterTries:)) ==
                    [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(2), .seconds(2)])
    }
}
