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

    @Test func reloadAfterAFailureTriesTheFailedAddressRatherThanThePageBeforeIt() async throws {
        let before = URL(string: "data:text/html,<title>Before</title>")!
        let page = Page(before)
        try await settle(page) { page.web.title == "Before" }
        let failing = URL(string: "https://thrush-reload.invalid/")!
        page.load(failing)
        try await settle(page) { page.problem != nil }
        page.reload()
        try await Task.sleep(for: .seconds(1))
        try await settle(page) { !page.web.isLoading }
        #expect(page.address == failing, "Reload should try the address that failed, not reload the page before it.")
        #expect(page.problem != nil)
    }

    @Test func waitingTriesAgainSoonThenEveryTwoSeconds() {
        #expect((0..<6).map(Page.delay(afterTries:)) ==
                    [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(2), .seconds(2)])
    }

    /// Waits for a page's navigations to bring it to a state.
    private func settle(_ page: Page, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            #expect(ContinuousClock.now < deadline, "The page never settled.")
            guard ContinuousClock.now < deadline else { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
