#!/usr/bin/env python3
"""Run the normal packaged Mac terminal on an interactive desktop, with a second app covering its window. Then close
and reopen its window, reset its shell, and check that scrolling, typing and the cursor each draw, and that keys typed as
the window opens again reach the shell."""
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


def sample_server(pids, host, root, out):
    def ticking():
        pid = pids.read_text().strip() if pids.exists() else ""
        return pid.isdecimal() and subprocess.run(
            ["/usr/bin/pgrep", "-P", pid, "-x", "sleep"], stdout=subprocess.DEVNULL).returncode == 0

    harness.wait("the PTY shell's live tick loop", ticking, 45, host)
    # Only the listener is our direct child. Each shell has a separate supervisor.
    pid = int(subprocess.check_output(["/usr/bin/pgrep", "-P", str(os.getpid()), "-x", "ThrushServer"]))
    sample = root / "server-sample.txt"
    subprocess.run(["/usr/bin/sample", str(pid), "5", "1", "-file", sample], check=True, timeout=25)
    _, marker, stacks = sample.read_text().partition("Call graph:")
    stacks = stacks.partition("Binary Images:")[0].strip()
    if not marker or not stacks:
        raise RuntimeError("System sample contained no server call graph.")
    (out / "server-sample.txt").write_text(
        f"ThrushServer PID {pid}, 5 seconds at 1 ms during live shell ticks.\nCall graph:\n{stacks}\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--sample-server", action="store_true", help="Save a system stack sample while the local ThrushServer carries the shell’s live ticks.")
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
        cover = harness.build_cover(root)
        pids = out / "shell-pids.txt"
        shell = root / "shell"
        shell.write_text(f'#!/bin/sh\nprintf "%s\\n" "$$" >> {shlex.quote(str(pids))}\nexec /bin/sh -i\n')
        shell.chmod(0o700)
        report = out / "window-lifecycle.json"
        with harness.server(server_binary, root / "data", shell, out / "server.log") as endpoint:
            shutil.copyfile(root / "data" / "source.json", out / "server.json")
            launch = ["/usr/bin/open", "-W", "-n", "-a", app, "--stdout", out / "host.stdout.log",
                      "--stderr", out / "host.log", "--args", "--endpoint", endpoint, "--appearance", "dark",
                      "--window-lifecycle", report, cover]
            with subprocess.Popen(launch) as host:
                try:
                    if args.sample_server:
                        sample_server(pids, host, root, out)
                finally:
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
        rows = result["intervals"]
        problems = []
        phases = sorted({r["phase"] for r in rows})
        if phases != ["covered", "hidden", "minimized"]:
            problems.append(f"Expected covered, hidden and minimized intervals, got {phases}.")
        for r in rows:
            if r["durationSeconds"] < 31 or r["hiddenSubmissions"]:
                problems.append(f"Expected the {r['phase']} interval to last at least 31 s and submit no frames, "
                                f"got {r['durationSeconds']} s and {r['hiddenSubmissions']} frames.")
        for noun, count in [("shell", len({r["shellPID"] for r in rows})), ("socket attempt", result["socketAttempts"]),
                            ("ready event", result["readyEvents"])]:
            if count != 1:
                problems.append(f"Expected one {noun}, got {count}.")
        if problems:
            raise RuntimeError("\n".join(problems))
        if pids.read_text().splitlines()[:1] != [str(rows[0]["shellPID"])]:
            raise RuntimeError("The terminal PID did not match the independent PTY process.")
        reopen = result["reopen"]
        if not (reopen["sameWindow"] and reopen["scrolledRows"] > 0 and reopen["framesAfterScroll"] > 0
                and reopen["scrolledGridTop"] != reopen["latestGridTop"] and reopen["framesAfterTyping"] > 0
                and reopen["blinkFrames"] >= 3 and reopen["outlineFrames"] > 0 and reopen["framesWhileOutlined"] == 0
                and reopen["typedWhileAttaching"]):
            raise RuntimeError(f"After the window opened again, the view didn't draw each change: {reopen}")
        print(json.dumps(result, indent=2))


if __name__ == "__main__":
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    main()
