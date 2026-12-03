#!/usr/bin/env python3
"""Checks the end-to-end runners' retries for a stalled or crashed host with stubs, so no simulator is needed. These
paths almost never run on a hosted Mac, and each one must still fail a Thrush failure the first time. It also checks
the evidence the runners keep when XCTest waits on the app: its running animations and XCTest's spindump."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import harness
from iphone import interactions, simulator
import text_blink

PNG = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR" + struct.pack(">II", 400, 800)


def load_launch():
    spec = importlib.util.spec_from_file_location("launch", HERE / "launch.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Subprocess:
    """The subprocess module with some of its functions replaced, for one module that uses it."""

    def __init__(self, **replaced):
        self.__dict__.update(replaced)

    def __getattr__(self, name):
        return getattr(subprocess, name)


class Run(unittest.TestCase):
    """A fresh run: its own folder for evidence, no retries yet and a host that answers at once."""

    def setUp(self):
        self.out = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.out, ignore_errors=True)
        harness.retries.clear()
        harness.failure_times.clear()
        harness.stalled = 0.0
        hook = sys.excepthook
        harness.report_failures(self.out)
        self.addCleanup(setattr, sys, "excepthook", hook)
        self.addCleanup(setattr, harness, "checks", None)
        self.probes = []
        self.patch(harness, "subprocess", Subprocess(run=self.probe))

    def patch(self, target, name, value):
        patcher = mock.patch.object(target, name, value)
        patcher.start()
        self.addCleanup(patcher.stop)

    def probe(self, command, **kwargs):
        """The host's answer to `simctl list devices`, taken from self.host: ok, error or silent."""
        self.probes.append(command)
        answer = getattr(self, "host", ["ok"])
        mode = answer[min(len(self.probes), len(answer)) - 1]
        if mode == "silent":
            raise subprocess.TimeoutExpired(command, kwargs.get("timeout"))
        return subprocess.CompletedProcess(command, 0 if mode == "ok" else 1)

    def screenshots(self, *steps):
        """Stubs simctl's screenshots: each one hangs, fails or writes a PNG, in the order given."""
        plan, taken = list(steps), []

        def sim(*args, timeout=90, check=True):
            taken.append(args)
            step = plan.pop(0)
            if step == "hang":
                raise subprocess.TimeoutExpired(["xcrun", "simctl", *args], timeout)
            if step == "fail":
                raise RuntimeError("simctl io failed (149)")
            Path(args[-1]).write_bytes(PNG)
        self.patch(simulator, "sim", sim)
        self.patch(simulator, "keep_log", lambda path, *args, **kwargs: path.write_text("log\n"))
        return taken


class HostWait(Run):
    def test_an_answer_after_errors_counts_as_the_host_answering(self):
        self.host = ["error", "error", "ok"]
        with mock.patch.object(harness.time, "sleep"):
            harness.await_host(limit=60)
        self.assertEqual(len(self.probes), 3)

    def test_a_host_that_never_answers_fails_instead_of_retrying(self):
        self.host = ["error"]
        with mock.patch.object(harness.time, "sleep"), self.assertRaises(harness.HostSilent):
            harness.await_host(limit=0)

    def test_the_wait_is_left_out_of_the_runs_waits(self):
        harness.stalled = 5.0
        self.assertLessEqual(harness.clock(), time.monotonic() - 5.0)


class Screenshot(Run):
    def test_a_hang_is_taken_once_more_and_named(self):
        taken = self.screenshots("hang", "ok")
        simulator.screenshot("D", self.out / "a.png", timeout=75, evidence=self.out)
        self.assertEqual(len(taken), 2)
        self.assertEqual(len(harness.retries), 1)
        self.assertIn("the host answered after", harness.retries[0])

    def test_a_second_hang_fails(self):
        self.screenshots("hang", "hang")
        with self.assertRaises(simulator.Hung):
            simulator.screenshot("D", self.out / "a.png", timeout=75, evidence=self.out)

    def test_a_checkpoint_retries_one_hang_however_the_retry_ends(self):
        launch = load_launch()
        driver = self.out / "driver"
        driver.mkdir()
        marker = driver / "capture-003.json"
        marker.write_text(json.dumps({"eventIndex": 3, "name": "Shell prompt", "windowSize": [400, 800]}))
        self.patch(launch, "subprocess", Subprocess(run=lambda command, *args, **kwargs: subprocess.CompletedProcess(command, 0)))
        taken = self.screenshots("hang", "fail", "hang")
        with self.assertRaises(simulator.Hung):
            launch.collect_capture(marker, self.out, "simulator", "D")
        self.assertEqual((len(taken), len(harness.retries)), (3, 1))

    def test_a_frame_retries_one_hang_however_its_wait_goes_round(self):
        class Phone(simulator.Phone):
            def __init__(self, out):
                self.out = self.scratch = out
                self.device = "D"

            def state(self):
                return dict(pid=1, test="log", appearance="dark", orientation="portrait", gpuCompleted=True,
                            generation=2, columns=45, rows=36, keyboardHeight=0, accessoryHeight=0)

            def oriented_image(self, raw, orientation):
                return raw
        taken = self.screenshots("hang", "fail", "hang")
        with self.assertRaises(simulator.Hung):
            Phone(self.out).frame("log", "dark", "portrait", None, 1, None)
        self.assertEqual((len(taken), len(harness.retries)), (3, 1))


class HostCrash(Run):
    """`disposable_phone` says whether a crash of the Mac's simulator host is the failure, and test-e2e.sh reruns
    the test only when it is."""

    def verdict(self, *, phone_down, thrush_failed_first):
        device = "11111111-2222-3333-4444-555555555555"
        home = self.out / "home"
        (home / "Library/Developer/CoreSimulator/Devices" / device / "data/Library/Preferences").mkdir(parents=True)
        self.patch(simulator.Path, "home", staticmethod(lambda: home))
        self.patch(simulator, "runtime", lambda: dict(name="iOS", identifier="runtime", version="27.2",
                                                       supportedDeviceTypes=[dict(name=simulator.PHONE, identifier="d")]))
        self.patch(simulator, "sim", lambda *args, **kwargs: subprocess.CompletedProcess(
            args, 0, device if args[0] == "create" else "{}", ""))
        self.patch(simulator, "subprocess", Subprocess(run=lambda *args, **kwargs: subprocess.CompletedProcess(args, 0)))
        self.patch(simulator, "device_state", lambda udid: "Shutdown" if phone_down else "Booted")
        crashed = []

        def keep(out):
            stamp = crashed[0]
            when = time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(stamp)) + f".{int(stamp % 1 * 10000):04d} +0000"
            (out / "crash-reports").mkdir(exist_ok=True)
            (out / "crash-reports/SimLaunchHost.arm64.ips").write_text("{}\n" + json.dumps({"captureTime": when}))
        self.patch(simulator, "keep_shutdown_logs", lambda device, out, since: keep(out))
        self.patch(simulator, "keep_crash_reports", lambda out, since: keep(out))
        with self.assertRaises(RuntimeError):
            with simulator.disposable_phone(self.out):
                failures = harness.Failures()
                if thrush_failed_first:
                    failures["pixels"] = "Thrush drew the wrong thing"
                    time.sleep(0.01)
                crashed.append(time.time())
                time.sleep(0.01)
                raise RuntimeError("The phone went away")
        checks = json.loads((self.out / "checks.json").read_text()) if (self.out / "checks.json").exists() else {}
        return checks.get("hostCrash", {}).get("isTheFailure")

    def test_a_crash_that_shut_the_phone_down_before_any_failure_is_the_failure(self):
        self.assertIs(self.verdict(phone_down=True, thrush_failed_first=False), True)

    def test_a_failure_before_the_crash_is_thrushs(self):
        self.assertIs(self.verdict(phone_down=True, thrush_failed_first=True), False)

    def test_a_crash_report_while_the_phone_stays_up_isnt_a_host_crash(self):
        self.assertIsNone(self.verdict(phone_down=False, thrush_failed_first=False))

    def rerun(self, *attempts):
        """Runs test-e2e.sh on a copy of the repository whose phone test reports each attempt's verdict in turn."""
        repo = self.out / "repo"
        (repo / "scripts").mkdir(parents=True)
        (repo / "Tests/E2E/iphone").mkdir(parents=True)
        shutil.copy(HERE.parents[1] / "scripts/test-e2e.sh", repo / "scripts")
        shutil.copy(HERE / "harness.py", repo / "Tests/E2E")
        (repo / "Tests/E2E/iphone/simulator.py").write_text(f"""
import json, os, sys
from pathlib import Path
out = Path(sys.argv[sys.argv.index("--output") + 1])
count = Path({str(self.out / "count")!r})
n = int(count.read_text()) + 1 if count.exists() else 1
count.write_text(str(n))
verdict = {list(attempts)!r}[n - 1]
checks = dict(retries=[f"launch: attempt {{n}}"], failures={{}} if verdict == "pass" else {{"pixels": "wrong"}})
if verdict != "pass" and verdict != "fail":
    checks["hostCrash"] = dict(report="The Mac's simulator host crashed.", isTheFailure=verdict == "crash")
json.dump(checks, (out / "checks.json").open("w"))
sys.exit(0 if verdict == "pass" else 1)
""")
        stubs = self.out / "bin"
        stubs.mkdir()
        (stubs / "xcrun").write_text("#!/bin/sh\necho '{}'\n")
        (stubs / "xcrun").chmod(0o755)
        result = subprocess.run(["scripts/test-e2e.sh", "iphone", "text-blink"], cwd=repo, capture_output=True,
                                env=dict(os.environ, PATH=f"{stubs}:{os.environ['PATH']}"))
        checks = json.loads((repo / ".build/e2e/results/iphone-text-blink/checks.json").read_text())
        return result.returncode, int((self.out / "count").read_text()), checks

    def test_the_test_runs_once_more_when_the_crash_is_the_failure(self):
        status, attempts, checks = self.rerun("crash", "pass")
        self.assertEqual((status, attempts), (0, 2))
        self.assertIn("simulator host crashed", checks["retries"][0])
        self.assertIn("first attempt: launch: attempt 1", checks["retries"])
        self.assertEqual(checks["firstAttempt"]["failures"], {"pixels": "wrong"})

    def test_a_thrush_failure_before_the_crash_fails_at_once(self):
        self.assertEqual(self.rerun("crash before", "pass")[:2], (1, 1))

    def test_a_failure_without_a_crash_fails_at_once(self):
        self.assertEqual(self.rerun("fail", "pass")[:2], (1, 1))

    def test_a_second_crash_fails(self):
        self.assertEqual(self.rerun("crash", "crash")[:2], (1, 2))


class ReduceMotion(Run):
    def set(self, *steps):
        """Turns Reduce Motion on through a simulator whose requests hang, fail or answer, in the order given."""
        plan, self.sent = list(steps), []

        def sim(*args, timeout=90, check=True):
            self.sent.append(args[2])
            step = plan.pop(0)
            if step == "hang":
                raise subprocess.TimeoutExpired(["xcrun", "simctl", *args], timeout)
            if step == "fail":
                raise RuntimeError("simctl spawn failed (1)")
        text_blink.set_reduce_motion(mock.Mock(device="phone"), sim, True)

    def test_a_hung_request_waits_for_the_host_and_runs_once_more(self):
        self.set("ok", "hang", "ok", "ok")
        self.assertEqual(self.sent, ["defaults", "notifyutil", "defaults", "notifyutil"])
        retry, = harness.retries
        self.assertRegex(retry, r"^Reduce Motion on at \d\d:\d\d:\d\d UTC \(the host answered after 0 s\): "
                                r"simctl spawn notifyutil hung for 90 s$")

    def test_a_second_hang_fails(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            self.set("hang", "ok", "hang")
        self.assertEqual(len(harness.retries), 1)

    def test_a_request_that_fails_fails_at_once(self):
        with self.assertRaises(RuntimeError):
            self.set("fail")
        self.assertEqual(harness.retries, [])


class Spindump(Run):
    def test_each_spindump_xctest_takes_is_kept_beside_the_tests_recording(self):
        """XCTest's attachments from a links run whose launches never loaded accessibility."""
        work = self.out / "work"
        attached = [("Spindump_0_A.txt", "dump"), ("Screen Recording at 03.53.07 PM.mp4", "video"),
                    ("Spindump_0_B.txt", "second dump")]

        def export(command, log, timeout):
            exported = Path(command[command.index("--output-path") + 1])
            exported.mkdir(parents=True)
            for index, (_, text) in enumerate(attached):
                (exported / f"{index}.txt").write_text(text)
            (exported / "manifest.json").write_text(json.dumps([{"testIdentifier": "PhoneLinkTests/testDarkLinks()",
                "attachments": [dict(suggestedHumanReadableName=name, exportedFileName=f"{index}.txt", timestamp=0)
                                for index, (name, _) in enumerate(attached)]}]))
        self.patch(harness, "run_logged", export)
        harness.export_attachments(self.out / "links.xcresult", self.out, work, ())
        self.assertEqual((self.out / "testDarkLinks-spindump.txt").read_text(), "dump")
        self.assertEqual((self.out / "testDarkLinks-spindump-2.txt").read_text(), "second dump")
        self.assertEqual((self.out / "testDarkLinks-failure.mp4").read_text(), "video")


class StuckAnimation(Run):
    """XCTest's log as it waited a minute for the app to idle after a tap on the file link in run 47098624338."""
    TAP = "Tap Application 'app.thrush.e2e'[0.00, 0.00] -> (23.5, 53.0)"
    STALL = [f"    t =    20.60s {TAP}", "    t =    20.60s     Wait for app.thrush.e2e to idle",
             "    t =    21.06s     Synthesize event", "    t =    21.62s     Wait for app.thrush.e2e to idle"]
    GAVE_UP = "    t =    81.90s App animations complete notification not received, will attempt to continue."

    def watch(self, *lines, quiet):
        """Writes the log, then polls a watch over it until it has been quiet for `quiet` seconds."""
        self.log = self.out / "ui-gestures.log"
        self.log.write_text("".join(line + "\n" for line in lines))
        self.now, self.asked = 0.0, []

        def running_animations(path):
            self.asked.append(path)
            path.write_text(json.dumps({"animations": [
                {"views": "UIWindow > Thrush", "layer": "CAMetalLayer", "key": "glow", "keyPath": "opacity",
                 "delegate": None, "uikit": False, "age": 300.0},
                {"views": "UIWindow > _UIContextMenuView", "layer": "CALayer", "key": "opacity", "keyPath": "opacity",
                 "delegate": "UIViewAnimationState", "uikit": True, "age": 41.2}]}))
            return True
        self.stuck = interactions.StuckWaits(mock.Mock(running_animations=running_animations), self.log, self.out,
                                             clock=lambda: self.now)
        for self.now in range(int(quiet) + 1):
            self.stuck()

    def logs(self, *lines):
        with self.log.open("a") as log:
            log.write("".join(line + "\n" for line in lines))
        self.stuck()

    def named(self):
        return json.loads(harness.checks.read_text()).get("stuckAnimations", []) if harness.checks.is_file() else []

    def test_a_wait_xctest_gives_up_on_names_its_action_and_the_longest_animations(self):
        self.watch(*self.STALL, quiet=interactions.STUCK_WAIT - 1)
        self.assertEqual(self.asked, [])
        self.watch(*self.STALL, quiet=interactions.STUCK_WAIT + 30)
        self.assertEqual(len(self.asked), 1)
        self.logs(self.GAVE_UP, "    t =    81.91s Waiting 5.0s for Any (First Match) to exist")
        named, = self.named()
        self.assertIn(self.TAP, named)
        self.assertIn("UIKit's longest running animations were _UIContextMenuView opacity for 41 s;", named)
        self.assertIn(self.asked[0].name, named)

    def test_a_wait_on_an_animation_outside_the_windows_names_what_was_on_screen(self):
        self.watch(*self.STALL, quiet=interactions.STUCK_WAIT)
        dump = self.asked[0]
        report = json.loads(dump.read_text())
        dump.write_text(json.dumps(dict(report, animations=report["animations"][:1])))
        self.logs(self.GAVE_UP)
        named, = self.named()
        self.assertIn("no animation UIKit started was in the app's windows, and the longest running others were "
                      "Thrush opacity for 300 s;", named)

    def test_a_wait_that_ends_on_its_own_keeps_the_answer_and_names_nothing(self):
        self.watch(*self.STALL, quiet=interactions.STUCK_WAIT)
        self.logs("    t =    45.00s Waiting 5.0s for Any (First Match) to exist")
        self.assertTrue(self.asked[0].is_file())
        self.assertEqual(self.named(), [])

    def test_a_quiet_log_waiting_on_anything_else_asks_nothing(self):
        self.watch("    t =    50.37s Wait for com.apple.mobilesafari to become Running Foreground", quiet=120)
        self.assertEqual(self.asked, [])


if __name__ == "__main__":
    unittest.main()
