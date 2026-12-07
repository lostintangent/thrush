#!/usr/bin/env python3
"""Type into a shell, Vim and Codex in the packaged Mac terminal, over its client's WebSocket to thrush-server's PTY
on loopback, and time each key from its event to the view handing it to its client, to the frame that shows its echo
and to the display showing that frame.

The gate is the view's own work, at the 95th percentile of the keys after each program's first and of those that
start a line after a pause. The view hands each key to its client within one display refresh, and submits each
echo's frame within one refresh of the echo arriving from the program. Readline and Vim echo a key as soon as they
read it, so in them every key's frame, and every frame after a pause, also comes within one refresh of the key,
through thrush-server and the program. The first key is reported on its own. The shell's is the app's first, which
macOS's text input makes slow unless the view has prepaid it, and a cold hosted Mac still takes tens of milliseconds
over it in AppKit, thrush-server and the shell. Codex takes its own time to draw a key, which the arrival column
shows. macOS shows a window's frame at the second refresh after it's submitted, so the display's time is reported
against three refreshes. macOS gives no display time for a frame that follows a second or more with none, so those
keys are counted as untimed."""
import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
import launch

# The programs that echo a key as soon as they read it, so the whole wait for its frame is Thrush's.
ECHO_AT_ONCE = {"shell", "vim"}

def percentile(values, fraction):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(fraction * len(ordered)) - 1)] if ordered else math.nan


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--bash", required=True, help="GNU Bash with Readline bracketed paste")
    parser.add_argument("--codex-bin", required=True, help="the installed native Codex 0.166.0 executable")
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("The output directory must be empty.")
    harness.report_failures(out)
    app = harness.mac_app(out)
    report = out / "echo.json"
    with tempfile.TemporaryDirectory() as scratch, launch.live_pty(
            Path(scratch), out, args.bash, args.codex_bin, launch.WORKFLOWS, asks_codex=False) as (endpoint, _, _):
        command = ["/usr/bin/open", "-W", "-n", "-a", app, "--stdout", out / "host.stdout.log",
                   "--stderr", out / "host.log", "--args", "--endpoint", endpoint, "--appearance", "dark",
                   "--echo", report]
        with subprocess.Popen(command) as host:
            try:
                status = host.wait(timeout=600)
            except subprocess.TimeoutExpired:
                host.kill()
                raise
            if status:
                raise subprocess.CalledProcessError(status, command)
    if not report.exists():
        raise RuntimeError("The echo check did not finish. " + (out / "host.log").read_text()[-1200:])
    problems = judge(json.loads(report.read_text()))
    if problems:
        raise RuntimeError("\n".join(problems))


def judge(result):
    """Prints the echo check's table and notes, and returns the gate's problems."""
    refresh = result["refreshInterval"]
    print(f"Key to echo, in ms, at {1000 / refresh:.0f} Hz ({refresh:.1f} ms a refresh). First is the first key "
          f"reaching the client and its frame, and the rest are the keys after it. Sent is the key reaching the "
          f"client, and drawn is from the echo arriving to its frame.")
    print(f"{'':8}{'first':>6}{'frame':>7}{'sent p95':>10}{'arrived':>9}{'drawn p95':>11}{'submitted':>11}{'p95':>7}"
          f"{'worst':>7}{'paused p95':>12}{'shown':>7}{'p95':>7}{'worst':>7}{'untimed':>9}")
    problems, notes = [], []
    for program in result["programs"]:
        name, (first, *echoes) = program["name"], program["echoes"]
        paused = [echo for echo in echoes if echo["afterPause"]]
        submitted = [echo["submitted"] for echo in echoes]
        shown = [echo["presented"] for echo in echoes if "presented" in echo]
        print(f"{name:8}{first['sent']:>6.1f}{first['submitted']:>7.1f}"
              f"{percentile([e['sent'] for e in echoes], 0.95):>10.1f}"
              f"{percentile([e['arrived'] for e in echoes], 0.5):>9.1f}"
              f"{percentile([e['submitted'] - e['arrived'] for e in echoes], 0.95):>11.1f}"
              f"{percentile(submitted, 0.5):>11.1f}{percentile(submitted, 0.95):>7.1f}{max(submitted):>7.1f}"
              f"{percentile([e['submitted'] for e in paused], 0.95):>12.1f}"
              f"{percentile(shown, 0.5):>7.1f}{percentile(shown, 0.95):>7.1f}{max(shown, default=math.nan):>7.1f}"
              f"{len(echoes) - len(shown):>9}")
        for keys, which in ((echoes, "every key after the first"), (paused, "the keys after a pause")):
            late = percentile([echo["sent"] for echo in keys], 0.95)
            if late > refresh:
                problems.append(f"{name}'s p95 key for {which} reached the client {late:.1f} ms after the key, "
                                f"over a refresh of {refresh:.1f} ms.")
            late = percentile([echo["submitted"] - echo["arrived"] for echo in keys], 0.95)
            if late > refresh:
                problems.append(f"{name}'s p95 frame for {which} came {late:.1f} ms after its echo arrived, "
                                f"over a refresh of {refresh:.1f} ms.")
            late = percentile([echo["submitted"] for echo in keys], 0.95)
            if name in ECHO_AT_ONCE and late > refresh:
                problems.append(f"{name}'s p95 frame for {which} came {late:.1f} ms after the key, "
                                f"over a refresh of {refresh:.1f} ms.")
        if name in ECHO_AT_ONCE and first["submitted"] > refresh:
            notes.append(f"{name}'s first key reached the client {first['sent']:.1f} ms after the key and its frame "
                         f"came {first['submitted']:.1f} ms after it, over a refresh.")
        if name in ECHO_AT_ONCE and shown and not percentile(shown, 0.95) <= 3 * refresh:
            notes.append(f"{name}'s p95 echo showed {percentile(shown, 0.95):.1f} ms after the key, "
                         f"over three refreshes.")
    for note in notes:
        print(note)
    return problems


if __name__ == "__main__":
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    main()
