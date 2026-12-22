#!/usr/bin/env python3
"""Record real iPhone terminal interactions from the packaged app on a disposable simulator."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile
import time

# Runners in mac/, iphone/ and live/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
from iphone import simulator

# The appearance is a theme, which the renderer and core tests prove, so the gestures run in the dark one.
PICS = ("typing-dark", "turned-dark", "control-dark-armed", "word-dark-menu", "find-dark-navigator", "history-dark-latest")


def check_images(out):
    for name in PICS:
        capture = harness.Capture(out / (name + ".png"), "dark")
        if capture.count("background") < capture.width * capture.height * 0.04:
            raise ValueError(f"{name}.png has insufficient terminal background.")
        if name.startswith("word-") and capture.count("selection") < 100:
            raise ValueError(f"{name}.png lacks the Metal selection.")
        if name.startswith("find-") and capture.count("current_match") < 100:
            raise ValueError(f"{name}.png lacks the current match.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Compile the test without booting a simulator.")
    parser.add_argument("--links-only", action="store_true", help="Long-press and open the web link Claude Code's trust prompt sends.")
    options = harness.open_run(parser, minutes=35)
    out = options.output
    with tempfile.TemporaryDirectory(prefix="thrush-iphone-interactions-") as scratch:
        work = Path(scratch)
        source = harness.HERE / "UITests" / ("PhoneLinkTests.swift" if options.links_only else "PhoneInteractionTests.swift")
        plan = harness.build_test_runner(work, out, source)
        if options.build_only:
            return
        app = harness.build_app("simulator", out)
        with harness.mock_server(out) as endpoint, simulator.disposable_phone(out) as device:
            phone = simulator.Phone(device, endpoint, app, out, work)
            failures = {}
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
            # The links test hides the keyboard, so it needs only the links screen's first frame.
            attempt("warm-up", phone.warm_up, "dark", *(("links", False) if options.links_only else ()))
            harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
            result, began = work / "result.xcresult", time.time()
            passed = attempt("native gestures", harness.run_logged, [
                "xcodebuild", "test-without-building", "-xctestrun", plan, "-destination",
                f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO", "-resultBundlePath", result],
                out / "ui-gestures.log", 720)
            if options.links_only and not passed:
                # Safari opens the links outside Thrush, so keep what the phone logged about opening them.
                attempt("link logs", simulator.keep_link_logs, device, out, began)
            if result.exists():
                attempt("gesture attachments", harness.export_attachments, result, out, work)
            if not options.links_only:
                attempt("interaction screenshots", check_images, out)
            harness.save_checks(failures=failures)
            if failures:
                raise harness.failed(failures)


if __name__ == "__main__":
    main()
