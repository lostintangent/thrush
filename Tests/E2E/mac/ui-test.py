#!/usr/bin/env python3
"""Run one Mac UI test, driving this Mac's pointer and keyboard. `links` opens the links test's links in the packaged
end-to-end test app with ⌘-clicks, tooltips and menus, then finds a word in it. With --app, a test in App/Tests/UITests
drives Thrush for Mac against a server and a local page of its own. Each test runs on the Mac a person has, with
Reduce Transparency and Reduce Motion off and, with --appearance, in Dark or Light, and this Mac goes back after."""
import argparse
from contextlib import contextmanager
import http.server
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness

TESTS = {"links": harness.HERE / "UITests" / "MacLinkTests.swift"}
# Each of Thrush for Mac's, named for its file, so WorkspaceTests.swift is `workspace`.
APP_TESTS = {source.stem.removesuffix("Tests").lower(): source
             for source in sorted((harness.ROOT / "App/Tests/UITests").glob("*Tests.swift"))}
# The bundle ID of the app tests' copy of Thrush for Mac, which keeps its windows, settings and pages apart.
E2E_APP = "dev.thrush.desktop.e2e"
# The desktop GitHub's image sets, and the picture a run shows in its place.
BLACK = "/System/Library/Desktop Pictures/Solid Colors/Black.png"
PICTURE = "/System/Library/Desktop Pictures/Sonoma.heic"


def forget_e2e_app():
    """Forgets everything the app tests' copy saved, its windows, settings, favorites and sites' data, so each test starts
    as a first launch does, even after another test on the same Mac."""
    subprocess.run(["defaults", "delete", E2E_APP], capture_output=True)
    library = Path.home() / "Library"
    for folder in (f"Application Support/{E2E_APP}", f"Saved Application State/{E2E_APP}.savedState",
                   f"WebKit/{E2E_APP}", f"HTTPStorages/{E2E_APP}", f"Caches/{E2E_APP}"):
        shutil.rmtree(library / folder, ignore_errors=True)


@contextmanager
def page():
    """Serves a page headed "Thrush page" on a loopback port, for a terminal's link to open in a web tab."""
    body = b"<!doctype html><title>Thrush page</title><h1>Thrush page</h1>"

    class Page(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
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
def persons_mac(appearance):
    """Gives a test the Mac a person has, then puts this one back as it was. The hosted image turns on Reduce
    Transparency and Reduce Motion, which take the app's glass and motion away, so both go off. It also leaves the
    desktop solid black, which gives glass nothing to show, so a black desktop gets one of macOS's own pictures.
    `appearance` puts the Mac in Dark or Light, since the apps follow the system. Each prints what it reads back, and
    the desktop the picture it sets, so the log shows the Mac the test saw."""
    access = "com.apple.universalaccess"
    reductions = {key: read_default(access, key) for key in ("reduceTransparency", "reduceMotion")}
    dark = None if appearance is None else dark_mode("get dark mode")
    desktop = system_events("get picture of desktop 1")
    try:
        for key in reductions:
            subprocess.run(["defaults", "write", access, key, "-bool", "false"], check=False)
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("test", nargs="?", help="Leave it out with --build-only to compile every Mac UI test.")
    parser.add_argument("--app", action="store_true", help="Run one of Thrush for Mac's tests.")
    parser.add_argument("--output", required=True, type=Path, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-only", action="store_true", help="Compile the test without driving the app.")
    parser.add_argument("--appearance", choices=("dark", "light"), help="Put this Mac in Dark or Light for the test.")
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
        result = work / "result.xcresult"

        def run():
            try:
                with persons_mac(args.appearance):
                    harness.run_logged(["xcodebuild", "test-without-building", "-xctestrun", plan,
                                        "-destination", "platform=macOS", "-parallel-testing-enabled", "NO",
                                        "-resultBundlePath", result], out / (args.test + ".log"), 900)
            finally:
                if result.exists():
                    harness.export_attachments(result, out, work)

        if args.app:
            # A copy under its own bundle ID keeps its own windows, defaults and saved state. Without the login item,
            # and with a server of its own, it never touches the app's server or shells, or the Thrush someone uses.
            bundle = work / "Thrush.app"
            shutil.copytree(harness.mac_app(out, "app"), bundle, symlinks=True)
            shutil.rmtree(bundle / "Contents/Library/LaunchAgents", ignore_errors=True)
            subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", E2E_APP,
                            bundle / "Contents/Info.plist"], check=True)
            forget_e2e_app()
            subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", "--entitlements",
                            harness.ROOT / "App/Thrush.entitlements", bundle], check=True, capture_output=True)
            with harness.server(harness.build_server(out), work / "data", "/bin/zsh", out / "server.log") as server, \
                    page() as address:
                harness.configure(plan, THRUSH_APP=str(bundle), THRUSH_SERVER=server, THRUSH_PAGE=address)
                # The recording is how the app's motion is judged without a Mac to drive.
                harness.keep_recording(plan)
                run()
        else:
            bundle = harness.mac_app(out)
            with harness.mock_server(out) as endpoint:
                harness.configure(plan, THRUSH_E2E_APP=str(bundle), THRUSH_CAPTURE_ENDPOINT=endpoint)
                run()
    print(f"{source.stem} passed.")


if __name__ == "__main__":
    main()
