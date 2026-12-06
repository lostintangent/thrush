#!/usr/bin/env python3
"""Record real iPhone terminal interactions from the packaged app on a disposable simulator."""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
from harness import ROOT, HERE, run_logged, export_attachments
from iphone import simulator

# The appearance is a theme, which the renderer and core tests prove, so the gestures run in one.
APPEARANCES = ("dark",)
PICS = ("typing-{}", "turned-{}", "control-{}-armed", "word-{}-menu", "find-{}-navigator", "history-{}-latest")


def run_runner(plan, device, result, log):
    """Runs the UI test runner on the phone. xcodebuild sometimes can't see the booted phone it was given, before
    any test runs, and then gets one more try."""
    command = ["xcodebuild", "test-without-building", "-xctestrun", plan, "-destination",
               f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO", "-resultBundlePath", result]
    try:
        return run_logged(command, log, 720)
    except RuntimeError as error:
        if harness.DEVICE_MISSING not in log.read_text(errors="replace"):
            raise
        log.rename(log.with_name(log.stem + "-attempt-1.log"))
        shutil.rmtree(result, ignore_errors=True)
        harness.retry_after_host("xcodebuild couldn't find the booted phone", error)
        return run_logged(command, log, 720)


def run_gestures(device, plan, result, out, attempt):
    """Runs the native gestures and returns whether every gesture passed."""
    log = out / "ui-gestures.log"
    try:
        return attempt("native gestures", run_runner, plan, device, result, log)
    finally:
        harness.retried_in(log)


def collect(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "interactions.xcresult"
    run_gestures(device, plan, result, out, attempt)
    gestures = out / "ui-gestures.log"
    launches = re.findall(r"The (\w+) launch's keyboard appeared after ([\d.]+) s\.",
                          gestures.read_text(errors="replace") if gestures.is_file() else "")
    if launches:
        print("Launch keyboards appeared after " + ", ".join(f"{seconds} s ({test})" for test, seconds in launches) + ".",
              flush=True)
    if result.exists():
        attempt("gesture attachments", export_attachments, result, out, work)


def collect_links(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "links.xcresult"
    began = time.time()
    passed = run_gestures(device, plan, result, out, attempt)
    if not passed:
        # Safari opens the links outside Thrush, so keep what the phone logged about opening them.
        attempt("link logs", simulator.keep_link_logs, device, out, began)
    if result.exists():
        attempt("link attachments", export_attachments, result, out, work)


def check_images(out):
    for appearance in APPEARANCES:
        for template in PICS:
            path = out / (template.format(appearance) + ".png")
            capture = harness.Capture(path, appearance)
            if capture.count("background") < capture.width * capture.height * 0.04:
                raise ValueError(f"{path.name} has insufficient terminal background.")
            if template.startswith("word-") and capture.count("selection") < 100:
                raise ValueError(f"{path.name} lacks the Metal selection.")
            if template.startswith("find-") and capture.count("current_match") < 100:
                raise ValueError(f"{path.name} lacks the current match.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-runner-only", action="store_true", help="Compile the gesture runner without booting a simulator.")
    parser.add_argument("--links-only", action="store_true",
                        help="Long-press and open the web link Claude Code's trust prompt sends.")
    options = parser.parse_args()
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = options.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    with tempfile.TemporaryDirectory(prefix="thrush-iphone-interactions-") as scratch:
        work = Path(scratch)
        source = HERE / "UITests" / ("PhoneLinkTests.swift" if options.links_only else "PhoneInteractionTests.swift")
        plan = harness.build_test_runner(work, out, source)
        if options.build_runner_only:
            print("Compiled the native iPhone interaction runner.")
            return

        run_logged(["scripts/build-app.sh", "e2e", "simulator"], out / "app-build.log", 480)
        app = ROOT / ".build/e2e/simulator/Thrush.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        harness.save(out / "source.json", dict(commit=info["ThrushGitCommit"], dirty=info["ThrushWorktreeDirty"],
                                                       toolchain=info["ThrushToolchain"]))
        with harness.mock_server(out) as endpoint, simulator.disposable_phone(out) as device:
            phone = simulator.Phone(device, endpoint, app, out, work)
            failures = harness.Failures()
            def attempt(name, action, *args):
                print(f"Running {name}", flush=True)
                try:
                    action(*args)
                    return True
                except Exception as error:
                    failures[name] = str(error)
                    print(f"{name} failed: {error}", file=sys.stderr, flush=True)
                    return False

            # The simulator streams every log message live, and UIKit logs five render-factory
            # errors per key each time it lays out a keyboard. Turning that category off keeps
            # the gate from adding about 1,250 synchronous log sends to every keyboard turn.
            # That only saves time, so a stalled simulator that doesn't answer leaves the log on.
            try:
                simulator.sim("spawn", device, "log", "config", "--subsystem", "com.apple.UIKit",
                              "--category", "UIKBRenderingLog", "--mode", "level:off", timeout=30)
            except (RuntimeError, subprocess.TimeoutExpired) as error:
                print(f"Left UIKit's keyboard render log on: {harness.first_line(error)}", file=sys.stderr, flush=True)
            attempt("pinned status bar", phone.pin_status_bar)
            attempt("keyboard warm-up", phone.warm_keyboard, "dark", "prompt")
            if options.links_only:
                attempt("link capture", collect_links, phone, device, endpoint, plan, out, work, attempt)
            else:
                attempt("gesture capture", collect, phone, device, endpoint, plan, out, work, attempt)
                attempt("interaction screenshots", check_images, out)
            harness.save_checks(failures=failures)
            if failures:
                raise harness.failed(failures)
    if options.links_only:
        print("Verified that an iPhone link shows its menu under a long press and opens with a tap.")
    else:
        print("Captured typing, a turn, a Ctrl chord, a selection and history on the iPhone terminal.")


if __name__ == "__main__":
    main()
