import AppKit
import Observation
import SwiftUI
import WebKit

/// A web split's page: WebKit's page, the address it was last asked for, and what it shows when that address doesn't
/// load. WebKit forgets an address that never loaded, so the page keeps it to retry, show and save.
@MainActor @Observable package final class Page {
    enum Problem: Equatable {
        /// A local address whose server isn't up yet, which loads the moment it answers.
        case waiting
        /// Any other failure, with the reason the system gives.
        case failed(String)
    }

    let web = WebPage()
    private(set) var address: URL
    private(set) var problem: Problem?
    /// The page's icon, once it has loaded one.
    private(set) var icon: NSImage?
    /// Whether the system's find bar shows over the page.
    var isFinding = false
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var iconLoad: Task<Void, Never>?

    init(_ address: URL) {
        self.address = address
        web.isInspectable = true
        watcher = watch()
        load(address)
    }

    isolated deinit {
        watcher?.cancel()
        iconLoad?.cancel()
    }

    func load(_ url: URL) {
        if !Self.isSameSite(url, address) {
            iconLoad?.cancel()
            icon = nil
        }
        address = url
        problem = nil
        _ = web.load(url)
    }

    /// Loads the address again, as waiting does until its server answers.
    func retry() {
        _ = web.load(address)
    }

    /// Reloads what the page shows, or tries its address again when it didn't load, rather than the page before it.
    func reload() {
        switch problem {
        case .waiting: retry()
        case .failed: load(address)
        case nil: if web.url == nil { retry() } else { _ = web.reload() }
        }
    }

    /// Follows every navigation, including a link's in the page. WebKit ends the sequence at each failure, so this
    /// follows it again.
    private func watch() -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled, let web = self?.web {
                do {
                    for try await event in web.navigations {
                        guard let self else { return }
                        switch event {
                        case .committed:
                            if let url = web.url {
                                if !Self.isSameSite(url, address) { icon = nil }
                                address = url
                            }
                            problem = nil
                        case .finished:
                            Workspace.shared.retitle(address, web.title)
                            loadIcon()
                        default: break
                        }
                    }
                    return
                } catch WebPage.NavigationError.failedProvisionalNavigation(let error) {
                    self?.failed(error as NSError)
                } catch {
                    continue
                }
            }
        }
    }

    private func failed(_ error: NSError) {
        guard error.code != NSURLErrorCancelled else { return }
        if let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL { address = url }
        icon = nil
        problem = Self.waits(on: error, at: address) ? .waiting : .failed(error.localizedDescription)
    }

    /// Whether a failure is a local server that isn't up yet, which is worth waiting for.
    static func waits(on error: NSError, at address: URL) -> Bool {
        let refused = [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut]
        return error.domain == NSURLErrorDomain && refused.contains(error.code) && Workspace.isLocal(address)
    }

    /// Whether two addresses are on one site, which shares its icon. Two servers on this Mac differ by their ports.
    static func isSameSite(_ one: URL, _ other: URL) -> Bool {
        one.host() == other.host() && one.port == other.port
    }

    /// How long waiting rests before its next try, from a quarter second, doubling up to two seconds.
    static func delay(afterTries tries: Int) -> Duration {
        .milliseconds(min(250 << min(tries, 3), 2_000))
    }

    /// Loads the first of the page's icons that decodes, then the site's `/favicon.ico`, beside the navigations, so
    /// a slow icon never holds them up. The icon only takes its place while the page is still on its site.
    private func loadIcon() {
        iconLoad?.cancel()
        let site = address
        iconLoad = Task { [weak self, web] in
            let links = try? await web.callJavaScript("""
                return [...document.querySelectorAll('link[rel~="icon"]')].map(link => link.href)
                """) as? [Any]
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

/// A page with the swipe back and forward and the system's find bar, and over it the glass canvas while its local
/// server isn't up yet, which tries again until it answers, or after another failure, with its reason and Try Again.
struct PageView: View {
    @Bindable var page: Page
    /// How far the strip reaches down over the page, which is nothing unless the page's split is at the window's top.
    @State private var strip: CGFloat = 0

    var body: some View {
        WebView(page.web)
            .webViewBackForwardNavigationGestures(.enabled)
            .findNavigator(isPresented: $page.isFinding)
            // The page scrolls under the strip and starts below it. The find bar sits at the page's very top, so the
            // page moves below the strip while it shows.
            .safeAreaPadding(.top, page.isFinding ? 0 : strip)
            .padding(.top, page.isFinding ? strip : 0)
            .onGeometryChange(for: CGFloat.self) { [height = StripMotion.height] in
                max(0, height - $0.frame(in: .global).minY)
            } action: {
                strip = $0
            }
            .overlay {
                if let problem = page.problem {
                    ZStack {
                        WindowMaterial()
                        switch problem {
                        case .waiting:
                            VStack(spacing: 12) {
                                ProgressView().controlSize(.small)
                                Text("Waiting for \(page.address.host(percentEncoded: false) ?? "")\(page.address.port.map { ":\($0)" } ?? "")")
                                    .foregroundStyle(.secondary)
                            }
                        case .failed(let reason):
                            VStack(spacing: 14) {
                                Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                Button("Try Again") { page.load(page.address) }
                                    .buttonStyle(.glassProminent)
                            }
                            .padding(24)
                        }
                    }
                    .font(.system(size: 13))
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: page.problem)
            .task(id: page.problem == .waiting ? page.address : nil) {
                var tries = 0
                while page.problem == .waiting {
                    do { try await Task.sleep(for: Page.delay(afterTries: tries)) } catch { return }
                    if page.problem == .waiting, !page.web.isLoading { page.retry() }
                    tries += 1
                }
            }
    }
}
