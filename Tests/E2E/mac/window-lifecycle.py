#!/usr/bin/env python3
"""Run the normal packaged Mac terminal on an interactive desktop. Check that its canvas shows under the toolbar
before anything scrolls. Minimize and restore its window, then close and reopen it, and check that the shell keeps
its socket and that its output, scrolling, typing and the cursor each draw."""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import time

# Runners in mac/, iphone/ and live/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness

# How far a pixel may stray from the theme's background and still be the canvas, and the share of the toolbar's
# empty trailing half that must be the canvas. Dark macOS draws its own title bar #1E1E1E, within 11 of the dark
# theme's #131D27, while a hosted Mac draws the canvas under the toolbar exactly.
CANVAS_TOLERANCE = 4
CANVAS_SHARE = 0.9


def capture_when_asked(out, host):
    """Captures the window once the probe asks, before anything scrolls, and waits for the probe to finish."""
    request, capture = out / "titlebar.json", out / "titlebar.png"
    end = harness.clock() + 300
    while host.poll() is None:
        if request.exists() and not capture.exists():
            partial = out / "titlebar-partial.png"
            harness.capture(json.loads(request.read_text())["pid"], partial)
            partial.replace(capture)
        if harness.clock() > end:
            host.kill()
            raise TimeoutError("The native window check did not finish in 5 minutes.")
        time.sleep(0.1)
    return host.returncode


def canvas_under_toolbar(out):
    """The share of the toolbar's trailing half, away from the title and the window buttons, that shows the canvas.
    A title bar macOS draws over the canvas shows its own gray there."""
    request = json.loads((out / "titlebar.json").read_text())
    image = harness.Capture(out / "titlebar.png", "dark")
    scale = image.width / request["windowWidth"]
    bar = round(request["titlebarHeight"] * scale)
    harness.require(bar > 0, f"The window has no toolbar over its canvas: {request}")
    background = image.colors["background"]
    pixels = [image.rgb(image.pixels[y * image.width + x])
              for y in range(bar // 5, bar * 4 // 5) for x in range(image.width // 2, image.width * 19 // 20)]
    canvas = sum(max(abs(a - b) for a, b in zip(pixel, background)) <= CANVAS_TOLERANCE for pixel in pixels)
    middle = sorted(pixels)[len(pixels) // 2]
    return canvas / len(pixels), "#%02X%02X%02X" % middle


def main():
    out = harness.open_run(argparse.ArgumentParser(description=__doc__), minutes=15).output
    app = harness.build_app("mac", out)
    server_binary = harness.build_server(out)
    # The probe waits on the capture with the shell ticking, so the window lookup compiles first.
    harness.window_finder()
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        pids = out / "shell-pids.txt"
        shell = root / "shell"
        shell.write_text(f'#!/bin/sh\nprintf "%s\\n" "$$" >> {shlex.quote(str(pids))}\nexec /bin/sh -i\n')
        shell.chmod(0o700)
        report = out / "window-lifecycle.json"
        with harness.server(server_binary, root / "data", shell, out / "server.log") as endpoint:
            launch = ["/usr/bin/open", "-W", "-n", "-a", app, "--stdout", out / "host.stdout.log",
                      "--stderr", out / "host.log", "--args", "--endpoint", endpoint, "--appearance", "dark",
                      "--window-lifecycle", report]
            with subprocess.Popen(launch) as host:
                status = capture_when_asked(out, host)
                if status:
                    raise subprocess.CalledProcessError(status, launch)
        if not report.exists():
            raise RuntimeError("The native window check did not finish. " + (out / "host.log").read_text()[-1200:])
        share, middle = canvas_under_toolbar(out)
        if share < CANVAS_SHARE:
            raise RuntimeError(f"Before anything scrolled, only {share:.0%} of the toolbar showed the canvas, and its "
                               f"middle color was {middle}. See titlebar.png.")
        # The shell the window showed throughout is the first process the server started.
        shown, started = json.loads(report.read_text())["shellPID"], pids.read_text().split()
        if started[:1] != [str(shown)]:
            raise RuntimeError(f"The window showed shell {shown}, but the server started {started}.")
        print(f"The window kept shell {shown}, and {share:.0%} of its toolbar showed the canvas.")


if __name__ == "__main__":
    main()
