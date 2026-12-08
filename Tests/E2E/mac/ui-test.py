#!/usr/bin/env python3
"""Run one Mac UI test, driving this Mac's pointer and keyboard. `links` opens the links test's links in the packaged
end-to-end test app with ⌘-clicks, tooltips and menus, then finds a word in it. Each test runs on the Mac a person has,
with Reduce Transparency and Reduce Motion off, or Reduce Transparency on with --reduce-transparency, and with
--appearance in Dark or Light, and this Mac goes back after."""
import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import sys
import tempfile

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness

TESTS = {"links": harness.HERE / "UITests" / "MacLinkTests.swift"}
# The desktop GitHub's image sets, and the picture a run shows in its place.
BLACK = "/System/Library/Desktop Pictures/Solid Colors/Black.png"
PICTURE = "/System/Library/Desktop Pictures/Sonoma.heic"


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("test", nargs="?", help="Leave it out with --build-only to compile every Mac UI test.")
    parser.add_argument("--output", required=True, type=Path, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-only", action="store_true", help="Compile the test without driving the app.")
    parser.add_argument("--appearance", choices=("dark", "light"), help="Put this Mac in Dark or Light for the test.")
    parser.add_argument("--reduce-transparency", action="store_true",
                        help="Keep Reduce Transparency on for the test, as some people do.")
    args = parser.parse_args()
    if args.test not in TESTS and not (args.test is None and args.build_only):
        parser.error(f"Choose one of {', '.join(TESTS)}.")
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    if args.test is None:
        # CI compiles every Mac UI test on each push, since only a dispatched run drives one.
        for source in TESTS.values():
            with tempfile.TemporaryDirectory(prefix="thrush-mac-ui-test-") as directory:
                (out / source.stem).mkdir()
                harness.build_test_runner(Path(directory), out / source.stem, source, mac=True)
        return
    with tempfile.TemporaryDirectory(prefix="thrush-mac-ui-test-") as directory:
        work = Path(directory)
        source = TESTS[args.test]
        plan = harness.build_test_runner(work, out, source, mac=True)
        if args.build_only:
            return
        result = work / "result.xcresult"
        bundle = harness.mac_app(out)
        with harness.mock_server(out) as endpoint:
            harness.configure(plan, THRUSH_E2E_APP=str(bundle), THRUSH_CAPTURE_ENDPOINT=endpoint)
            try:
                with persons_mac(args.appearance, args.reduce_transparency):
                    harness.run_logged(["xcodebuild", "test-without-building", "-xctestrun", plan,
                                        "-destination", "platform=macOS", "-parallel-testing-enabled", "NO",
                                        "-resultBundlePath", result], out / (args.test + ".log"), 900)
            finally:
                if result.exists():
                    harness.export_attachments(result, out, work)
    print(f"{source.stem} passed.")


if __name__ == "__main__":
    main()
