#!/usr/bin/env python3
"""Run the normal packaged Mac terminal on an interactive desktop. Minimize and restore its window, then close and
reopen it, and check that the shell keeps its socket and that its output, scrolling, typing and the cursor each draw."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("The output directory must be empty.")
    harness.report_failures(out)
    app = harness.mac_app(out)
    server_binary = harness.build_server(out)
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch)
        pids = out / "shell-pids.txt"
        shell = root / "shell"
        shell.write_text(f'#!/bin/sh\nprintf "%s\\n" "$$" >> {shlex.quote(str(pids))}\nexec /bin/sh -i\n')
        shell.chmod(0o700)
        report = out / "window-lifecycle.json"
        with harness.server(server_binary, root / "data", shell, out / "server.log") as endpoint:
            shutil.copyfile(root / "data" / "source.json", out / "server.json")
            launch = ["/usr/bin/open", "-W", "-n", "-a", app, "--stdout", out / "host.stdout.log",
                      "--stderr", out / "host.log", "--args", "--endpoint", endpoint, "--appearance", "dark",
                      "--window-lifecycle", report]
            with subprocess.Popen(launch) as host:
                try:
                    status = host.wait(timeout=300)
                except subprocess.TimeoutExpired:
                    host.kill()
                    raise
                if status:
                    raise subprocess.CalledProcessError(status, launch)
        if not report.exists():
            raise RuntimeError("The native window check did not finish. " + (out / "host.log").read_text()[-1200:])
        result = json.loads(report.read_text())
        minimized = result["minimized"]
        problems = [f"Expected one {noun}, got {count}." for noun, count in
                    [("socket attempt", result["socketAttempts"]), ("ready event", result["readyEvents"])] if count != 1]
        if minimized["framesWhileMinimized"] or minimized["finalTick"] < minimized["firstTick"] + 3:
            problems.append(f"Expected the shell to keep writing and the window to draw nothing while minimized, "
                            f"got {minimized}.")
        if pids.read_text().splitlines()[:1] != [str(minimized["shellPID"])]:
            problems.append("The terminal PID did not match the independent PTY process.")
        if problems:
            raise RuntimeError("\n".join(problems))
        reopen = result["reopen"]
        if not (reopen["sameWindow"] and reopen["scrolledRows"] > 0 and reopen["framesAfterScroll"] > 0
                and reopen["scrolledGridTop"] != reopen["latestGridTop"] and reopen["framesAfterTyping"] > 0
                and reopen["blinkFrames"] >= 3 and reopen["outlineFrames"] > 0 and reopen["framesWhileOutlined"] == 0):
            raise RuntimeError(f"After the window opened again, the view didn't draw each change: {reopen}")
        print(json.dumps(result, indent=2))


if __name__ == "__main__":
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    main()
