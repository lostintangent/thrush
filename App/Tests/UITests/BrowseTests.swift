import AppKit
import XCTest

/// Takes a web tab through what browsing asks of it: a link that opens a window opens a tab beside its page, a sign-in
/// window opens over its page, answers its opener and closes itself, a download lands quarantined in Downloads, a page's
/// alerts, confirmations and questions show as sheets and answer it, a page takes a file the person chooses, a site asks
/// before it uses the person's location, a video can fill the screen, and protected media can play.
@MainActor final class BrowseTests: XCTestCase {
    private var app: XCUIApplication!

    /// The site a terminal serves for the test, file by file.
    private static let site = [
        "index.html": """
            <title>Opener</title><a href="other.html" target="_blank">Open a tab</a>
            <button onclick="window.open('signin.html', 'signin', 'width=480,height=360')">Sign in</button>
            <a href="notes.txt" download>Download notes</a>
            <p id="status">Signed out</p>
            <button onclick="navigator.geolocation.getCurrentPosition(() => show('place', 'Located'),
                error => show('place', 'Location answered ' + error.code))">Locate</button>
            <p id="place">Not located</p>
            <button onclick="document.documentElement.requestFullscreen()">Fill the screen</button>
            <p id="screen">Windowed</p>
            <p id="drm">FairPlay unknown</p>
            <button onclick="alert('Hello from the page'); show('dialog', 'Alerted')">Alert</button>
            <button onclick="show('dialog', 'Confirmed ' + confirm('Keep going?'))">Confirm</button>
            <button onclick="show('dialog', 'Named ' + prompt('Your name?', 'Thrush'))">Name</button>
            <p id="dialog">Not asked</p>
            <input type="file" id="file" hidden onchange="show('upload', 'Uploaded ' + this.files[0].name)">
            <button onclick="document.getElementById('file').click()">Upload</button>
            <p id="upload">Nothing uploaded</p>
            <script>
            const show = (id, text) => document.getElementById(id).textContent = text
            addEventListener('message', event => show('status', event.data))
            document.addEventListener('fullscreenchange', () => show('screen', document.fullscreenElement ? 'Full screen' : 'Windowed'))
            navigator.requestMediaKeySystemAccess('com.apple.fps', [{initDataTypes: ['sinf'],
                videoCapabilities: [{contentType: 'video/mp4; codecs="avc1.42E01E"'}]}])
                .then(() => show('drm', 'FairPlay ready'), error => show('drm', 'FairPlay ' + error.name))
            </script>
            """,
        "other.html": "<title>Other</title><h1>Other page</h1>",
        "notes.txt": "Notes to download",
        "signin.html": """
            <title>Sign in</title>
            <button onclick="window.opener.postMessage('Signed in by the popup', '*'); window.close()">Done</button>
            """,
    ]

    func testWindowsOpenAsTabsAndSignInsOverTheirPage() throws {
        let env = ProcessInfo.processInfo.environment
        app = XCUIApplication(url: URL(fileURLWithPath: try XCTUnwrap(env["THRUSH_APP"])))
        app.launchArguments = ["-server", try XCTUnwrap(env["THRUSH_SERVER"])]
        app.launch()
        defer { app.terminate() }
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20), app.debugDescription)

        // The terminal serves the site on a free port, with http.server skipping the name lookup it makes as it binds,
        // which can raise macOS's local network prompt.
        let files = Self.site.map { name, html in "echo \(Data(html.utf8).base64EncodedString()) | base64 -d > $site/\(name); " }
        app.typeText("site=$(mktemp -d); " + files.joined() +
                     "port=$(python3 -c 'import socket; s = socket.socket(); s.bind((\"127.0.0.1\", 0)); " +
                     "print(s.getsockname()[1])'); " +
                     "python3 -c 'import runpy, socket; socket.getfqdn = lambda name: name; " +
                     "runpy.run_module(\"http.server\", run_name=\"__main__\")' $port --bind 127.0.0.1 --directory $site 2> /dev/null & " +
                     "echo \"port=$port.\"\n")
        var port = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            port = text.firstMatch(of: /port=(\d+)\./).map { String($0.1) } ?? ""
            return !port.isEmpty
        }, "The shell should serve the site. \(app.debugDescription)")
        open("http://127.0.0.1:\(port)/")
        let link = app.webViews.links["Open a tab"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 30), app.debugDescription)

        // A link that opens a window opens a tab right after its page's.
        link.click()
        XCTAssertTrue(app.webViews.staticTexts["Other page"].firstMatch.waitForExistence(timeout: 20),
                      "A link that opens a window should open it in a tab. \(app.debugDescription)")
        let tabs = window.staticTexts.matching(NSPredicate(format: "value == %@", "Other"))
        XCTAssertEqual(tabs.count, 1, "The window should open as one tab.")
        save("tab")

        // A sign-in window opens over its page, answers its opener and closes itself.
        app.typeKey("2", modifierFlags: .command)
        let signIn = app.webViews.buttons["Sign in"].firstMatch
        XCTAssertTrue(signIn.waitForExistence(timeout: 20), app.debugDescription)
        signIn.click()
        let sheet = window.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), "A sized window should open over its page. \(app.debugDescription)")
        let done = sheet.webViews.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), app.debugDescription)
        save("sign-in")
        done.click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 20), "The sign-in should close once it closes itself.")
        XCTAssertTrue(app.webViews.staticTexts["Signed in by the popup"].firstMatch.waitForExistence(timeout: 20),
                      "The sign-in should reach the page that opened it. \(app.debugDescription)")
        save("signed-in")
        // ⌘W closes a sign-in a person gives up on.
        signIn.click()
        XCTAssertTrue(sheet.waitForExistence(timeout: 20), app.debugDescription)
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "⌘W should close a sign-in sheet.")

        // A download lands in the Downloads folder, quarantined as Safari's downloads are.
        app.webViews.links["Download notes"].firstMatch.click()
        app.typeKey("1", modifierFlags: .command)
        // The output is spelled through a variable, so the typed command itself never matches.
        app.typeText("f=/Users/$(id -un)/Downloads/notes.txt; q=quarantine; for i in $(seq 20); do [ -f \"$f\" ] && break; " +
                     "sleep 0.5; done; xattr -p com.apple.$q \"$f\" > /dev/null 2>&1 && echo \"$q=yes.\" || echo \"$q=no.\"\n")
        var quarantined = ""
        XCTAssertTrue(wait(timeout: 20) {
            let text = self.app.textViews.firstMatch.value as? String ?? ""
            quarantined = text.firstMatch(of: /quarantine=(yes|no)\./).map { String($0.1) } ?? ""
            return !quarantined.isEmpty
        }, app.debugDescription)
        XCTAssertEqual(quarantined, "yes", "A download should land in Downloads with Gatekeeper's quarantine.")
        app.typeKey("2", modifierFlags: .command)

        // Protected media can play: WebKit offers FairPlay to the page.
        XCTAssertTrue(app.webViews.staticTexts["FairPlay ready"].firstMatch.waitForExistence(timeout: 20),
                      "A page should be offered FairPlay. \(app.webViews.staticTexts.allElementsBoundByIndex.map(\.label))")

        // A page's alert, confirmation and question show as sheets headed by its site, and answer the page.
        app.webViews.buttons["Alert"].firstMatch.click()
        let dialog = window.sheets.firstMatch
        XCTAssertTrue(dialog.staticTexts["“127.0.0.1” says"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(dialog.staticTexts["Hello from the page"].exists, app.debugDescription)
        save("alert")
        dialog.buttons["OK"].click()
        XCTAssertTrue(app.webViews.staticTexts["Alerted"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.webViews.buttons["Confirm"].firstMatch.click()
        XCTAssertTrue(dialog.buttons["Cancel"].waitForExistence(timeout: 10), app.debugDescription)
        dialog.buttons["OK"].click()
        XCTAssertTrue(app.webViews.staticTexts["Confirmed true"].firstMatch.waitForExistence(timeout: 10),
                      app.debugDescription)
        app.webViews.buttons["Name"].firstMatch.click()
        // The page's process waits on the answer, so the keys go to the field, since a key sent to the whole app has
        // XCTest read the page too.
        let answer = dialog.textFields.firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(answer.value as? String, "Thrush", "A question should offer its default answer.")
        answer.typeKey("a", modifierFlags: .command)
        answer.typeText("Bird\n")
        XCTAssertTrue(app.webViews.staticTexts["Named Bird"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)

        // A page takes the file the person chooses in the open panel, here the notes it downloaded.
        app.webViews.buttons["Upload"].firstMatch.click()
        let panel = window.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "A page should open the open panel. \(app.debugDescription)")
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText("/Users/\(NSUserName())/Downloads/notes.txt\n")
        let choose = panel.buttons["Open"].firstMatch
        XCTAssertTrue(wait { choose.exists && choose.isEnabled }, app.debugDescription)
        save("upload")
        choose.click()
        XCTAssertTrue(app.webViews.staticTexts["Uploaded notes.txt"].firstMatch.waitForExistence(timeout: 10),
                      "A page should take the file the person chose. \(app.debugDescription)")

        // A site asks before it uses the person's location.
        app.webViews.buttons["Locate"].firstMatch.click()
        let deny = app.buttons.matching(NSPredicate(format: "title BEGINSWITH 'Don' OR label BEGINSWITH 'Don'")).firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 20), "A site should ask before it uses the location. \(app.debugDescription)")
        save("location")
        deny.click()
        XCTAssertTrue(app.webViews.staticTexts["Location answered 1"].firstMatch.waitForExistence(timeout: 20),
                      "Denying should tell the site no. \(app.debugDescription)")

        // A page can fill the screen, and Esc gives the window back.
        app.webViews.buttons["Fill the screen"].firstMatch.click()
        XCTAssertTrue(app.webViews.staticTexts["Full screen"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        save("full-screen", screen: true)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.webViews.staticTexts["Windowed"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Opens an address with ⌘L.
    private func open(_ address: String) {
        app.typeKey("l", modifierFlags: .command)
        let field = app.windows.firstMatch.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        app.typeKey("a", modifierFlags: .command)
        app.typeText(address + "\n")
    }

    private func wait(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return condition()
    }

    private func save(_ name: String, screen: Bool = false) {
        Thread.sleep(forTimeInterval: 0.4)
        let shot = screen ? XCUIScreen.main.screenshot() : app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(data: shot.pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "thrush-e2e__app-browse-\(name)__"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
