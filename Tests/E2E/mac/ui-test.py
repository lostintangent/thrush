#!/usr/bin/env python3
"""Run one Mac UI test, driving this Mac's pointer and keyboard. `links` opens the links test's links in the packaged
end-to-end test app with ⌘-clicks, tooltips and menus, then finds a word in it. With --app, a test in App/Tests/UITests
drives Thrush for Mac against a server and a local page of its own. Each test runs on the Mac a person has, with
Reduce Transparency and Reduce Motion off, or Reduce Transparency on with --reduce-transparency, and with --appearance in
Dark or Light, and this Mac goes back after."""
import argparse
from contextlib import ExitStack, contextmanager, nullcontext
import functools
import http.server
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness

TESTS = {"links": harness.HERE / "UITests" / "MacLinkTests.swift"}
# Each of Thrush for Mac's, named for its file, so WorkspaceTests.swift is `workspace`.
APP_TESTS = {source.stem.removesuffix("Tests").lower(): source
             for source in sorted((harness.ROOT / "App/Tests/UITests").glob("*Tests.swift"))}
# The bundle ID of the app tests' copy of Thrush for Mac, which keeps its windows, settings and pages apart.
E2E_APP = "dev.thrush.desktop.e2e"
ENTITLEMENTS = harness.ROOT / "App/Thrush.entitlements"
# The desktop GitHub's image sets, and the picture a run shows in its place.
BLACK = "/System/Library/Desktop Pictures/Solid Colors/Black.png"
PICTURE = "/System/Library/Desktop Pictures/Sonoma.heic"


def forget_e2e_app():
    """Forgets everything the app tests' copy saved, its windows, settings, favorites and sites' data, so each test starts
    as a first launch does, even after another test on the same Mac."""
    subprocess.run(["defaults", "delete", E2E_APP], capture_output=True)
    library = Path.home() / "Library"
    # A test that ran the app's own server leaves it running, so it ends with what it holds.
    try:
        process = json.loads((library / f"Application Support/{E2E_APP}/Server.json").read_text())["process"]
        arguments = subprocess.run(["ps", "-o", "args=", "-p", str(process)], capture_output=True, text=True).stdout
        if process > 0 and arguments.strip().endswith(" --server"):
            os.kill(process, signal.SIGTERM)
    except (OSError, ValueError, KeyError):
        pass
    for folder in (f"Application Support/{E2E_APP}", f"Saved Application State/{E2E_APP}.savedState",
                   f"WebKit/{E2E_APP}", f"HTTPStorages/{E2E_APP}", f"Caches/{E2E_APP}"):
        shutil.rmtree(library / folder, ignore_errors=True)


@contextmanager
def throwaway_identity(work):
    """Makes a code signing identity for this run alone, in a keychain of its own, and yields codesign's arguments for
    it. An app signed ad hoc requires its own hash, which no update could match, so the update test signs both
    versions with this."""
    keychain, name, password = work / "e2e.keychain-db", "Thrush E2E", "thrush"
    openssl = ["/usr/bin/openssl"]
    subprocess.run([*openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", f"/CN={name}",
                    "-addext", "keyUsage=critical,digitalSignature", "-addext", "extendedKeyUsage=critical,codeSigning",
                    "-keyout", work / "e2e.key", "-out", work / "e2e.pem"], check=True, capture_output=True)
    subprocess.run([*openssl, "pkcs12", "-export", "-inkey", work / "e2e.key", "-in", work / "e2e.pem",
                    "-out", work / "e2e.p12", "-passout", f"pass:{password}"], check=True, capture_output=True)
    for command in (["create-keychain", "-p", password, keychain], ["unlock-keychain", "-p", password, keychain],
                    ["import", work / "e2e.p12", "-k", keychain, "-P", password, "-T", "/usr/bin/codesign"],
                    ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, keychain]):
        subprocess.run(["security", *command], check=True, capture_output=True)
    try:
        yield ["--sign", name, "--keychain", keychain]
    finally:
        subprocess.run(["security", "delete-keychain", keychain], capture_output=True)


@contextmanager
def feed(bundle, work, signing):
    """Serves a feed whose latest release is the app tests' copy a version later, signed as the copy is, and points the
    copy at it. Yields the release's version for the test."""
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    major, minor = (info["CFBundleShortVersionString"].split(".") + ["0"])[:2]
    version = f"{major}.{int(minor) + 1}.0"
    site = work / "feed"
    newer = site / "Thrush.app"
    subprocess.run(["ditto", bundle, newer], check=True)
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        subprocess.run(["plutil", "-replace", key, "-string", version, newer / "Contents/Info.plist"], check=True)
    subprocess.run(["codesign", "--force", *signing, "--options", "runtime", "--entitlements", ENTITLEMENTS, newer],
                   check=True, capture_output=True)
    subprocess.run(["ditto", "-c", "-k", "--keepParent", newer, site / "Thrush.zip"], check=True)
    shutil.rmtree(newer)

    class Files(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

    with harness.LoopbackServer(("127.0.0.1", 0), functools.partial(Files, directory=site)) as server:
        address = f"http://127.0.0.1:{server.server_port}"
        (site / "latest.json").write_text(json.dumps({"tag_name": f"v{version}", "html_url": f"{address}/notes",
            "assets": [{"name": "Thrush.zip", "browser_download_url": f"{address}/Thrush.zip"}]}))
        subprocess.run(["defaults", "write", E2E_APP, "updates", f"{address}/latest.json"], check=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield dict(THRUSH_UPDATE=version)
        finally:
            server.shutdown()


@contextmanager
def page():
    """Serves a page headed "Thrush page" on a loopback port, for a terminal's link to open in a web tab."""
    body = b"<!doctype html><title>Thrush page</title><h1>Thrush page</h1>"
    # The design run's page sets its own background in each appearance, as the design's frame of a web tab does.
    design = b"""<!doctype html><meta name="color-scheme" content="light dark"><title>Thrush</title><style>
:root { --page: #FBFDFE; --ink: #233442; --quiet: #586D7B; --amber: #995500 }
@media (prefers-color-scheme: dark) { :root { --page: #0E1620; --ink: #E3EAF0; --quiet: #8697A4; --amber: #FD9A01 } }
html, body { background: var(--page); color: var(--ink); font: 15px -apple-system, system-ui; margin: 0 }
main { padding: 28px } h1 { font-size: 34px; letter-spacing: -0.6px; line-height: 1.1; margin: 34px 0 12px }
h1 b { color: var(--amber) } p { color: var(--quiet); max-width: 460px }
</style><main><b>Thrush</b><h1>A terminal for <b>Swift</b> apps<br>and web apps.</h1>
<p>One emulator core, written in Swift, with a Metal view for Mac and iPhone and a WebGL view for the browser.</p></main>"""

    class Page(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            sent = design if self.path.startswith("/design") else body
            self.send_header("Content-Length", str(len(sent)))
            self.end_headers()
            self.wfile.write(sent)

        def log_message(self, *args):
            pass

    with harness.LoopbackServer(("127.0.0.1", 0), Page) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield f"http://127.0.0.1:{server.server_port}/"
        finally:
            server.shutdown()


def system_events(command):
    """Gets or sets a setting of this Mac's through System Events, and returns its answer."""
    script = 'tell application "System Events" to ' + command
    result = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RuntimeError(f"System Events couldn't {command}: {result.stderr.strip()}")
    return result.stdout.strip()


def dark_mode(command):
    """Gets or sets this Mac's dark mode, which answers true or false."""
    return system_events("tell appearance preferences to " + command) == "true"


def read_default(domain, key):
    """A default as `defaults read` prints it, or None when it isn't set."""
    result = subprocess.run(["defaults", "read", domain, key], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


@contextmanager
def persons_mac(appearance, reduces_transparency=False):
    """Gives a test the Mac a person has, then puts this one back as it was. The hosted image turns on Reduce
    Transparency and Reduce Motion, which take the app's glass and motion away, so both go off, unless
    `reduces_transparency` asks for a person who keeps Reduce Transparency on. It also leaves the
    desktop solid black, which gives glass nothing to show, so a black desktop gets one of macOS's own pictures.
    `appearance` puts the Mac in Dark or Light, since the apps follow the system. Each prints what it reads back, and
    the desktop the picture it sets, so the log shows the Mac the test saw."""
    access = "com.apple.universalaccess"
    reductions = {key: read_default(access, key) for key in ("reduceTransparency", "reduceMotion")}
    dark = None if appearance is None else dark_mode("get dark mode")
    desktop = system_events("get picture of desktop 1")
    try:
        for key in reductions:
            on = reduces_transparency and key == "reduceTransparency"
            subprocess.run(["defaults", "write", access, key, "-bool", str(on).lower()], check=False)
            print(f"{key}: {read_default(access, key)}", flush=True)
        if desktop == BLACK:
            system_events(f'set picture of every desktop to "{PICTURE}"')
            # System Events goes on answering with the picture it first saw, so this names the one the run set.
            print(f"desktop: {PICTURE}", flush=True)
        if appearance is not None:
            dark_mode(f"set dark mode to {str(appearance == 'dark').lower()}")
            print(f"dark mode: {str(dark_mode('get dark mode')).lower()}", flush=True)
        yield
    finally:
        for key, was in reductions.items():
            value = ["-bool", "true" if was == "1" else "false"]
            restore = ["delete", access, key] if was is None else ["write", access, key, *value]
            subprocess.run(["defaults", *restore], check=False, capture_output=True)
        if dark is not None:
            dark_mode(f"set dark mode to {str(dark).lower()}")
        if desktop == BLACK:
            system_events(f'set picture of every desktop to "{BLACK}"')


def design_setup(shell_home):
    """Gives the design run's shells the design's prompt, projects and programs. It writes to the real home folder,
    because a tab's tint comes from a project there, so it only runs on a disposable hosted Mac."""
    home = Path.home()
    for folder in ["thrush/.git", "thrush/site", "toy-box/.git"]:
        (home / folder).mkdir(parents=True, exist_ok=True)
    # The test server gives its shells a home of their own. The design's shells live in the real one.
    (shell_home / ".zshrc").write_text(
        f"export HOME='{home}'\nPROMPT='%F{{cyan}}%~%f %F{{8}}%#%f '\n[[ $PWD == */data/work ]] && cd ~/thrush\n")
    (home / ".vimrc").write_text("set number\nset laststatus=2\nset ruler\nset noswapfile\nsyntax on\n")
    e = "\\033["
    build = "#!/bin/sh\nprintf 'Building for debug\\n\\n'\n"
    compiles = ["Terminal.swift", "Screen.swift", "Input.swift", "TerminalView.swift", "GlyphAtlas.swift", "ShaderPipeline.swift"]
    for index, name in enumerate(compiles, 1):
        build += f"printf '{e}90m%03d{e}0m  {e}32mcompile{e}0m   {name}\\n' {index}\n"
    build += f"printf '{e}90m007{e}0m  {e}35mlink{e}0m      Thrush\\n\\n'\n"
    for index, check in enumerate(["prompt and reply", "cursor keys", "wide text", "soft wraps", "selection and copy"], 8):
        build += f"printf '{e}90m%03d{e}0m  {e}32mcheck{e}0m     {check}\\n' {index}\n"
    build += f"printf '{e}32mBuild complete.{e}0m\\n\\n'\n"
    build += (f"printf '{e}31m M{e}0m Sources/Thrush/View/TerminalView.swift\\n{e}31m M{e}0m docs/app/design.md\\n"
              f"{e}31m??{e}0m docs/app/window-dark.png\\n'\n")
    serve = f"#!/bin/sh\nprintf '\\n{e}90m> site@0.1.0 dev\\n> vite{e}0m\\n\\n'\n"
    serve += f"printf '  {e}1;32mVITE{e}0;32m v7.2.4{e}0m  {e}90mready in {e}0;1m212 ms{e}0m\\n\\n'\n"
    serve += f"printf '  {e}32m➜{e}0m  {e}1mLocal:{e}0m   {e}36mhttp://localhost:5173/{e}0m\\n'\n"
    serve += f"printf '  {e}32m➜{e}0m  {e}90mNetwork: use {e}0;1m--host{e}0;90m to expose{e}0m\\n\\n'\n"
    serve += f"printf '{e}90m12:41:07 {e}1;36m[vite] {e}0;32mhmr update {e}90m/src/App.tsx{e}0m\\n'\n"
    serve += f"printf '{e}90m12:41:32 {e}1;36m[vite] {e}0;32mhmr update {e}90m/src/Hero.tsx{e}0m\\n'\nsleep 900\n"
    prompt = """// Format the current shell prompt.
struct Prompt {
    let path: String
    let isRoot: Bool
    let width = 24

    var text: String {
        let cwd = path.suffix(width)
        let mark = isRoot ? "#" : "$"
        return "\\(cwd) \\(mark) "
    }
}
"""
    for path, text in [("thrush/build.sh", build), ("thrush/site/serve.sh", serve), ("thrush/Prompt.swift", prompt)]:
        (home / path).write_text(text)
        (home / path).chmod(0o755)


def design_look(dark, reduced):
    """Sets the hosted Mac's appearance, Reduce Motion and Reduce Transparency, and forgets what the app saved, so
    each pass starts as a first launch. A hosted Mac comes with both reduced, which isn't what a person has."""
    subprocess.run(["osascript", "-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to "
                    + ("true" if dark else "false")], check=False, capture_output=True, timeout=30)
    if dark:
        subprocess.run(["defaults", "write", "-g", "AppleInterfaceStyle", "Dark"], check=True)
    else:
        subprocess.run(["defaults", "delete", "-g", "AppleInterfaceStyle"], check=False, capture_output=True)
    for key in ["reduceMotion", "reduceTransparency"]:
        before = subprocess.run(["defaults", "read", "com.apple.universalaccess", key], capture_output=True, text=True)
        wrote = subprocess.run(["defaults", "write", "com.apple.universalaccess", key, "-bool", "true" if reduced else "false"],
                               capture_output=True, text=True)
        after = subprocess.run(["defaults", "read", "com.apple.universalaccess", key], capture_output=True, text=True)
        print(f"design: {key} was {before.stdout.strip() or before.stderr.strip()}, "
              f"is {after.stdout.strip() or after.stderr.strip()} {wrote.stderr.strip()}", flush=True)
    forget_e2e_app()
    time.sleep(3)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("test", nargs="?", help="Leave it out with --build-only to compile every Mac UI test.")
    parser.add_argument("--app", action="store_true", help="Run one of Thrush for Mac's tests.")
    parser.add_argument("--output", required=True, type=Path, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-only", action="store_true", help="Compile the test without driving the app.")
    parser.add_argument("--appearance", choices=("dark", "light"), help="Put this Mac in Dark or Light for the test.")
    parser.add_argument("--reduce-transparency", action="store_true",
                        help="Keep Reduce Transparency on for the test, as some people do.")
    args = parser.parse_args()
    tests = APP_TESTS if args.app else TESTS
    if args.test not in tests and not (args.test is None and args.build_only):
        parser.error(f"Choose one of {', '.join(tests)}.")
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    if args.test is None:
        # CI compiles every Mac UI test on each push, since only a dispatched run drives one.
        for source in [*TESTS.values(), *APP_TESTS.values()]:
            with tempfile.TemporaryDirectory(prefix="thrush-mac-ui-test-") as directory:
                (out / source.stem).mkdir()
                harness.build_test_runner(Path(directory), out / source.stem, source, mac=True)
        return
    with tempfile.TemporaryDirectory(prefix="thrush-mac-ui-test-") as directory:
        work = Path(directory)
        source = tests[args.test]
        plan = harness.build_test_runner(work, out, source, mac=True)
        if args.build_only:
            return
        def run(only=None, name=args.test, mac=None):
            result = work / (name + ".xcresult")
            try:
                with mac or persons_mac(args.appearance, args.reduce_transparency):
                    harness.run_logged(["xcodebuild", "test-without-building", "-xctestrun", plan,
                                        "-destination", "platform=macOS", "-parallel-testing-enabled", "NO",
                                        "-resultBundlePath", result, *(["-only-testing:" + only] if only else [])],
                                       out / (name + ".log"), 900)
            finally:
                if result.exists():
                    harness.export_attachments(result, out, work)
                    shutil.rmtree(work / "attachments", ignore_errors=True)

        if args.app:
            # A copy under its own bundle ID keeps its own windows, defaults and saved state. Without the login item,
            # and with a server of its own, it never touches the app's server or shells, or the Thrush someone uses.
            bundle = work / "Thrush.app"
            shutil.copytree(harness.mac_app(out, "app"), bundle, symlinks=True)
            shutil.rmtree(bundle / "Contents/Library/LaunchAgents", ignore_errors=True)
            subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", E2E_APP,
                            bundle / "Contents/Info.plist"], check=True)
            forget_e2e_app()
            updates = args.test == "update"
            with ExitStack() as stack:
                signing = stack.enter_context(throwaway_identity(work)) if updates else ["--sign", "-"]
                subprocess.run(["codesign", "--force", *signing, "--options", "runtime", "--entitlements",
                                ENTITLEMENTS, bundle], check=True, capture_output=True)
                executable = harness.build_server(out)
                address = stack.enter_context(page())
                update = stack.enter_context(feed(bundle, work, signing)) if updates else {}
                harness.configure(plan, THRUSH_APP=str(bundle), THRUSH_PAGE=address,
                                  THRUSH_HOSTED=os.environ.get("GITHUB_ACTIONS", ""), **update)
                # The recording is how the app's motion is judged without a Mac to drive.
                harness.keep_recording(plan)
                if args.test == "design" and os.environ.get("GITHUB_ACTIONS") == "true":
                    # Each pass sets the Mac's look itself, in both appearances and again with both reductions on. Its
                    # shells outlive the app, so each pass has a server of its own and none runs out of shells.
                    for look in ["Dark", "Light", "DarkReduced", "LightReduced"]:
                        data = work / look.lower() / "data"
                        data.parent.mkdir()
                        with harness.server(executable, data, "/bin/zsh", out / f"server-{look.lower()}.log") as server:
                            design_setup(data / "home")
                            harness.configure(plan, THRUSH_SERVER=server)
                            design_look(look.startswith("Dark"), look.endswith("Reduced"))
                            run("DesignTests/DesignTests/test" + look, "design-" + look.lower(), nullcontext())
                else:
                    server = stack.enter_context(harness.server(executable, work / "data", "/bin/zsh", out / "server.log"))
                    harness.configure(plan, THRUSH_SERVER=server)
                    run()
        else:
            bundle = harness.mac_app(out)
            with harness.mock_server(out) as endpoint:
                harness.configure(plan, THRUSH_E2E_APP=str(bundle), THRUSH_CAPTURE_ENDPOINT=endpoint)
                run()
    print(f"{source.stem} passed.")


if __name__ == "__main__":
    main()
