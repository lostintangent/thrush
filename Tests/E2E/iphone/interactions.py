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
from iphone import scroll, simulator

APPEARANCES = ("dark", "light")
PICS = ("shell-{}-portrait", "control-{}-armed", "control-{}-shift", "control-{}-option", "control-{}-landscape",
        "shell-{}-landscape", "agent-{}-keyboard", "keyboard-{}-hidden", "keyboard-{}-shown", "word-{}-menu",
        "line-{}-selected", "history-{}-latest", "line-{}-last", "keyboard-{}-turned")
CLIPS = ("control", "prompt", "agent", "keyboard", "select", "history", "turn")
# The resizes each clip sends, where + and - add and remove rows and | changes the columns. With the keyboard up,
# UIKit can give the keyboard its new height just before a turn begins, and can hide it for the turn and show it again
# after, so each turn can send one resize with the same columns before its new columns and one after them.
RESIZES = dict(prompt=r"\+-", agent=r"\+--\+", keyboard=r"\+-", turn=r"([+-]?\|[+-]?){2}")
SWIPES = ("less", "vim", "history", "settings")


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


def save_shell_layouts(out, appearance, spans, frame_times):
    for orientation in ("portrait", "landscape"):
        when = frame_times[f"shell-{appearance}-{orientation}"]
        # A span ends at the first poll with a different geometry, an unqualified drawing or a different PID.
        span = next((span for span in reversed(spans) if span[0][0] <= when), None)
        if span is None or when > spans[-1][-1][0]:
            raise ValueError(f"{appearance} {orientation}: no observed layout at the XCTest checkpoint.")
        observed, state = next(sample for sample in reversed(span) if sample[0] <= when)
        if (state is None or state["appearance"] != appearance or state["orientation"] != orientation
                or span[-1][0] - span[0][0] < 0.7):
            measured = (state["pid"], state["appearance"], state["orientation"]) if state else None
            raise ValueError(f"{appearance} {orientation}: expected a stable completed layout at {when}; "
                             f"observed {measured} for {span[-1][0] - span[0][0]:.3f}s.")
        name = f"shell-{appearance}-{orientation}"
        evidence = dict(state, checkpointTime=when, observedAt=observed)
        (out / (name + "-layout.json")).write_text(json.dumps(evidence, indent=2) + "\n")
        print(f"{name}: PID {state['pid']}, {state['columns']} × {state['rows']} cells, "
              f"{state['keyboardHeight']:g} pt keyboard", flush=True)


def collect(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "interactions.xcresult"
    spans = []
    previous = None

    def observe_layout():
        nonlocal previous
        state = phone.state()
        if (state.get("test") != "shell" or not state.get("gpuCompleted") or not state.get("generation")
                or state.get("keyboardHeight", 0) <= 90 or state.get("accessoryHeight", 0) < 44):
            state = None
        geometry = None
        if state:
            geometry = tuple(state[k] for k in ("pid", "appearance", "orientation", "columns", "rows",
                                                "windowPoints", "gridFrame", "keyboardHeight", "accessoryHeight"))
        if not spans or geometry != previous:
            spans.append([])
            previous = geometry
        spans[-1].append((time.time(), state))

    video_start, _ = run_gestures(phone, device, plan, result, out, attempt, observe_layout)
    gestures = out / "ui-gestures.log"
    launches = re.findall(r"The (\w+) launch's keyboard appeared after ([\d.]+) s\.",
                          gestures.read_text(errors="replace") if gestures.is_file() else "")
    if launches:
        print("Launch keyboards appeared after " + ", ".join(f"{seconds} s ({test})" for test, seconds in launches) + ".",
              flush=True)
    names = [f"{gesture}-{appearance}" for appearance in APPEARANCES for gesture in CLIPS]
    if result.exists():
        frame_times = {}

        def export():
            frame_times.update((name, when) for name, (path, when) in export_attachments(result, out, work, names).items()
                               if path.suffix == ".png")
        attempt("gesture attachments", export)
        for appearance in APPEARANCES:
            attempt(f"{appearance} shell layouts", save_shell_layouts, out, appearance, spans, frame_times)
    export_clips(names, video_start, out, work, attempt)


def collect_swipes(phone, device, endpoint, plan, out, work, attempt):
    harness.configure(plan, THRUSH_CAPTURE_ENDPOINT=endpoint)
    result = work / "swipes.xcresult"
    previous = None

    with (out / "swipe-states.jsonl").open("w") as trace:
        def observe():
            nonlocal previous
            state = phone.state()
            if state and state != previous:
                trace.write(json.dumps(dict(state, observedAt=time.time())) + "\n")
                previous = state

        video_start, _ = run_gestures(phone, device, plan, result, out, attempt, observe)
    names = [f"{clip}-{appearance}" for appearance in APPEARANCES for clip in SWIPES]
    if result.exists():
        attachments = export_attachments(result, out, work, names)
        gestures = {name: json.loads(path.read_text()) for name, (path, _) in attachments.items()
                    if path.suffix == ".json" and name not in names}
        (out / "swipe-gestures.json").write_text(json.dumps(gestures, indent=1) + "\n")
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
        for orientation in ("portrait", "landscape"):
            if not (out / f"shell-{appearance}-{orientation}-layout.json").exists():
                raise ValueError(f"Missing settled keyboard and grid measurements for {appearance} {orientation}.")
        for template in PICS:
            path = out / (template.format(appearance) + ".png")
            capture = harness.Capture(path, appearance)
            if capture.count("background") < capture.width * capture.height * 0.04:
                raise ValueError(f"{path.name} has insufficient terminal background.")
            if template.startswith(("word-", "line-")) and capture.count("selection") < 100:
                raise ValueError(f"{path.name} lacks the Metal selection.")
            if template.endswith("-landscape") and capture.count("passed") < 16:
                raise ValueError(f"{path.name} lost the green shell checks above the prompt in landscape.")
            if template.startswith("control-"):
                check_armed(capture, path.name)
        print(harness.check_capture(out / f"shell-{appearance}-portrait.png", "shell", appearance), flush=True)


def check_keyboard_grid(out):
    """Each keyboard change sends the server one resize with the same columns, and each turn one with new columns."""
    events = [json.loads(line) for line in (out / "mock-server.log").read_text().splitlines() if line.startswith("{")]
    for name, expected in RESIZES.items():
        for appearance in APPEARANCES:
            clip = f"{name}-{appearance}"
            start, end = json.loads((out / f"{clip}-motion.json").read_text())
            grids = [event for event in events if event["event"] in ("attach", "resize") and event["time"] / 1000 < start][-1:]
            grids += [event for event in events if event["event"] == "resize" and start <= event["time"] / 1000 <= end + 0.5]
            changes = "".join("|" if new["cols"] != old["cols"] else "+" if new["rows"] > old["rows"] else "-"
                              for old, new in zip(grids, grids[1:]))
            if not grids or not re.fullmatch(expected, changes):
                sent = ", ".join(f"{event['cols']} × {event['rows']}" for event in grids)
                raise ValueError(f"{clip}: expected the resizes {expected}, the server went through {sent}.")
    print("Each keyboard change sent one resize with the same columns, and each turn one with new columns, "
          "in both appearances.", flush=True)


def check_armed(capture, name):
    """The armed modifier key and its choice above the row fill with the selection under its own ink."""
    fill, ink = capture.matches("selection"), capture.matches("selected_ink")
    bands = []
    for y in range(capture.height):
        row = capture.pixels[y * capture.width:(y + 1) * capture.width]
        xs = [x for x, value in enumerate(row) if value in fill]
        if len(xs) < 60:
            continue
        # A title's crossbars can leave a few rows of a narrow chip with little fill showing.
        if bands and y - bands[-1][1] <= 12:
            bands[-1][1:] = [y, min(bands[-1][2], xs[0]), max(bands[-1][3], xs[-1])]
        else:
            bands.append([y, y, xs[0], xs[-1]])
    # A chip is at least 24 points tall, and its title is the selection's ink.
    chips = [band for band in bands if band[1] - band[0] >= 60]
    if len(chips) != 2:
        raise ValueError(f"{name} should fill the armed key and its choice, found {len(chips)} selection chips.")
    for top, bottom, left, right in chips:
        inked = sum(capture.pixels[y * capture.width + x] in ink
                    for y in range(top, bottom + 1) for x in range(left, right + 1))
        if inked < 40:
            raise ValueError(f"{name} has a selection chip without the selection's ink at rows {top} to {bottom}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-runner-only", action="store_true", help="Compile the gesture runner without booting a simulator.")
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--swipes-only", action="store_true",
                       help="Swipe through less, vim and the shell's history on a real shell in both appearances, and check "
                            "that a program glides as far as the history and stops under a resting or catching finger.")
    scope.add_argument("--links-only", action="store_true",
                       help="Tap, long-press and open the links an rg search and Claude Code's trust prompt send, "
                            "and the web address gh prints as plain text, in both appearances.")
    options = parser.parse_args()
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = options.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    with tempfile.TemporaryDirectory(prefix="thrush-iphone-interactions-") as scratch:
        work = Path(scratch)
        source = HERE / "UITests" / ("PhoneSwipeTests.swift" if options.swipes_only else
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
        os.environ["THRUSH_CAPTURE_GRID"] = "1"
        # Swipes scroll real programs, so they run on a shell rather than the mock server.
        peer = scroll.shell(work, out) if options.swipes_only else harness.mock_server(out)
        with peer as endpoint, simulator.disposable_phone(out) as device:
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
            attempt("quiet keyboard render log", simulator.sim, "spawn", device, "log", "config", "--subsystem",
                    "com.apple.UIKit", "--category", "UIKBRenderingLog", "--mode", "level:off")
            attempt("pinned status bar", phone.pin_status_bar)
            attempt("keyboard warm-up", phone.warm_keyboard, "dark", None if options.swipes_only else "prompt")
            if options.swipes_only:
                attempt("swipe capture", collect_swipes, phone, device, endpoint, plan, out, work, attempt)
                for appearance in APPEARANCES:
                    attempt(f"{appearance} swipes", scroll.check, out, appearance)
            elif options.links_only:
                attempt("link capture", collect_links, phone, device, endpoint, plan, out, work, attempt)
            else:
                attempt("gesture capture", collect, phone, device, endpoint, plan, out, work, attempt)
                attempt("interaction screenshots", check_images, out)
                attempt("keyboard grid", check_keyboard_grid, out)
                attempt("UIKit tests", run_logged, ["scripts/test-ios.sh", device], out / "uikit-tests.log", 720)
            harness.save_checks(failures=failures)
            if failures:
                raise harness.failed(failures)
    if options.swipes_only:
        print("Verified that swipes glide through less and vim as far as through the shell's history and stop under a finger.")
    elif options.links_only:
        print("Verified that iPhone links open with a tap, show their menus and lift under a long press.")
    else:
        print("Captured the iPhone terminal, selection, controls, scrolling and landscape in both appearances, and ran the UIKit tests.")


if __name__ == "__main__":
    main()
