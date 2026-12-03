#!/usr/bin/env python3
"""Capture a named test, or run the complete iPhone rendering test on a disposable simulator."""
import argparse
import contextlib
from datetime import datetime, timezone
import filecmp
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
import uuid

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
from harness import ROOT, mock_server, save
from iphone import program_colors, under_bars
import spinner
import text_blink

APP_ID = "app.thrush.e2e"
# The Darwin notification that asks the app to write the animations running in its windows.
ANIMATIONS = APP_ID + ".animations"
PIXEL_CHECKED_TESTS = {"glyphs", "shell", "editor", "prompt"}
SPINNER_TESTS = ("spinner-opening", "spinner-reconnecting")
TERMINAL_TESTS = PIXEL_CHECKED_TESTS | {"log", "vim", "styles", "colors", "links"}

# Tests that capture and check their own evidence rather than one frame.
WORKLOADS = {"cursor-spinners", *SPINNER_TESTS, "text-blink", "program-colors", "under-bars"}
TEXT_CHECKER = ROOT / ".build/e2e/visible-text"
PHONE = "iPhone Duo"


def run(*command, timeout=90, check=True):
    result = subprocess.run(command, text=True, capture_output=True, timeout=timeout, cwd=ROOT)
    if check and result.returncode:
        raise RuntimeError(f"{Path(command[0]).name} {command[1]} failed ({result.returncode}): "
                           + (result.stdout + result.stderr)[-2000:])
    return result


def sim(*args, **kwargs):
    return run("xcrun", "simctl", *args, **kwargs)


# A foldable iPhone has two built-in displays, and the app opens on the primary one.
SCREEN = "--display=primary"


# The longest one checkpoint's capture can take: 160 s of tries the host doesn't stall, then a hung screenshot,
# its log, the wait for the host, and the retried screenshot hanging with its log. The app and the live controller
# wait longer than this for a checkpoint's screenshot, so only the runner decides that a capture failed.
SHOT_LIMIT, LOG_LIMIT = 75, 60
CHECKPOINT_LIMIT = 160 + 2 * (SHOT_LIMIT + LOG_LIMIT) + harness.HOST_LIMIT + 5


class Hung(subprocess.TimeoutExpired):
    """A screenshot that hung and isn't taken again."""


def screenshot(device, path, timeout=90, check=True, evidence=None, retry=True):
    """Captures the phone's primary display. simctl reads the frame from SimRenderServer, a process on the Mac,
    which a busy hosted Mac sometimes leaves hanging. A hung capture is killed and, with `retry`, taken once more
    with a fresh limit, and the time it hung doesn't count against the run's waits. A second hang fails."""
    for attempt in (1, 2):
        started, began = time.time(), time.monotonic()
        try:
            return sim("io", device, "screenshot", SCREEN, "--mask=black", str(path), timeout=timeout, check=check)
        except subprocess.TimeoutExpired as error:
            # The Mac's log shows whether simctl reached the simulator service and whether the render server answered.
            kept = (evidence or Path(path).parent) / time.strftime("screenshot-host-%H%M%S.log", time.localtime(started))
            print(f"simctl io screenshot hung for {timeout} s. Keeping the Mac's log of it in {kept.name}.",
                  file=sys.stderr, flush=True)
            keep_log(kept, "log", "show", "--debug", start=started - 5, end=time.time(), timeout=LOG_LIMIT, predicate=(
                'process IN {"simctl", "SimRenderServer", "SimMetalHost"}'
                ' OR (process BEGINSWITH "com.apple.CoreSimulator" AND NOT eventMessage CONTAINS "listener=true")'
                ' OR (process == "kernel" AND (eventMessage CONTAINS[c] "memorystatus" OR eventMessage CONTAINS[c] "jetsam"))'))
            if attempt == 2 or not retry:
                raise Hung(error.cmd, error.timeout) from error
            harness.stalled += time.monotonic() - began
            harness.retry_after_host(f"screenshot {Path(path).name} at {time.strftime('%H:%M:%S', time.gmtime(started))} UTC",
                            f"simctl io screenshot hung for {timeout:g} s; see {kept.name}")


def keep_log(path, *command, start, end, predicate, timeout=180):
    """Keep the last 2 MB of what a `log show` command finds between two moments."""
    stamp = lambda moment: time.strftime("%Y-%m-%d %H:%M:%S%z", time.localtime(moment))
    try:
        logs = run(*command, "--start", stamp(start), "--end", stamp(end), "--style", "compact", "--info",
                   "--predicate", predicate, timeout=timeout, check=False)
        path.write_text((logs.stdout + logs.stderr)[-2_000_000:])
    except subprocess.TimeoutExpired as error:
        path.write_text(f"{error}\n")


def keep_app_log(device, path):
    """Keep the app's recent log, with what the system logged about ending it when no crash report says why."""
    # The driver's HTTP polling would otherwise fill the log with network lines.
    predicate = ('(process == "ThrushE2E" AND NOT subsystem IN {"com.apple.network", "com.apple.CFNetwork", '
                 f'"com.apple.securityd"}}) OR eventMessage CONTAINS "{APP_ID}"')
    try:
        logs = sim("spawn", device, "log", "show", "--last", "3m", "--style", "compact", "--predicate", predicate,
                   timeout=20, check=False)
        path.write_text((logs.stdout + logs.stderr)[-100_000:])
    except subprocess.TimeoutExpired:
        pass


def device_state(device):
    devices = json.loads(sim("list", "devices", "--json", timeout=15).stdout)["devices"]
    return next((row["state"] for group in devices.values() for row in group if row["udid"] == device), None)


def keep_shutdown_logs(device, out, since):
    """Keep what the Mac and the phone logged in the ten minutes before a test found its phone shut down."""
    print(f"{device} shut down during the test. Keeping the Mac's and the phone's logs of its shutdown.", flush=True)
    ended = time.time()
    window = dict(start=max(since, ended - 600), end=ended)
    # CoreSimulatorService shuts a phone down for a client such as simctl or xcodebuild, and the client
    # names itself and its pid when it connects. The kernel logs any process it stops for memory, and
    # simdiskimaged and cryptexd log each runtime disk image they mount and unmount.
    keep_log(out / "simulator-host.log", "log", "show", "--debug", **window, predicate=(
        '(process BEGINSWITH "com.apple.CoreSimulator" AND NOT eventMessage CONTAINS "listener=true")'
        ' OR eventMessage CONTAINS "name=com.apple.CoreSimulator.CoreSimulatorService"'
        ' OR process IN {"simdiskimaged", "cryptexd"}'
        ' OR (process == "kernel" AND (eventMessage CONTAINS[c] "memorystatus" OR eventMessage CONTAINS[c] "jetsam"))'))
    keep_crash_reports(out, since)
    try:
        runtimes = sim("runtime", "list", "-j", timeout=60, check=False)
        (out / "simulator-runtimes.log").write_text(runtimes.stdout + runtimes.stderr)
    except subprocess.TimeoutExpired as error:
        (out / "simulator-runtimes.log").write_text(f"{error}\n")
    # launchd_sim logs whether a signal or one of the phone's own processes started the shutdown, and the
    # phone's log can only be read after the phone boots again.
    harness.wait(f"{device} to finish shutting down", lambda: device_state(device) == "Shutdown", 60)
    with (out / "simulator-reboot.log").open("w") as log:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], stdout=log, stderr=subprocess.STDOUT,
                       timeout=300, check=True)
    keep_log(out / "simulator-shutdown.log", "xcrun", "simctl", "spawn", device, "log", "show", **window,
             predicate='process == "launchd_sim" OR messageType == fault')


def simulator_host_crash(out):
    """Describes the first kept crash of SimLaunchHost, the Mac process that runs every booted phone's launchd,
    and returns it with when it crashed."""
    report = min((out / "crash-reports").glob("SimLaunchHost*.ips"), default=None)
    if report is None:
        return None, None
    text = report.read_text(errors="replace")
    try:
        crashed = datetime.strptime(json.loads(text.partition("\n")[2])["captureTime"], "%Y-%m-%d %H:%M:%S.%f %z")
    except (ValueError, KeyError):
        crashed = datetime.fromtimestamp(report.stat().st_mtime, timezone.utc)
    # SimLaunchHost crashes on this queue when a runtime's disk image is unmounted under the phones using it.
    unmounting = "DiskUnmountMonitor" in text
    return (f"The Mac's simulator host crashed{' while a runtime disk image was unmounting' if unmounting else ''}"
            f" and shut down the phone. See crash-reports/{report.name}."), crashed.timestamp()


def keep_crash_reports(out, since):
    """Keep the crash reports the Mac wrote since `since`, which include the phone's."""
    reports = out / "crash-reports"
    for folder in (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports")):
        for report in folder.glob("*.ips"):
            if report.stat().st_birthtime >= since:
                reports.mkdir(exist_ok=True)
                shutil.copy2(report, reports / report.name)


def keep_link_logs(device, out, since):
    """Keep what the phone logged about opening links and launching Safari since `since`, and any crash report."""
    # lsd and SpringBoard log each link an app asks to open, and SpringBoard logs how long it gives each
    # Safari launch and why it ended one. A full disk can also stop a launch.
    predicate = ('(process IN {"lsd", "SpringBoard"} AND eventMessage CONTAINS[c] "open")'
                 ' OR (eventMessage CONTAINS "com.apple.mobilesafari" AND category IN {"Watchdog", "Process", "job", "process"})'
                 ' OR (process == "MobileSafari" AND messageType >= error)')
    disk = shutil.disk_usage(Path.home())
    kept = f"The Mac has {disk.free / 1e9:.1f} GB free of {disk.total / 1e9:.1f} GB.\n"
    try:
        logs = sim("spawn", device, "log", "show", "--start", time.strftime("%Y-%m-%d %H:%M:%S%z", time.localtime(since)),
                   "--style", "compact", "--info", "--predicate", predicate, timeout=180, check=False)
        kept += (logs.stdout + logs.stderr)[-2_000_000:]
    except subprocess.TimeoutExpired as error:
        kept += f"{error}\n"
    (out / "links-system.log").write_text(kept)
    keep_crash_reports(out, since)


@contextlib.contextmanager
def record_screen(device, movie):
    log = movie.parent / "recording.log"
    with log.open("w") as output:
        process = subprocess.Popen(["xcrun", "simctl", "io", device, "recordVideo", SCREEN, "--codec=h264",
                                    "--mask=black", "--force", str(movie)],
                                   stdout=output, stderr=subprocess.STDOUT)
        try:
            def started():
                if process.poll() is not None:
                    raise RuntimeError("Simulator video recorder exited: " + log.read_text())
                return "Recording started" in log.read_text()
            harness.wait("the first real video frame", started, 35)
            yield
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGINT)
            try:
                process.wait(30)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
                raise RuntimeError("Simulator did not finalize the screen recording.")
            if process.returncode not in (0, -signal.SIGINT, 128 + signal.SIGINT) or not movie.exists() or not movie.stat().st_size:
                raise RuntimeError("Simulator recording failed: " + log.read_text())


def runtime():
    runtimes = json.loads(sim("list", "runtimes", "--json").stdout)["runtimes"]
    available = [r for r in runtimes if r["isAvailable"] and r["name"].startswith("iOS 27.")
                 and any(t["name"] == PHONE for t in r["supportedDeviceTypes"])]
    if not available:
        raise RuntimeError(f"An installed iOS 27 runtime supporting {PHONE} is required.")
    return max(available, key=lambda r: tuple(map(int, r["version"].split("."))))


@contextlib.contextmanager
def disposable_phone(out):
    device = booted_at = None
    try:
        chosen = runtime()
        device_type = next(t["identifier"] for t in chosen["supportedDeviceTypes"] if t["name"] == PHONE)
        name = "Thrush capture " + uuid.uuid4().hex[:8]
        print(f"Creating {name} on {chosen['name']}", flush=True)
        device = str(uuid.UUID(sim("create", name, device_type, chosen["identifier"]).stdout.strip())).upper()
        save(out / "device.json", dict(device=device, deviceType=device_type, runtime=chosen["identifier"],
                                            version=chosen["version"], build=chosen.get("buildversion")))
        # A new phone can cover any of its keyboards with the slide-to-type introduction.
        preferences = Path.home() / "Library/Developer/CoreSimulator/Devices" / device / "data/Library/Preferences"
        with (preferences / "com.apple.keyboard.preferences.plist").open("wb") as f:
            plistlib.dump(dict(DidShowContinuousPathIntroduction=True), f)
        print(f"Booting {device} and waiting for system services", flush=True)
        with (out / "boot.log").open("w") as log:
            subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], stdout=log, stderr=subprocess.STDOUT,
                           timeout=300, check=True)
        print(f"Boot finished for {device}", flush=True)
        booted_at = time.time()
        yield device
    except BaseException as failure:
        try:
            inventory = sim("list", "devices", "--json", timeout=15, check=False)
            (out / "simulator-inventory.log").write_text(inventory.stdout + inventory.stderr)
        except (OSError, subprocess.SubprocessError) as error:
            (out / "simulator-inventory.log").write_text(str(error) + "\n")
        failed_at = time.time()
        if booted_at and isinstance(failure, Exception):
            down = False
            try:
                if device_state(device) != "Booted":
                    down = True
                    keep_shutdown_logs(device, out, booted_at)
                else:
                    # The app, or the Mac process that runs the phone, can crash while the phone stays booted.
                    keep_crash_reports(out, booted_at)
            except Exception as error:
                print(f"Could not keep the simulator's shutdown logs: {error}", file=sys.stderr, flush=True)
            crash, crashed = simulator_host_crash(out)
            if crash and down:
                # The crash is the failure only if every failure came after it. A failure before it is Thrush's.
                if harness.checks:
                    harness.save_checks(hostCrash=dict(report=crash, crashedAt=crashed,
                                                       isTheFailure=min(harness.failure_times, default=failed_at) >= crashed))
                raise RuntimeError(crash) from failure
        raise
    finally:
        original_failure = sys.exc_info()[0] is not None
        if device:
            print(f"Cleaning up {device}", flush=True)
            try:
                sim("shutdown", device, timeout=45, check=False)
            except (OSError, subprocess.SubprocessError) as error:
                print(f"Simulator shutdown: {error}", file=sys.stderr, flush=True)
            try:
                sim("delete", device, timeout=45)
            except (OSError, subprocess.SubprocessError, RuntimeError) as error:
                if not original_failure:
                    raise
                print(f"Simulator deletion: {error}", file=sys.stderr, flush=True)


def has_matching_installation(device, app):
    try:
        result = sim("get_app_container", device, APP_ID, "app", timeout=30, check=False)
        if result.returncode:
            return False
        installed = Path(result.stdout.strip())
        expected = plistlib.loads((app / "Info.plist").read_bytes())
        actual = plistlib.loads((installed / "Info.plist").read_bytes())
        provenance = ("CFBundleIdentifier", "CFBundleExecutable", "ThrushGitCommit", "ThrushWorktreeDirty", "ThrushToolchain")
        return (all(actual.get(key) == expected[key] for key in provenance)
                and filecmp.cmp(installed / actual["CFBundleExecutable"],
                                app / expected["CFBundleExecutable"], shallow=False))
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException, subprocess.TimeoutExpired):
        return False


def install_and_locate_app(device, app):
    # A new phone's first install waits while installd checks every system bundle in the runtime, which has taken
    # over five minutes on a hosted Mac. A second request would only wait on the same check, so the one install
    # gets a long limit, and the test's own time limit catches a hang.
    print(f"Installing on {device}", flush=True)
    try:
        try:
            sim("install", device, str(app), timeout=600)
        except RuntimeError as error:
            # A bundle at fault fails its second try too, so only a failure in the simulator passes on it.
            harness.retried("install", error)
            sim("install", device, str(app), timeout=600)
    except subprocess.TimeoutExpired:
        # The host client may time out while MobileInstallation finishes its work.
        if not has_matching_installation(device, app):
            raise
        print("Verified the installed bundle after the client timed out", flush=True)
    print(f"Locating {APP_ID} data on {device}", flush=True)
    data = Path(sim("get_app_container", device, APP_ID, "data", timeout=300).stdout.strip())
    if not data.is_absolute() or not data.is_dir():
        raise RuntimeError(f"Missing Simulator data container for {APP_ID} on {device}: {data}")
    documents = data / "Documents"
    documents.mkdir(exist_ok=True)
    return documents


class Phone:
    def __init__(self, device, endpoint, app, out, scratch):
        self.device, self.endpoint, self.app, self.out, self.scratch = device, endpoint, app, out, scratch
        self.state_path = install_and_locate_app(device, app) / "capture-state.json"

    def launch(self, test, appearance, orientation, keyboard, *, extra_arguments=()):
        if appearance is not None:
            self.set_appearance(appearance)
        # Without a test, the app opens the terminal a real server serves at the endpoint's root.
        args = ["--endpoint", self.endpoint, *(["--test", test] if test else []), "--capture-state", *extra_arguments]
        if orientation == "landscape":
            args.append("--capture-landscape")
        if keyboard == "hidden":
            args.append("--hide-keyboard")
        elif keyboard == "visible":
            args.append("--keyboard")
        result = sim("launch", "--terminate-running-process", self.device, APP_ID, *args, timeout=100)
        match = re.search(rf"^{re.escape(APP_ID)}: (\d+)$", result.stdout, re.M)
        if not match:
            raise RuntimeError("Missing simulator application PID: " + result.stdout)
        return int(match.group(1))

    def warm_keyboard(self, appearance, test="prompt"):
        # Give the first keyboard attachment its own process before recording, and wait
        # for a drawn frame. A fresh simulator can take seconds to compile Thrush's
        # shaders, and a warm-up that quits first can leave the next launch showing
        # only the canvas until they compile.
        pid = self.launch(test, appearance, "portrait", "visible")
        observed = None
        since = time.monotonic()

        def ready():
            nonlocal observed, since
            state = self.state()
            if (state.get("pid") != pid or not state.get("gpuCompleted") or state.get("keyboardHeight", 0) <= 90
                    or state.get("accessoryHeight", 0) < 44):
                observed = None
                return False
            geometry = (state["keyboardHeight"], state["accessoryHeight"], state["gridFrame"])
            if observed != geometry:
                observed, since = geometry, time.monotonic()
            return state if time.monotonic() - since >= 0.7 else False

        print("Waiting for the first native keyboard attachment", flush=True)
        try:
            state = harness.wait("the warm-up keyboard, accessory and first frame", ready, 100)
            save(self.out / "keyboard-warmup.json", state)
        finally:
            try:
                sim("terminate", self.device, APP_ID, timeout=45, check=False)
            except subprocess.TimeoutExpired as error:
                # A loaded runner's simctl can hang here after the app has done its work,
                # and the launches that follow replace a warm-up app that is still running.
                print(f"Simulator termination: {error}", file=sys.stderr, flush=True)

    def advance_server(self, action):
        harness.advance(self.endpoint, action)

    def set_appearance(self, style):
        sim("ui", self.device, "appearance", style)
        style_now = sim("ui", self.device, "appearance").stdout.strip()
        if not re.search(rf"\b{style}\s*$", style_now, re.IGNORECASE):
            raise RuntimeError(f"Requested system appearance {style}, simulator reported {style_now!r}")

    def pin_status_bar(self):
        # Pin the status bar so captures from separate runs and builds can match pixel for pixel. A full battery that
        # isn't charging draws quietly, as in Apple's own screenshots, where a charged one adds a green ring and bolt.
        for attempt in (1, 2):
            try:
                sim("status_bar", self.device, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiMode",
                    "active", "--wifiBars", "3", "--cellularMode", "active", "--cellularBars", "4", "--batteryState",
                    "discharging", "--batteryLevel", "100")
                return
            except subprocess.TimeoutExpired:
                # A starved runner can stall the client while SpringBoard applies the override.
                print(f"Status bar override timed out (attempt {attempt})", file=sys.stderr, flush=True)
                if attempt == 2:
                    raise

    def state(self):
        try:
            return json.loads(self.state_path.read_text())
        except FileNotFoundError:
            return {}

    def running_animations(self, path):
        """Asks the app for the animations still running in its windows and saves its answer to `path`. Returns
        whether the app answered within 10 s, which it can't while its main thread is busy."""
        written = self.state_path.with_name("running-animations.json")
        stamp = lambda: (written.stat().st_ino, written.stat().st_mtime_ns) if written.exists() else None
        before = stamp()
        try:
            sim("spawn", self.device, "notifyutil", "-p", ANIMATIONS, timeout=30, check=False)
        except subprocess.TimeoutExpired:
            return False
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if stamp() != before:
                shutil.copy(written, path)
                return True
            time.sleep(0.25)
        return False

    def screenshot(self, path, timeout=90, check=True, retry=True):
        screenshot(self.device, path, timeout, check, evidence=self.out, retry=retry)

    def oriented_image(self, raw, orientation):
        # simctl may return a portrait-mounted framebuffer even after UIKit rotated the
        # window scene left. Preserve that raw capture alongside its upright presentation.
        with raw.open("rb") as f:
            header = f.read(24)
        if header[:8] != b"\x89PNG\r\n\x1a\n":
            raise ValueError("simctl did not return a PNG framebuffer.")
        width, height = struct.unpack(">II", header[16:24])
        if orientation == "landscape" and width < height:
            upright = self.scratch / "landscape.png"
            run("/usr/bin/sips", "-r", "90", str(raw), "--out", str(upright))
            return upright
        return raw

    def frame(self, test, appearance, orientation, keyboard, pid, checked, previous=None, layout_only=False, spinner=None, suffix=""):
        name = f"{test}-{appearance}-{orientation}{suffix}"
        path = self.out / (name + ".png")
        last_error = "The test has not reported a GPU-completed draw."
        candidate = self.scratch / "frame.png"
        print(f"Waiting for {name}", flush=True)
        observed = None
        since = time.monotonic()

        def matches(state):
            ready = (state.get("pid") == pid and state.get("test") == test and
                     state.get("appearance") == appearance and state.get("orientation") == orientation)
            if not ready or (test in TERMINAL_TESTS and (not state.get("gpuCompleted") or not state["generation"])):
                return False
            if spinner is not None:
                if bool(state.get("cursorSpinner")) != spinner or not state.get("cursorCellFrame"):
                    return False
                if (not spinner or test != "spinner-opening") and not state.get("gpuCompleted"):
                    return False
            if keyboard == "visible":
                if test == "spinner-reconnecting" and not (state.get("keyboardLanguage") or "").lower().startswith("en"):
                    return False
                return state["keyboardHeight"] > 90 and state["accessoryHeight"] >= 44
            if keyboard == "hidden":
                return state["keyboardHeight"] < 90
            return True

        # A hung screenshot is taken once more in each checkpoint, however many times its wait tries.
        hang_retry = True

        def capture():
            nonlocal last_error, observed, since, hang_retry
            state = self.state()
            if not matches(state):
                observed = None
                last_error = f"Requested {test}, {appearance}, {orientation}, keyboard {keyboard}, PID {pid}; received {state}"
                return False
            if state != observed:
                observed, since = state, time.monotonic()
                save(self.out / (name + "-observed.json"), state)
                print(f"{name}: {state['columns']} × {state['rows']} cells, "
                      f"{state['keyboardHeight']:g} pt keyboard guide, {state['accessoryHeight']:g} pt accessory",
                      flush=True)
            if spinner is not None and time.monotonic() - since < 0.4:
                return False
            if layout_only:
                if time.monotonic() - since < 0.7:
                    return False
                save(self.out / (name + ".json"), state)
                return state
            for attempt in (1, 2):
                candidate.unlink(missing_ok=True)
                retries = len(harness.retries)
                try:
                    try:
                        self.screenshot(candidate, timeout=SHOT_LIMIT, retry=hang_retry)
                    finally:
                        hang_retry = hang_retry and len(harness.retries) == retries
                    break
                except RuntimeError as error:
                    print(f"{name} screenshot attempt {attempt}: {error}", file=sys.stderr, flush=True)
                    if attempt == 2:
                        raise
            if self.state() != state:
                last_error = "The displayed generation or layout changed during capture."
                return False
            upright = self.oriented_image(candidate, orientation)
            try:
                if keyboard == "visible":
                    harness.check_capture(upright, "keyboard", appearance, state)
                if checked:
                    print(harness.check_capture(upright, test, appearance, state if test == "editor" else None,
                                            previous), flush=True)
            except (OSError, ValueError, KeyError, TypeError, IndexError, subprocess.SubprocessError,
                    struct.error) as error:
                last_error = f"{upright}: {error}"
                return False
            if upright != candidate:
                candidate.replace(self.out / (name + "-framebuffer.png"))
            upright.replace(path)
            save(self.out / (name + ".json"), dict(state, framebufferRotationDegrees=90 if upright != candidate else 0))
            return state

        candidate.unlink(missing_ok=True)
        try:
            return harness.wait(name, capture, 100)
        except TimeoutError as error:
            if candidate.exists():
                candidate.replace(self.out / (name + "-failed.png"))
            elif not layout_only and observed is None:
                try:
                    self.screenshot(self.out / (name + "-failed.png"), timeout=15, check=False, retry=False)
                except subprocess.TimeoutExpired:
                    pass
            raise RuntimeError(f"{name}: {last_error}") from error

    def record_switch(self, name="appearance-switch"):
        return record_screen(self.device, self.out / (name + ".mov"))

    def suite(self):
        failures = harness.Failures()

        def attempt(label, action, *arguments):
            try:
                action(*arguments)
            except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
                failures[label] = str(error)
                print(f"{label}: {error}", file=sys.stderr, flush=True)
                save(self.out / "failures.json", failures)

        # The grid fits the canvas above the keyboard, so Vim's whole page shows with the keyboard up, from its
        # first row to its status row above the key row, and the editor's pixels are checked with it up and down.
        for test, appearance, orientation, keyboard in [
            ("prompt", "dark", "portrait", "visible"), ("shell", "dark", "portrait", "visible"),
            ("editor", "dark", "portrait", "hidden"), ("editor", "dark", "portrait", "visible"),
            ("editor", "dark", "landscape", "hidden"), ("prompt", "light", "portrait", "visible"),
            ("shell", "light", "portrait", "visible"), ("editor", "light", "portrait", "hidden"),
            ("editor", "light", "portrait", "visible"), ("editor", "light", "landscape", "hidden"),
        ]:
            suffix = "-keyboard" if test == "editor" and keyboard == "visible" else ""
            attempt(f"{test}-{appearance}-{orientation}{suffix}", self.capture_test, test, appearance, orientation,
                    keyboard, suffix)
        attempt("appearance-switch", self.capture_switch)
        if failures:
            raise harness.failed(failures)

    def capture_named(self, test, options):
        keyboard = options.keyboard
        if test == "editor" and keyboard == "any":
            keyboard = "hidden"
        pid = self.launch(test, options.appearance, options.orientation, keyboard)
        self.frame(test, options.appearance, options.orientation, keyboard, pid, test in PIXEL_CHECKED_TESTS,
                   layout_only=options.layout_only)

    def capture_spinners(self, options):
        checks = {}
        tests = SPINNER_TESTS if options.test not in SPINNER_TESTS else [options.test]
        for test in tests:
            keyboard = options.keyboard
            if keyboard == "any":
                keyboard = "hidden" if test == "spinner-opening" else "visible"
            if keyboard == "visible":
                self.warm_keyboard(options.appearance)
            pid = self.launch(test, options.appearance, options.orientation, keyboard)
            first_waits = test == "spinner-opening"
            def capture(waiting):
                suffix = "-waiting" if waiting else "-live"
                native = self.frame(test, options.appearance, options.orientation, keyboard, pid, False,
                                    spinner=waiting, suffix=suffix)
                image = self.out / f"{test}-{options.appearance}-{options.orientation}{suffix}.png"
                return image, native
            first = capture(first_waits)
            self.advance_server("release-opening" if first_waits else "interrupt-reconnecting")
            second = capture(not first_waits)
            (wait_image, waiting), (live_image, live) = (first, second) if first_waits else (second, first)
            row, column = (0, 0) if first_waits else (8, len("~/thrush % "))
            label = "Connecting" if first_waits else "Reconnecting"
            checks[test] = spinner.measure(wait_image, waiting, options.appearance, row, column, label)
            checks[test].update(spinner.compare(wait_image, waiting, live_image, live, options.appearance))
            save(self.out / "cursor-spinners.json", checks)
            print(f"{test}: {checks[test]}", flush=True)

    def capture_test(self, test, appearance, orientation, keyboard, suffix):
        pid = self.launch(test, appearance, orientation, keyboard)
        self.frame(test, appearance, orientation, keyboard, pid, test in PIXEL_CHECKED_TESTS, suffix=suffix)

    def capture_switch(self):
        pid = self.launch("glyphs", "dark", "portrait", "visible")
        dark = self.frame("glyphs", "dark", "portrait", "visible", pid, True)
        with self.record_switch():
            self.set_appearance("light")
            light = self.frame("glyphs", "light", "portrait", "visible", pid, True,
                               self.out / "glyphs-dark-portrait.png")
        for key in ("pid", "generation", "columns", "rows", "selection"):
            if dark[key] != light[key]:
                raise RuntimeError(f"System appearance changed {key}: {dark[key]} → {light[key]}")
        if light["rowsPrepared"] or light["glyphUploads"]:
            raise RuntimeError("Appearance change rebuilt rows or rasterized new glyphs.")


def prepare_workflow_phone(device, app, output):
    # Let the first keyboard attach to a throwaway prompt before the recorded terminal opens.
    warmup = output / "keyboard-warmup"
    warmup.mkdir()
    with mock_server(warmup) as endpoint, tempfile.TemporaryDirectory(dir=warmup) as scratch:
        phone = Phone(device, endpoint, app, warmup, Path(scratch))
        phone.warm_keyboard(None)
        return phone.state_path.parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True, help="An empty directory for captures, metadata, logs and video.")
    parser.add_argument("--test", default="", help="A terminal test to capture alone, or 'cursor-spinners' for opening and reconnecting, 'text-blink' for blinking and concealed text, 'program-colors' for colors a program sets, or 'under-bars' for the view beneath a navigation bar. Leave empty for the full rendering test.")
    parser.add_argument("--layout-only", action="store_true", help="Save a stable named-test layout without screenshot IO.")
    parser.add_argument("--appearance", choices=("dark", "light"), default="dark")
    parser.add_argument("--orientation", choices=("portrait", "landscape"), default="portrait")
    parser.add_argument("--keyboard", choices=("visible", "hidden", "any"), default="any")
    args = parser.parse_args()
    if args.test and args.test not in TERMINAL_TESTS | WORKLOADS:
        parser.error(f"Unknown test {args.test}. Choose one of {', '.join(sorted(TERMINAL_TESTS | WORKLOADS))}.")
    if args.layout_only and not args.test:
        parser.error("--layout-only requires a named test and provides native metadata only.")
    if args.test in WORKLOADS and args.layout_only:
        parser.error("The named workload produces its own evidence.")
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("The output directory must be empty.")
    harness.report_failures(out)
    app = ROOT / ".build/e2e/simulator/Thrush.app"
    harness.run_logged(["scripts/build-app.sh", "e2e", "simulator"], out / "build.log", 400)
    with (app / "Info.plist").open("rb") as f:
        info = plistlib.load(f)
    save(out / "source.json", dict(commit=info["ThrushGitCommit"], dirty=info["ThrushWorktreeDirty"],
                                        toolchain=info["ThrushToolchain"]))
    if args.test == "program-colors":
        # A booted simulator has starved a hosted runner past two minutes for this compile, so it comes first.
        TEXT_CHECKER.parent.mkdir(parents=True, exist_ok=True)
        run("xcrun", "swiftc", "Tests/E2E/visible-text.swift", "-o", TEXT_CHECKER, timeout=300)
    spin = args.test in SPINNER_TESTS or args.test == "cursor-spinners"
    with mock_server(out) as endpoint, disposable_phone(out) as device, tempfile.TemporaryDirectory(dir=out) as work:
        phone = None
        try:
            phone = Phone(device, endpoint, app, out, Path(work))
            phone.pin_status_bar()
            opens_keyboard = not args.test or args.keyboard == "visible"
            if not args.layout_only and not spin and args.test not in {"program-colors", "under-bars"} and opens_keyboard:
                phone.warm_keyboard(args.appearance if args.test else "dark")
            if args.test == "text-blink":
                text_blink.capture(phone, sim)
            elif args.test == "program-colors":
                program_colors.capture(phone, args, TEXT_CHECKER)
            elif args.test == "under-bars":
                under_bars.capture(phone, args, sim)
            elif spin:
                phone.capture_spinners(args)
            elif args.test:
                phone.capture_named(args.test, args)
            else:
                phone.suite()
        except Exception:
            if phone:
                state = phone.state()
                if state:
                    save(out / "last-native-state.json", state)
            keep_app_log(device, out / "app.log")
            raise


if __name__ == "__main__":
    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, interrupted)
    main()
