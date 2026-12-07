import AppKit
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

    @Test func aDownloadLandsInTheDownloadsFolderUnderAFreeName() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        Page.downloadsFolder = folder
        defer { Page.downloadsFolder = .downloadsDirectory }
        let site = try await Site(["/notes": Data("first".utf8)], attachments: ["/notes"])
        let page = Page(site.address.appending(path: "notes"))
        let first = folder.appending(path: "notes.txt"), second = folder.appending(path: "notes 2.txt")
        try await settle(page) { FileManager.default.fileExists(atPath: first.path(percentEncoded: false)) }
        page.load(site.address.appending(path: "notes"))
        try await settle(page) { FileManager.default.fileExists(atPath: second.path(percentEncoded: false)) }
        #expect(try String(contentsOf: first, encoding: .utf8) == "first")
        #expect(page.problem == nil, "A download isn't a page that failed.")
    }

    @Test func aDownloadsNameStaysInItsFolder() {
        let folder = URL(filePath: "/tmp/thrush-downloads-\(UUID().uuidString)/", directoryHint: .isDirectory)
        #expect(Page.destination(for: "../../.ssh/config", in: folder).lastPathComponent == "config")
        #expect(Page.destination(for: "..", in: folder).lastPathComponent == "Download")
        #expect(Page.destination(for: "", in: folder).lastPathComponent == "Download")
    }

    @Test func theStripsRowShowsAPagesOwnBackgroundAndTheCanvasUnderABarePage() async throws {
        let site = try await Site(["/styled": Data("<style>html { background: #0E1620 }</style><title>Styled</title>".utf8),
                                   "/bare": Data("<title>Bare</title>".utf8)])
        let styled = Page(site.address.appending(path: "styled"))
        let bare = Page(site.address.appending(path: "bare"))
        #expect(styled.view.underPageBackgroundColor.alphaComponent == 0, "Before it loads, a page shows the canvas.")
        try await settle(styled) {
            styled.view.underPageBackgroundColor.usingColorSpace(.sRGB).map {
                (Int(($0.redComponent * 255).rounded()), Int(($0.greenComponent * 255).rounded()),
                 Int(($0.blueComponent * 255).rounded())) == (0x0E, 0x16, 0x20)
            } ?? false
        }
        #expect(styled.background == styled.view.underPageBackgroundColor, "The strip's row takes the page's background.")
        try await settle(bare) { bare.title == "Bare" && !bare.isLoading }
        try await Task.sleep(for: .milliseconds(500))
        #expect(bare.view.underPageBackgroundColor.alphaComponent == 0, "A page with no background shows the canvas.")
        #expect(bare.background == nil)
        #expect(Page.color("rgba(14, 22, 32, 0.5)")?.alphaComponent == 0.5)
        #expect(Page.isTransparent("rgba(0, 0, 0, 0)") && Page.color("color(srgb 1 0 0)") == nil)
    }

    @Test func aPageUnderAZoomedSplitIsntShowing() {
        let behind = Split(id: UUID(), content: .page(Page(URL(string: "about:blank")!)))
        let zoomed = Split(id: UUID(), content: .page(Page(URL(string: "about:blank")!)))
        let tab = Tab(behind)
        tab.insert(zoomed, beside: behind.id, on: .horizontal)
        tab.focus = zoomed.id
        #expect(tab.shows(behind.page!) && tab.shows(zoomed.page!))
        tab.isMaximized = true
        #expect(!tab.shows(behind.page!), "A page a zoomed split covers shouldn't put its dialogs over that split.")
        #expect(tab.shows(zoomed.page!))
    }

    @Test func closingASignInSheetAnswersTheAlertOnIt() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .titled,
                              backing: .buffered, defer: false)
        let sheet = Page.Sheet(page: Page(URL(string: "about:blank")!), opener: Page(URL(string: "about:blank")!),
                               size: CGSize(width: 480, height: 360), over: window)
        window.beginSheet(sheet)
        var answered = false
        NSAlert().beginSheetModal(for: sheet) { _ in answered = true }
        sheet.end()
        #expect(answered, "The page waits on the alert's answer until it hears one.")
        #expect(window.sheets.isEmpty && sheet.sheets.isEmpty)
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

    /// Serves `files`, and those in `attachments` as attachments to download.
    init(_ files: [String: Data], attachments: Set<String> = []) async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = files[path]
                var response = Data("HTTP/1.1 \(body == nil ? "404 Not Found" : "200 OK")\r\n".utf8)
                if attachments.contains(path) {
                    response.append(Data("Content-Disposition: attachment; filename=\"notes.txt\"\r\n".utf8))
                }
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
