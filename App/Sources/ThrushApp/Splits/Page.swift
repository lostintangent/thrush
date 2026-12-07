import AppKit
import Observation
import SwiftUI
import WebKit

/// A web split's page: WebKit's view of it, the address it was last asked for, and what it shows when that address
/// doesn't load. WebKit forgets an address that never loaded, so the page keeps it to retry, show and save.
@MainActor @Observable package final class Page: NSObject {
    enum Problem: Equatable {
        /// A local address whose server isn't up yet, which loads the moment it answers.
        case waiting
        /// Any other failure, with the reason the system gives.
        case failed(String)
    }

    /// The web view, which every page's tab shares sign-ins and storage with.
    let view: WKWebView

    /// What a right-click on the page offers after WebKit's own items, which its split sets.
    var menuItems: (@MainActor () -> [NSMenuItem])? {
        get { (view as? WebView)?.menuItems }
        set { (view as? WebView)?.menuItems = newValue }
    }

    /// A web view whose menu ends with the split's items, as a terminal's does, and which says when its page plays sound.
    private final class WebView: WKWebView {
        var menuItems: (@MainActor () -> [NSMenuItem])?

        override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
            super.willOpenMenu(menu, with: event)
            guard let items = menuItems?(), !items.isEmpty else { return }
            menu.addItem(.separator())
            items.forEach(menu.addItem)
        }

        /// Whether the page plays sound someone could hear, muted by the app or not. WebKit's public API says only
        /// whether media plays, which a silent video does too, so this asks WebKit's own, as Safari's tabs do, and
        /// reads false if a later WebKit drops it.
        @objc dynamic var isPlayingSound: Bool { (self as AnyObject)._isPlayingAudio ?? false }
        @objc class var keyPathsForValuesAffectingIsPlayingSound: Set<String> { ["_isPlayingAudio"] }

        /// Silences the page's sound or lets it out again, with WebKit's own call, while its media plays on.
        func mute(_ muted: Bool) { (self as AnyObject)._setPageMuted?(muted ? 1 : 0) }
    }
    private(set) var address: URL
    private(set) var problem: Problem?
    /// The page's icon, once it has loaded one.
    private(set) var icon: NSImage?
    private(set) var title = ""
    private(set) var isLoading = false
    /// How far along the page's load is, from 0 to 1.
    private(set) var progress = 0.0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// Whether the page plays sound someone could hear, or would if it weren't muted.
    private(set) var isPlayingSound = false
    /// Whether the page's sound is silenced, as a muted tab's is in Safari, from now until it's let out again.
    var isMuted = false {
        didSet { (view as? WebView)?.mute(isMuted) }
    }
    /// The page's color, which the strip's row shows above it: its theme color, else the background at its top edge,
    /// else WebKit's own pick, which is the page's canvas once it paints and the web view's own color before.
    private(set) var background: NSColor = .controlBackgroundColor {
        didSet { paintBehindPage() }
    }
    /// Finds in the page with the system's find bar, which the page's view holds.
    @ObservationIgnored fileprivate let finder = NSTextFinder()
    @ObservationIgnored private let findClient = FindClient()
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var iconLoad: Task<Void, Never>?
    /// The page's downloads under way, which WebKit holds only weakly.
    @ObservationIgnored private var downloads: Set<WKDownload> = []
    /// Where downloads go, which tests move.
    static var downloadsFolder = URL.downloadsDirectory
    /// The address of a page that shows nothing yet, as a new web tab's does.
    static let blank = URL(string: "about:blank")!

    /// A page that loads an address.
    convenience init(_ address: URL) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.applicationNameForUserAgent = Self.safari
        // A video can fill the screen, as in Safari.
        configuration.preferences.isElementFullscreenEnabled = true
        self.init(view: WebView(frame: .zero, configuration: configuration), address: address)
        load(address)
    }

    /// A page in a web view WebKit made for a window another page opened, which loads what that page asked for.
    private init(view: WebView, address: URL) {
        self.address = address
        self.view = view
        super.init()
        view.isInspectable = true
        view.allowsBackForwardNavigationGestures = true
        paintBehindPage()
        view.navigationDelegate = self
        view.uiDelegate = self
        findClient.view = view
        finder.client = findClient
        finder.isIncrementalSearchingEnabled = true
        finder.incrementalSearchingShouldDimContentView = true
        observations = [
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.title = view.title ?? "" } },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            view.observe(\.estimatedProgress) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.progress = view.estimatedProgress }
            },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            view.observe(\.canGoForward) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.canGoForward = view.canGoForward }
            },
            view.observe(\.isPlayingSound) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.isPlayingSound = view.isPlayingSound }
            },
            // A page's own scripts move its address without a navigation, as a single-page app's links do.
            view.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self, self.problem == nil, let url = view.url else { return }
                    if !Self.isSameSite(url, self.address) { self.icon = nil }
                    self.address = url
                    if !view.isLoading { self.matchUnderPage() }
                }
            },
            // The page painted a background of its own, so the row takes it at once rather than show the last page's.
            view.observe(\.underPageBackgroundColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.repaint() } },
            // A page can follow the Mac between Dark and Light with a background for each.
            view.observe(\.effectiveAppearance) { [weak self] _, _ in MainActor.assumeIsolated { self?.repaint() } },
            view.observe(\.themeColor) { [weak self] view, _ in
                MainActor.assumeIsolated { if !view.isLoading { self?.matchUnderPage() } }
            },
        ]
    }

    isolated deinit {
        iconLoad?.cancel()
    }

    func load(_ url: URL) {
        if !Self.isSameSite(url, address) {
            iconLoad?.cancel()
            icon = nil
        }
        address = url
        problem = nil
        if url == Self.blank {
            // A blank page follows the Mac between Dark and Light.
            view.loadHTMLString("<meta name=color-scheme content='light dark'>", baseURL: nil)
        } else {
            view.load(URLRequest(url: url))
        }
    }

    /// Loads the address again, as waiting does until its server answers.
    func retry() {
        view.load(URLRequest(url: address))
    }

    /// Reloads what the page shows, or tries its address again when it didn't load, rather than the page before it.
    func reload() {
        switch problem {
        case .waiting: retry()
        case .failed: load(address)
        case nil: if view.url == nil { retry() } else { view.reload() }
        }
    }

    func goBack() { view.goBack() }
    func goForward() { view.goForward() }
    func stop() { view.stopLoading() }

    /// Shows the find bar, or finds the next or previous match.
    func find(_ action: NSTextFinder.Action) { finder.performAction(action) }

    /// The web view as the find bar's client, reading the page as something to find in rather than edit, so the bar
    /// offers no Replace.
    private final class FindClient: NSObject, NSTextFinderClient {
        weak var view: WKWebView?

        var isEditable: Bool { false }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || view?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { view }
    }

    private func failed(_ error: NSError) {
        // A navigation that another replaced, or that became a download, didn't fail.
        guard error.code != NSURLErrorCancelled, !(error.domain == "WebKitErrorDomain" && error.code == 102) else { return }
        if let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL { address = url }
        icon = nil
        problem = Self.waits(on: error, at: address) ? .waiting : .failed(error.localizedDescription)
    }

    /// What a page's user agent ends with, so sites see the Safari on this Mac. Some sites turn away a browser they
    /// don't recognize, and WebKit alone names no browser.
    static let safari: String = {
        let info = NSDictionary(contentsOfFile: "/Applications/Safari.app/Contents/Info.plist")
        let version = info?["CFBundleShortVersionString"] as? String ?? "26.0"
        return "Version/\(version) Safari/605.1.15"
    }()

    /// Whether a failure is a local server that isn't up yet, which is worth waiting for.
    static func waits(on error: NSError, at address: URL) -> Bool {
        let refused = [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut]
        return error.domain == NSURLErrorDomain && refused.contains(error.code) && Workspace.isLocal(address)
    }

    /// Whether two addresses are on one site, which shares its icon. Two servers on this Mac differ by their ports.
    /// The page's site as the strip names it: its host, and its port when the address has one, since two local
    /// servers differ only by port.
    var site: String {
        (address.host(percentEncoded: false) ?? "") + (address.port.map { ":\($0)" } ?? "")
    }

    static func isSameSite(_ one: URL, _ other: URL) -> Bool {
        one.host() == other.host() && one.port == other.port
    }

    /// How long waiting rests before its next try, from a quarter second, doubling up to two seconds.
    static func delay(afterTries tries: Int) -> Duration {
        .milliseconds(min(250 << min(tries, 3), 2_000))
    }

    /// Gives the row WebKit's own pick of the page's color at once, then matches it to the page.
    private func repaint() {
        background = view.themeColor ?? view.underPageBackgroundColor
        matchUnderPage()
    }

    /// Gives the strip's row the page's color, as Safari tints its tab bar: the page's theme color, else the background
    /// at its top edge, so a page whose color is on an inner element or a sticky header shows it, else WebKit's own
    /// pick. A color in a form this doesn't read is left to WebKit.
    private func matchUnderPage() {
        Task { [view] in
            let backgrounds = try? await view.callAsyncJavaScript("""
                const colors = []
                for (let element = document.elementFromPoint(innerWidth / 2, 0); element; element = element.parentElement)
                    colors.push(getComputedStyle(element).backgroundColor)
                return colors
                """, contentWorld: .defaultClient) as? [String]
            let edge = (backgrounds ?? []).first { !Self.isTransparent($0) }.flatMap(Self.color)
            background = view.themeColor ?? edge ?? view.underPageBackgroundColor
        }
    }

    /// Paints the web view's own background, which shows wherever the page paints nothing, in the page's color. Above
    /// a page at its top, under the strip, that's the row. WebKit offers no public way to set it, so this is the app's
    /// one private call, which docs/app/README.md names. On a macOS without it, the row shows WebKit's own gray or
    /// white, and the page capture test fails on it.
    private func paintBehindPage() {
        let setBackgroundColor = Selector(("_setBackgroundColor:"))
        guard view.responds(to: setBackgroundColor) else { return }
        view.perform(setBackgroundColor, with: background)
    }

    static func isTransparent(_ css: String) -> Bool {
        css == "transparent" || Self.color(css)?.alphaComponent == 0
    }

    /// A color as a page's computed style gives it, `rgb(14, 22, 32)` or `rgba(14, 22, 32, 0.5)`.
    static func color(_ css: String) -> NSColor? {
        guard css.hasPrefix("rgb(") || css.hasPrefix("rgba("), css.hasSuffix(")") else { return nil }
        let parts = css.drop { $0 != "(" }.dropFirst().dropLast().split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3 || parts.count == 4 else { return nil }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255,
                       alpha: parts.count == 4 ? parts[3] : 1)
    }

    /// Loads the first of the page's icons that decodes, then the site's `/favicon.ico`, beside the navigations, so
    /// a slow icon never holds them up. The icon only takes its place while the page is still on its site.
    private func loadIcon() {
        iconLoad?.cancel()
        let site = address
        iconLoad = Task { [weak self, view] in
            let links = try? await view.callAsyncJavaScript("""
                return [...document.querySelectorAll('link[rel~="icon"]')].map(link => link.href)
                """, contentWorld: .defaultClient) as? [Any]
            guard let address = self?.address else { return }
            let urls = (links ?? []).compactMap { ($0 as? String).flatMap(URL.init(string:)) }
                + [URL(string: "/favicon.ico", relativeTo: address)].compactMap { $0 }
            for url in urls where ["http", "https", "data"].contains(url.scheme?.lowercased()) {
                let request = URLRequest(url: url, timeoutInterval: 10)
                guard let (data, response) = try? await URLSession.shared.data(for: request) else { continue }
                guard !Task.isCancelled, let self, Self.isSameSite(self.address, site) else { return }
                if (response as? HTTPURLResponse)?.statusCode ?? 200 == 200, let image = NSImage(data: data) {
                    icon = image
                    return
                }
            }
        }
    }
}

extension Page: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    /// Downloads what a link asks to, such as one with the download attribute.
    package func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async
        -> WKNavigationActionPolicy {
        navigationAction.shouldPerformDownload ? .download : .allow
    }

    /// Downloads what a page can't show, or what its server sends as an attachment.
    package func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        let isAttachment = disposition?.lowercased().hasPrefix("attachment") == true
        return isAttachment || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    package func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        follow(download)
    }

    package func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        follow(download)
    }

    private func follow(_ download: WKDownload) {
        download.delegate = self
        downloads.insert(download)
    }

    /// Saves a download in the Downloads folder under the name its server suggests, kept to that folder, with a number
    /// added when the name is taken, as Finder does.
    package func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                          suggestedFilename: String) async -> URL? {
        Self.destination(for: suggestedFilename, in: Self.downloadsFolder)
    }

    /// Quarantines a finished download and bounces the Dock's Downloads stack, as Safari does. The app quarantines each
    /// download itself, since quarantining everything it writes would reach every file its terminals write too.
    package func downloadDidFinish(_ download: WKDownload) {
        downloads.remove(download)
        guard var file = download.progress.fileURL else { return }
        var quarantine: [String: Any] = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
        if let source = download.originalRequest?.url { quarantine[kLSQuarantineDataURLKey as String] = source }
        var values = URLResourceValues()
        values.quarantineProperties = quarantine
        try? file.setResourceValues(values)
        DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"),
                                                     object: file.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    package func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        downloads.remove(download)
    }

    /// Where a download named `suggested` goes in `folder`: its last path part alone, so it can't leave the folder, and
    /// a free name.
    static func destination(for suggested: String, in folder: URL) -> URL {
        var name = (suggested as NSString).lastPathComponent
        if name.isEmpty || name == "." || name == ".." || name == "/" { name = "Download" }
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var url = folder.appending(path: name)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            number += 1
        }
        return url
    }

    package func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = webView.url {
            if !Self.isSameSite(url, address) { icon = nil }
            address = url
        }
        problem = nil
    }

    package func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Workspace.shared.retitle(address, webView.title ?? "")
        loadIcon()
        matchUnderPage()
    }

    package func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                         withError error: any Error) {
        failed(error as NSError)
    }

    /// A page that stopped partway, such as when its server went away, says so as a page that never loaded does.
    package func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        failed(error as NSError)
    }

    /// Opens a window a page asks for, which keeps its opener, as Safari does: a tab beside the page, or for a window of
    /// a given size, such as another site's sign-in, a sheet over the page that closes once the window closes itself.
    /// A page no one sees opens even a sized window as a tab, so it never covers what's in front.
    package func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                         for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let page = Page(view: WebView(frame: .zero, configuration: configuration),
                        address: navigationAction.request.url ?? Self.blank)
        // A window a sign-in opens goes beside the page the sign-in is for, since a sheet holds only one.
        let sheet = webView.window as? Sheet
        if sheet == nil, let width = windowFeatures.width?.doubleValue, let height = windowFeatures.height?.doubleValue,
           width > 0, height > 0, let window = showingWindow {
            window.beginSheet(Sheet(page: page, opener: self, size: CGSize(width: width, height: height), over: window))
        } else {
            Workspace.shared.open(page, besideTabOf: sheet?.opener ?? self)
        }
        return page.view
    }

    /// Closes the page's sheet, or its split, once its own script closes its window.
    package func webViewDidClose(_ webView: WKWebView) {
        if let sheet = webView.window as? Sheet {
            sheet.end()
        } else {
            Workspace.shared.close(self)
        }
    }

    /// Draws the page again when the process that drew it ended, rather than leaving it blank.
    package func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }

    package func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                         initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, from: frame, buttons: ["OK"])
    }

    package func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                         initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, from: frame, buttons: ["OK", "Cancel"]) == .alertFirstButtonReturn
    }

    package func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                         defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame.size.width = 260
        let answer = await ask(prompt, from: frame, buttons: ["OK", "Cancel"], field: field)
        return answer == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// Lets a page take the files the person chooses, in the system's open panel as a sheet on its window.
    package func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                         initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard let window = showingWindow else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    /// Asks before a site uses the person's location, in WebKit's own prompt, as it does for the camera and microphone.
    package func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                         initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision {
        .prompt
    }

    /// Shows a page's alert, confirmation or question in the system's alert as a sheet on its window, headed by the site
    /// that asks, as browsers do. Returns nil at once for a page that isn't showing, so a tab behind another never takes
    /// the window, and the page hears OK for an alert and Cancel otherwise.
    private func ask(_ message: String, from frame: WKFrameInfo, buttons: [String],
                     field: NSTextField? = nil) async -> NSApplication.ModalResponse? {
        guard let window = showingWindow else { return nil }
        let alert = NSAlert()
        let host = frame.securityOrigin.host
        alert.messageText = host.isEmpty ? "This page says" : "“\(host)” says"
        alert.informativeText = message
        for title in buttons { alert.addButton(withTitle: title) }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return await alert.beginSheetModal(for: window)
    }

    /// The window the page shows in, when it's in a sheet or its tab is the one its window shows.
    private var showingWindow: NSWindow? {
        guard let window = view.window, window is Sheet || Workspace.shared.shows(self) else { return nil }
        return window
    }
}

extension Page {
    /// A window another page opened at a size, such as a sign-in, which shows over its opener until it closes itself or
    /// Esc or ⌘W closes it.
    final class Sheet: NSWindow {
        private let page: Page
        /// The page that opened the sheet, beside which a window the sheet opens goes.
        let opener: Page

        init(page: Page, opener: Page, size: CGSize, over window: NSWindow) {
            self.page = page
            self.opener = opener
            // No smaller than a sign-in can use, and no larger than the window it covers.
            let bounds = window.contentLayoutRect.insetBy(dx: 24, dy: 24)
            let frame = CGRect(origin: .zero, size: CGSize(width: min(max(size.width, 320), bounds.width),
                                                           height: min(max(size.height, 240), bounds.height)))
            super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
            contentView = page.view
        }

        override func cancelOperation(_ sender: Any?) { end() }

        override func performClose(_ sender: Any?) { end() }

        /// Closes the sheet, after any alert or open panel its page shows on it, so the page hears their answers.
        func end() {
            for sheet in sheets { endSheet(sheet) }
            sheetParent?.endSheet(self)
        }
    }
}

extension Split {
    /// The page a web split shows.
    var page: Page? {
        if case .page(let page) = content { page } else { nil }
    }
}

/// A page with the swipe back and forward and the find bar, and over it the glass canvas while its local server isn't
/// up yet, which tries again until it answers, or after another failure, with its reason and Try Again.
struct PageView: View {
    @Bindable var page: Page
    /// How far the strip reaches down over the page, which is nothing unless the page's split is at the window's top.
    @State private var strip: CGFloat = 0

    var body: some View {
        Canvas(page: page, strip: strip)
            .onGeometryChange(for: CGFloat.self) { [height = StripMotion.height] in
                max(0, height - $0.frame(in: .global).minY)
            } action: {
                strip = $0
            }
            .overlay {
                if let problem = page.problem { notice(for: problem) }
            }
            .animation(.easeOut(duration: 0.15), value: page.problem)
            .task(id: page.problem == .waiting ? page.address : nil) {
                var tries = 0
                while page.problem == .waiting {
                    do { try await Task.sleep(for: Page.delay(afterTries: tries)) } catch { return }
                    if page.problem == .waiting, !page.isLoading { page.retry() }
                    tries += 1
                }
            }
    }

    /// The spinner while the page's local server isn't up yet, or the failure's reason with Try Again. Either way it's
    /// the one notice, so a failure after a wait changes what it says without fading the canvas.
    private func notice(for problem: Page.Problem) -> Notice {
        guard case .failed(let reason) = problem else { return Notice(title: "Waiting for \(page.site)") }
        let host = page.address.host(percentEncoded: false) ?? page.address.absoluteString
        return Notice(symbol: "exclamationmark.triangle", title: "Can\u{2019}t open \(host)", reason: reason,
                      action: ("Try Again", { page.load(page.address) }))
    }

    /// The web view in a view that holds the find bar below the strip. The page runs up under the strip, and its content
    /// starts below the strip and the bar while it shows, then scrolls up under them.
    private struct Canvas: NSViewRepresentable {
        let page: Page
        let strip: CGFloat

        func makeNSView(context: Context) -> Container { Container(page: page) }

        static func dismantleNSView(_ container: Container, coordinator: ()) { container.leave() }

        func updateNSView(_ container: Container, context: Context) {
            container.strip = strip
        }
    }

    final class Container: NSView, @preconcurrency NSTextFinderBarContainer {
        private let page: Page
        var strip: CGFloat = 0 { didSet { if strip != oldValue { needsLayout = true } } }
        var findBarView: NSView? {
            didSet {
                oldValue?.removeFromSuperview()
                if isFindBarVisible, let findBarView { addSubview(findBarView) }
                needsLayout = true
            }
        }
        var isFindBarVisible = false {
            didSet {
                guard isFindBarVisible != oldValue else { return }
                if let findBarView { if isFindBarVisible { addSubview(findBarView) } else { findBarView.removeFromSuperview() } }
                needsLayout = true
            }
        }

        init(page: Page) {
            self.page = page
            super.init(frame: .zero)
            addSubview(page.view)
            page.finder.findBarContainer = self
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }

        func findBarViewDidChangeHeight() { needsLayout = true }

        /// Lets go of the page's find bar as the view goes, since the finder holds its container without retaining it.
        func leave() {
            guard page.finder.findBarContainer === self else { return }
            page.finder.performAction(.hideFindInterface)
            page.finder.findBarContainer = nil
        }

        isolated deinit { leave() }

        func contentView() -> NSView? { page.view }

        override func layout() {
            super.layout()
            var top = strip
            if isFindBarVisible, let findBarView {
                findBarView.frame = CGRect(x: 0, y: strip, width: bounds.width, height: findBarView.frame.height)
                top = findBarView.frame.maxY
            }
            page.view.frame = bounds
            if page.view.obscuredContentInsets.top != top {
                page.view.obscuredContentInsets = NSEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
            }
        }
    }
}

/// WebKit's own calls for a page's sound, which Safari's tabs use and WebKit's public API lacks. A web view answers them
/// through `AnyObject`, which calls one only if the web view has it.
@objc private protocol PageSound {
    var _isPlayingAudio: Bool { get }
    /// Mutes the page's audio with 1, and lets it out with 0.
    func _setPageMuted(_ state: UInt)
}
