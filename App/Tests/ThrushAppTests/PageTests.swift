import Foundation
import Network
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
        try await settle(page) { page.title == "Before" }
        let failing = URL(string: "https://thrush-reload.invalid/")!
        page.load(failing)
        try await settle(page) { page.problem != nil }
        page.reload()
        try await Task.sleep(for: .seconds(1))
        try await settle(page) { !page.isLoading }
        #expect(page.address == failing, "Reload should try the address that failed, not reload the page before it.")
        #expect(page.problem != nil)
    }

    @Test func goingToAnotherSiteWhoseIconIsMissingShowsNoIcon() async throws {
        let icon = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGN4FqBBEmIY1TCqYfhqAADQeF4Q06foawAAAABJRU5ErkJggg==")!
        let first = try await Site(["/": Data("<title>First</title><link rel=icon href=/icon.png>".utf8), "/icon.png": icon])
        // The same host on another port, as two dev servers on this Mac are.
        let second = try await Site(["/": Data("<title>Second</title>".utf8)])
        let page = Page(first.address)
        try await settle(page) { page.icon != nil }
        page.load(second.address)
        #expect(page.icon == nil, "Another site shouldn't show the last one's icon while it loads.")
        try await settle(page) { page.title == "Second" && !page.isLoading }
        try await Task.sleep(for: .seconds(1))
        #expect(page.icon == nil, "A site whose icon is missing should show none.")
    }

    @Test func aPageThatMovesItsOwnAddressKeepsItsAddress() async throws {
        let site = try await Site(["/": Data("<title>App</title><script>history.pushState({}, '', '/inbox')</script>".utf8)])
        let page = Page(site.address)
        try await settle(page) { page.address.path() == "/inbox" }
        #expect(page.address.path() == "/inbox", "A single-page app's own move should be the address the field and save show.")
    }

    @Test func sitesSeeSafari() async throws {
        let site = try await Site(["/": Data("<script>document.title = navigator.userAgent</script>".utf8)])
        let page = Page(site.address)
        try await settle(page) { page.title.contains("Safari") }
        #expect(page.title.hasPrefix("Mozilla/5.0 (Macintosh;") && page.title.contains(" Version/"),
                "A page's user agent should read as Safari's: \(page.title)")
        #expect(page.title.hasSuffix(" Safari/605.1.15"))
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

/// A web server on this Mac with a few files, and nothing at any other path.
private final class Site {
    private let listener: NWListener
    let address: URL

    init(_ files: [String: Data]) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = files[path]
                var response = Data("HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n".utf8)
                response.append(Data("Content-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n".utf8))
                response.append(body ?? Data())
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                continuation.resume(returning: listener.port?.rawValue ?? 0)
            }
            listener.start(queue: .main)
        }
        self.listener = listener
        address = URL(string: "http://127.0.0.1:\(port)/")!
    }

    deinit { listener.cancel() }
}
