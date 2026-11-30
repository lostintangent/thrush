#!/usr/bin/env python3
"""Capture the active and visibly inactive Mac connection indicators in both appearances, and the block
cursor that follows each one, solid while the window takes typing and outlined while it doesn't."""
import argparse
from contextlib import contextmanager
import json
import math
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import tempfile
import time
from urllib.request import urlopen

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness
from harness import HERE, Capture, advance, application, edges, save, wait
import spinner


def read_state(path, process):
    if process.poll() is not None:
        raise RuntimeError(f"Application {process.pid} exited with status {process.returncode}")
    if path.is_file():
        state = json.loads(path.read_text())
        if state["pid"] == process.pid:
            return state
    return {}


def helper_rect(state):
    # The existing cover helper expands this rect by 12 points. Put it in a free
    # screen corner, so activation changes while every terminal pixel stays visible.
    (x, y), (w, h) = state["windowFrame"]
    (sx, sy), (sw, sh) = state["screenVisibleFrame"]
    for left in (sx + 20, sx + sw - 44):
        for bottom in (sy + 20, sy + sh - 44):
            if left + 36 < x or left - 12 > x + w or bottom + 36 < y or bottom - 12 > y + h:
                return [left, bottom, 24, 24]
    raise ValueError("No free desktop corner for the inactive-window focus helper.")


@contextmanager
def focus_helper(path, process):
    rect = helper_rect(read_state(path, process))
    temporary = path.with_suffix(".request.tmp")
    save(temporary, rect)
    temporary.replace(str(path) + ".focus")
    def launched():
        state = read_state(path, process)
        if state.get("helperError"):
            raise RuntimeError(state["helperError"])
        return state.get("helperPID")
    pid = wait("foreground app to launch its focus helper", launched)
    try:
        geometry = Path(str(path) + ".helper-frame")
        wait("focus helper window geometry", geometry.is_file)
        actual = json.loads(geometry.read_text())
        (hx, hy), (hw, hh) = actual
        (tx, ty), (tw, th) = read_state(path, process)["windowFrame"]
        if hx < tx + tw and tx < hx + hw and hy < ty + th and ty < hy + hh:
            raise ValueError("The inactive terminal would be obscured by the focus helper.")
        yield pid, actual
    finally:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass


def check_cursor(image, state, appearance, focused):
    """A focused block fills its cell in the cursor's color. An unfocused one rings the cell a point thick and
    leaves its middle, a point and a pixel clear of each edge, without that color."""
    pixels = Capture(image, appearance)
    scale, _ = spinner.grid_pixels(state, pixels)
    left, top, right, bottom = (v * scale for v in edges(state["cursorCellFrame"]))
    ink = pixels.matches("cursor")

    def inked(inset):
        xs = range(math.ceil(left + inset), math.floor(right - inset))
        ys = range(math.ceil(top + inset), math.floor(bottom - inset))
        return sum(pixels.pixels[y * pixels.width + x] in ink for y in ys for x in xs) / (len(xs) * len(ys))

    cell, middle = inked(0), inked(scale + 1)
    if not (cell >= .9 if focused else .15 <= cell <= .6 and middle == 0):
        raise ValueError(f"The {'focused' if focused else 'unfocused'} block cursor inks {cell:.0%} of its cell "
                         f"and {middle:.0%} of its middle.")
    return dict(cursorCellInk=round(cell, 3), cursorMiddleInk=round(middle, 3))


def capture(out, label, path, process, appearance, focus_pid, waiting, helper=None, closed=None):
    active = helper is None

    def settled():
        state = read_state(path, process)
        if (state.get("visible") and state["appearance"] == appearance and state["keyWindow"] == active
                and state["activeApp"] == active and state.get("frontmostPID") == focus_pid
                and bool(state.get("spinnerFrame")) == waiting and state.get("cursorCellFrame")
                and not state["reduceMotion"] and (closed is None or (state["shellClosed"] == closed
                     and bool(state.get("newShellButtonFrame")) == closed))):
            return state

    image = out / (label + ".png")
    fields = ("pid", "windowID", "test", "appearance", "keyWindow", "activeApp", "visible", "frontmostPID",
              "reduceMotion", "windowFrame", "scale", "spinnerFrame", "cursorSpinnerLabel", "cursorCellFrame", "firstCellFrame",
              "gridFrame", "rows", "columns", "hasTranscript", "shellClosed", "newShellButtonFrame")
    for attempt in (1, 2):
        before = wait(label, settled)
        time.sleep(.35)
        harness.capture(process.pid, image)
        after = read_state(path, process)
        if all(before.get(key) == after.get(key) for key in fields):
            save(out / (label + ".json"), dict(before, helperRect=helper))
            return image, before
        save(out / f"{label}-transition-{attempt}.json", dict(before=before, after=after))
    raise RuntimeError(f"{label} changed focus, geometry or cursor during both captures.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--prepare-hosted-motion", action="store_true",
                        help="Select and verify normal motion on the disposable macOS runner.")
    opts = parser.parse_args()
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = opts.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    bundle = harness.mac_app(out)
    if opts.prepare_hosted_motion:
        harness.prepare_hosted_motion(out)
    results, errors = {}, {}
    with tempfile.TemporaryDirectory(dir=out.parent, prefix="thrush-spinner-") as scratch, harness.mock_server(out) as endpoint:
        focus = harness.build_cover(Path(scratch))
        for appearance in ("dark", "light"):
            for test in ("spinner-opening", "spinner-reconnecting"):
                name = f"{test}-{appearance}"
                path = out / (name + "-state.json")
                args = ["--endpoint", endpoint, "--test", test, "--appearance", appearance,
                        "--spinner-capture-state", str(path), str(focus)]
                try:
                    with application(bundle, args, out / (name + "-host.log")) as process:
                        wait("mounted terminal", lambda: read_state(path, process))
                        subprocess.run(["open", "-a", bundle], check=True, timeout=20)
                        opening = test == "spinner-opening"
                        if not opening:
                            wait("acknowledged transcript", lambda: read_state(path, process).get("hasTranscript"))
                        def grab(label, waiting, *, focus_pid=process.pid, helper=None):
                            return capture(out, name + "-" + label, path, process, appearance, focus_pid, waiting, helper)
                        active_before = grab("active" if opening else "active-live", opening)
                        with focus_helper(path, process) as (pid, rect):
                            inactive_before = grab("inactive" if opening else "inactive-live", opening, focus_pid=pid, helper=rect)
                            advance(endpoint, "release-opening" if opening else "interrupt-reconnecting")
                            inactive_after = grab("inactive-live" if opening else "inactive", not opening, focus_pid=pid, helper=rect)
                        subprocess.run(["open", "-a", bundle], check=True, timeout=20)
                        active_after = grab("active-live" if opening else "active", not opening)
                        row, column = (0, 0) if opening else (8, len("~/thrush % "))
                        ax_label = "Connecting" if opening else "Reconnecting"
                        for label, before, after in (("active", active_before, active_after), ("inactive", inactive_before, inactive_after)):
                            paused, live = (before, after) if opening else (after, before)
                            results[name + "-" + label] = spinner.measure(*paused, appearance, row, column, ax_label)
                            results[name + "-" + label].update(spinner.compare(*paused, *live, appearance))
                            results[name + "-" + label].update(check_cursor(*live, appearance, label == "active"))
                except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as error:
                    errors[name] = str(error)
                save(out / "cursor-spinners.json", dict(samples=results, errors=errors))
        try:
            check_new_shell(out, bundle, endpoint, focus, Path(scratch))
        except (OSError, ValueError, RuntimeError, KeyError, subprocess.SubprocessError) as error:
            errors["new-shell-toolbar"] = str(error)
        save(out / "cursor-spinners.json", dict(samples=results, errors=errors))

    if errors or len(results) != 8:
        sys.exit("Incomplete cursor spinner captures: " + str(errors))


def check_new_shell(out, bundle, endpoint, focus, work):
    path = out / "new-shell-state.json"
    args = ["--endpoint", endpoint, "--test", "shell-closed", "--appearance", "dark",
            "--spinner-capture-state", str(path), str(focus)]
    def observed(count):
        with urlopen(endpoint + "/toolbar-state", timeout=5) as response:
            state = json.load(response)
        return state if state["opened"] == state["acknowledged"] == count else None
    with application(bundle, args, out / "new-shell-host.log") as process:
        wait("initial shell output acknowledged", lambda: observed(1))
        subprocess.run(["open", "-a", bundle], check=True, timeout=20)
        def capture_phase(label, closed):
            return capture(out, "new-shell-" + label, path, process, "dark", process.pid, False, closed=closed)
        _, live = capture_phase("live", False)
        advance(endpoint, "exit-shell")
        image, closed = capture_phase("closed", True)
        (x, y), (w, h) = closed["newShellButtonFrame"]
        (_, grid_top), _ = closed["gridFrame"]
        if min(w, h) <= 0 or y < 0 or y + h > grid_top + 1:
            raise ValueError("The New Shell toolbar button is not above the terminal grid.")
        checker = work / "check-toolbar-label"
        subprocess.run(["xcrun", "swiftc", HERE / "visible-text.swift", "-o", checker], check=True, timeout=120)
        # ScreenCaptureKit and screencapture can return different image scales.
        _, (window_w, _) = closed["windowFrame"]
        with image.open("rb") as png:
            png.seek(16)
            pixel_width, = struct.unpack(">I", png.read(4))
        scale = pixel_width / window_w
        crop = [str(round(n*scale)) for n in (x, y, w, h)]
        subprocess.run([checker, image, "--crop", *crop, "New Shell"], check=True, timeout=60)
        path.with_suffix(path.suffix + ".new-shell").touch()
        peer = wait("replacement shell output acknowledged", lambda: observed(2))
        _, fresh = capture_phase("fresh", False)
        for k in ("pid", "gridFrame", "windowFrame", "rows", "columns", "firstCellFrame"):
            if not live[k] == closed[k] == fresh[k]:
                raise ValueError(f"Starting another shell changed native {k}.")
        save(out / "new-shell-toolbar.json", dict(peer=peer, frame=closed["newShellButtonFrame"],
                                                grid=closed["gridFrame"], buttonTitle="New Shell",
                                                visibleByPhase=[False, True, False]))


if __name__ == "__main__":
    main()
