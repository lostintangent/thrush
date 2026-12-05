#!/usr/bin/env python3
"""Record real iPhone terminal interactions from the packaged app on a disposable simulator."""
import argparse
import contextlib
from datetime import datetime, timedelta, timezone
import json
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
CLIPS = ("turn", "control", "select", "find", "history")


def export_clip(name, video_start, out, work):
    interval = out / (name + "-motion.json")
    if not interval.exists():
        raise ValueError(f"Missing gesture interval {interval.name}.")
    if video_start is None:
        raise RuntimeError("Screen recording unavailable. See recording-error.log.")
    start, end = json.loads(interval.read_text())
    if not 0 < end - start <= 60 or start < video_start - 1:
        raise ValueError(f"Invalid capture interval for {name}: {start}, {end}")
    clip = work / (name + ".mp4")
    # A clip only cuts the recording, which stays in the output whenever a clip is missing.
    # So a host media tool that fails to cut one is logged rather than failing the test.
    try:
        run_logged(["/usr/bin/avconvert", "--source", out / "appearance-switch.mov", "--output", clip,
                    "--preset", "PresetHighestQuality", "--start", str(max(0, start - video_start - 0.25)),
                    "--duration", str(end - start + 0.5)], out / (name + "-export.log"), 90)
        if not clip.stat().st_size:
            raise RuntimeError(f"avconvert wrote an empty {clip.name}.")
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Kept appearance-switch.mov for {clip.name}: {error}", file=sys.stderr, flush=True)
        return
    shutil.move(clip, out / clip.name)


def export_clips(names, video_start, out, work, attempt):
    for name in names:
        attempt(name + ".mp4", export_clip, name, video_start, out, work)
    if all((out / (name + ".mp4")).is_file() for name in names):
        (out / "appearance-switch.mov").unlink()


def run_runner(plan, device, result, log, observe):
    """Runs the UI test runner on the phone. xcodebuild sometimes can't see the booted phone it was given, before
    any test runs, and then gets one more try."""
    command = ["xcodebuild", "test-without-building", "-xctestrun", plan, "-destination",
               f"platform=iOS Simulator,id={device}", "-parallel-testing-enabled", "NO", "-resultBundlePath", result]
    try:
        return run_logged(command, log, 720, observe)
    except RuntimeError as error:
        if harness.DEVICE_MISSING not in log.read_text(errors="replace"):
            raise
        log.rename(log.with_name(log.stem + "-attempt-1.log"))
        shutil.rmtree(result, ignore_errors=True)
        harness.retry_after_host("xcodebuild couldn't find the booted phone", error)
        return run_logged(command, log, 720, observe)


def run_gestures(phone, device, plan, result, out, attempt, observe):
    """Runs the native gestures while the simulator records its screen, and returns when the recording began
    and whether every gesture passed."""
    # The runner timestamps just the gestures in the foreground app. Trim setup, launches
    # and XCTest's transitions out of the simulator's recording before handing it to design.
    # A simulator with no recording surface can still run UIKit gestures and return
    # XCTest screenshots. Collect those even when its video encoder is unavailable.
    recording = contextlib.ExitStack()
    video_start = None
    log = out / "ui-gestures.log"
    stuck = StuckWaits(phone, log, out, observe)
    try:
        try:
            recording.enter_context(phone.record_switch())
            video_start = time.time()
        except (RuntimeError, TimeoutError, subprocess.SubprocessError) as error:
            (out / "recording-error.log").write_text(str(error) + "\n")
        passed = attempt("native gestures", run_runner, plan, device, result, log, stuck)
    finally:
        stuck.settle()
        harness.retried_in(log)
        attempt("finalize gesture recording", recording.close)
    return video_start, passed


# XCTest waits up to a minute before and after each action for the app's animations to finish. The app's own
# animations end within a few seconds, so a wait this long is stuck.
STUCK_WAIT = 20
WAIT = re.compile(r"^\s*t =\s+[\d.]+s( +)Wait for " + re.escape(simulator.APP_ID) + " to idle$")
STEP = re.compile(r"^\s*t =\s+[\d.]+s( +)(.*)$")
GAVE_UP = "App animations complete notification not received"


class StuckWaits:
    """Watches a UI test runner's log as it runs. Once XCTest has waited STUCK_WAIT seconds for the app to idle, it
    asks the app which animations are still running and keeps the answer, once per wait. When XCTest then gives up
    on that wait, checks.json and the job summary name the action it held up and the animations that ran longest."""

    def __init__(self, phone, log, out, observe=None, clock=time.monotonic):
        self.phone, self.log, self.out, self.observe, self.clock = phone, log, out, observe, clock
        self.size, self.changed, self.read = -1, clock(), -1
        self.asked = None
        self.named = []

    def __call__(self):
        if self.observe:
            self.observe()
        try:
            size = self.log.stat().st_size
        except FileNotFoundError:
            return
        if size != self.size:
            self.size, self.changed = size, self.clock()
            self.settle()
        elif self.read != size and self.clock() - self.changed >= STUCK_WAIT:
            self.read = size
            self.ask()

    def lines(self, start):
        """The whole lines the log has from `start` on."""
        with self.log.open("rb") as log:
            log.seek(start)
            return log.read().decode(errors="replace").split("\n")[:-1]

    def ask(self):
        lines = [line for line in self.lines(max(0, self.size - 16384)) if line.strip()]
        wait = WAIT.match(lines[-1]) if lines else None
        if not wait:
            return
        # The action the wait holds up is the nearest step above it in XCTest's outline.
        steps = (STEP.match(line) for line in reversed(lines[:-1]))
        action = next((step[2] for step in steps if step and len(step[1]) < len(wait[1])), "an action")
        began = datetime.now(timezone.utc) - timedelta(seconds=self.clock() - self.changed)
        dump = self.out / f"running-animations-{began:%H%M%S}.json"
        answered = self.phone.running_animations(dump)
        print(f"XCTest has waited {STUCK_WAIT} s for the app to idle in {action}. "
              + (f"Saved its running animations to {dump.name}." if answered else "The app didn't answer."), flush=True)
        self.asked = dict(size=self.size, began=began, action=action, dump=dump if answered else None)

    def settle(self):
        """Once XCTest logs its next step after a wait the app was asked about, names the wait if XCTest gave up."""
        if not self.asked:
            return
        if self.size < self.asked["size"]:
            self.asked = None
            return
        step = next((line for line in self.lines(self.asked["size"]) if STEP.match(line)), None)
        if step is None:
            return
        asked, self.asked = self.asked, None
        if GAVE_UP not in step:
            return
        if asked["dump"]:
            def longest(animations):
                return ", ".join(f"{animation['views'].split(' > ')[-1] or animation['layer']} "
                                 f"{animation.get('keyPath') or animation['key']} for {float(animation['age']):.0f} s"
                                 for animation in animations[:3])
            # XCTest counts only the animations UIKit starts. With none of those in the app's windows, the one it
            # waits on is on a layer outside them, and the others say what was on screen.
            animations = json.loads(asked["dump"].read_text())["animations"]
            uikit = [animation for animation in animations if animation["uikit"]]
            if uikit:
                seen = "UIKit's longest running animations were " + longest(uikit)
            elif animations:
                seen = ("no animation UIKit started was in the app's windows, and the longest running others were "
                        + longest(animations))
            else:
                seen = "the app's windows had no animations running"
            seen += f"; see {asked['dump'].name}"
        else:
            seen = "the app didn't answer, so its main thread was busy"
        self.named.append(f"{asked['began']:%H:%M:%S} UTC, {asked['action']}: {seen}")
        print(f"XCTest gave up waiting for the app's animations at {self.named[-1]}", flush=True)
        harness.save_checks(stuckAnimations=self.named)


def collect(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "interactions.xcresult"
    video_start, _ = run_gestures(phone, device, plan, result, out, attempt, None)
    gestures = out / "ui-gestures.log"
    launches = re.findall(r"The (\w+) launch's keyboard appeared after ([\d.]+) s\.",
                          gestures.read_text(errors="replace") if gestures.is_file() else "")
    if launches:
        print("Launch keyboards appeared after " + ", ".join(f"{seconds} s ({test})" for test, seconds in launches) + ".",
              flush=True)
    names = [f"{gesture}-{appearance}" for appearance in APPEARANCES for gesture in CLIPS]
    if result.exists():
        attempt("gesture attachments", export_attachments, result, out, work, names)
    export_clips(names, video_start, out, work, attempt)


def collect_links(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "links.xcresult"
    began = time.time()
    video_start, passed = run_gestures(phone, device, plan, result, out, attempt, None)
    if not passed:
        # Safari opens the links outside Thrush, so keep what the phone logged about opening them.
        attempt("link logs", simulator.keep_link_logs, device, out, began)
    names = [f"links-{appearance}" for appearance in APPEARANCES]
    if result.exists():
        attempt("link attachments", export_attachments, result, out, work, names)
    export_clips(names, video_start, out, work, attempt)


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
