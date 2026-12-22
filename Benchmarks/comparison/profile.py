#!/usr/bin/env python3
"""Samples ThrushCore on each comparison workload and ranks its functions by self time.

Each workload runs at 80 × 24 in 4 KiB chunks while macOS `sample` records it for 3 seconds. Inlined code counts toward
the function it was inlined into. The Benchmark profile workflow runs this on a hosted Mac.

Usage: python3 Benchmarks/comparison/profile.py
"""

import re
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True  # A clean checkout stays clean, so the report's revision is exact.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run  # noqa: E402
import workloads  # noqa: E402


def profile(bench, workload):
    process = subprocess.Popen([bench, "--workload", workload["path"], "80", "24", str(run.CHUNK), "1", "1000000",
                                str(run.HISTORY)], stdout=subprocess.DEVNULL)
    time.sleep(1)
    report = run.OUT / f"profile-{workload['name']}.txt"
    try:
        subprocess.run(["sample", str(process.pid), "3", "1", "-mayDie", "-file", report], check=True, capture_output=True)
    finally:
        process.kill()
        process.wait()
    return rank(report.read_text())


def rank(report):
    """Reads the self-time ranking from a sample report as each function's share of main-thread samples."""
    lines = report.splitlines()
    total = next(int(match.group(1)) for line in lines
                 if (match := re.match(r"\s*(\d+) Thread_\d+.*main-thread", line)))
    start = next(index for index, line in enumerate(lines) if line.startswith("Sort by top of stack"))
    functions = []
    for line in lines[start + 1:]:
        match = re.match(r"\s+(.+?)\s+\(in (.+?)\)\s+(\d+)$", line)
        if not match:
            break
        functions.append({"name": match.group(1), "image": match.group(2), "share": int(match.group(3)) / total})
    return {"samples": total, "functions": functions[:20]}


def main():
    bench, profiles = run.build_bench(), {}
    for workload in workloads.write(run.OUT / "workloads"):
        ranking = profiles[workload["name"]] = profile(bench, workload)
        top = ", ".join(f"{function['name']} {function['share']:.0%}" for function in ranking["functions"][:3])
        print(f"{workload['name']} ({ranking['samples']} samples): {top}", flush=True)
    run.write_report("comparison-profile", profiles=profiles)


if __name__ == "__main__":
    main()
