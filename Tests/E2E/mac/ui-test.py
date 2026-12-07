#!/usr/bin/env python3
"""Run one Mac UI test, driving this Mac's pointer and keyboard. `links` opens the links test's links in the packaged
end-to-end test app with ⌘-clicks, tooltips and menus, then finds a word in it. With --app, a test in App/Tests/UITests
drives Thrush for Mac against a server and a local page of its own."""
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("test", nargs="?", help="Leave it out with --build-only to compile every Mac UI test.")
    parser.add_argument("--app", action="store_true", help="Run one of Thrush for Mac's tests.")
    parser.add_argument("--output", required=True, type=Path, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-only", action="store_true", help="Compile the test without driving the app.")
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
            subprocess.run(["plutil", "-replace", "CFBundleIdentifier", "-string", "dev.thrush.desktop.e2e",
                            bundle / "Contents/Info.plist"], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime", "--entitlements",
                            harness.ROOT / "App/Thrush.entitlements", bundle], check=True, capture_output=True)
            with harness.server(harness.build_server(out), work / "data", "/bin/zsh", out / "server.log") as server, \
                    page() as address:
                harness.configure(plan, THRUSH_APP=str(bundle), THRUSH_SERVER=server, THRUSH_PAGE=address)
                run()
        else:
            bundle = harness.mac_app(out)
            with harness.mock_server(out) as endpoint:
                harness.configure(plan, THRUSH_E2E_APP=str(bundle), THRUSH_CAPTURE_ENDPOINT=endpoint)
                run()
    print(f"{source.stem} passed.")


if __name__ == "__main__":
    main()
