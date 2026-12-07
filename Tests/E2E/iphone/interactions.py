#!/usr/bin/env python3
"""Record real iPhone terminal interactions from the packaged app on a disposable simulator."""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import threading
import time

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
from harness import ROOT, HERE, run_logged, export_attachments
from iphone import simulator

# The appearance is a theme, which the renderer and core tests prove, so the gestures run in the dark one.
PICS = ("typing-dark", "turned-dark", "control-dark-armed", "word-dark-menu", "find-dark-navigator", "history-dark-latest")


def press_bar_keys(log, out):
    """Types the bar dogfood's commands and its ⌘↑ and ⌘↓ on the Mac into Simulator, once the test's first frame is in."""
    deadline = time.time() + 400
    while "thrush-e2e__bar-launched__" not in (log.read_text(errors="replace") if log.exists() else ""):
        if time.time() > deadline:
            return
        time.sleep(0.5)
    started = time.time()
    events = []

    def press(name, *lines):
        script = ['tell application id "com.apple.dt.Devices" to activate', "delay 0.3",
                  *(f'tell application "System Events" to {line}' for line in lines)]
        done = subprocess.run(["osascript", *(part for line in script for part in ("-e", line))],
                              capture_output=True, text=True, timeout=60)
        events.append(dict(name=name, time=time.time(), status=done.returncode, error=done.stderr.strip()))

    for command in ["clear", "seq 1 6", "ls /nonexistent", "seq 101 140", "seq 201 240", "seq 301 340"]:
        press(command, f'keystroke "{command}"', "key code 36")
        time.sleep(1)
    time.sleep(2)
    for name, code in [("up1", 126), ("up2", 126), ("down1", 125), ("down2", 125), ("down3", 125)]:
        press(name, f"key code {code} using command down")
        time.sleep(2.5)
    # The test turns the phone 40 s into its recording, which began as the runner saw its first frame.
    time.sleep(max(0, started + 44 - time.time()))
    for name, code in [("landscape up1", 126), ("landscape down1", 125)]:
        press(name, f"key code {code} using command down")
        time.sleep(2.5)
    harness.save(out / "keys.json", events)


def run_runner(plan, device, result, log):
    """Runs the UI test runner on the phone."""
    run_logged(["xcodebuild", "test-without-building", "-xctestrun", plan, "-destination",
                f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO", "-resultBundlePath", result],
               log, 720)


def run_gestures(device, plan, result, out, attempt):
    """Runs the native gestures and returns whether every gesture passed."""
    return attempt("native gestures", run_runner, plan, device, result, out / "ui-gestures.log")


def collect(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "interactions.xcresult"
    run_gestures(device, plan, result, out, attempt)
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
    parser.add_argument("--output", type=Path, required=True, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-runner-only", action="store_true", help="Compile the gesture runner without booting a simulator.")
    parser.add_argument("--links-only", action="store_true",
                        help="Long-press and open the web link Claude Code's trust prompt sends.")
    parser.add_argument("--bar", action="store_true", help="Dogfood the command bar over a real zsh.")
    options = parser.parse_args()
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = options.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    with tempfile.TemporaryDirectory(prefix="thrush-iphone-interactions-") as scratch:
        work = Path(scratch)
        source = HERE / "UITests" / ("PhoneBarTests.swift" if options.bar else
                                     "PhoneLinkTests.swift" if options.links_only else "PhoneInteractionTests.swift")
        plan = harness.build_test_runner(work, out, source)
        if options.build_runner_only:
            print("Compiled the native iPhone interaction runner.")
            return

        run_logged(["scripts/build-app.sh", "e2e", "simulator"], out / "app-build.log", 480)
        app = ROOT / ".build/e2e/simulator/Thrush.app"
        info = plistlib.loads((app / "Info.plist").read_bytes())
        harness.save(out / "source.json", dict(commit=info["ThrushGitCommit"], dirty=info["ThrushWorktreeDirty"],
                                                       toolchain=info["ThrushToolchain"]))
        if options.bar:
            with harness.server(harness.build_server(out), work / "data", "/bin/zsh", out / "server.log") as server, \
                    simulator.disposable_phone(out) as device:
                simulator.install_and_locate_app(device, app)
                harness.configure(plan, THRUSH_SERVER=server)
                result = work / "bar.xcresult"
                # Xcode's device window takes the Mac's keys as the phone's hardware keyboard.
                subprocess.run(["defaults", "write", "com.apple.iphonesimulator", "ConnectHardwareKeyboard", "-bool", "true"])
                devices = Path(os.environ["DEVELOPER_DIR"]).parent / "Applications/DeviceHub.app"
                subprocess.run(["open", "-a", devices], check=True)
                log = out / "ui-bar.log"
                keys = threading.Thread(target=press_bar_keys, args=(log, out), daemon=True)
                keys.start()
                try:
                    run_runner(plan, device, result, log)
                finally:
                    if result.exists():
                        frames = export_attachments(result, out, work)
                        harness.save(out / "frames.json", {name: time for name, (_, time) in frames.items()})
            return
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
