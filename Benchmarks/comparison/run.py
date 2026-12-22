#!/usr/bin/env python3
"""Measures ThrushCore against libghostty-vt and @xterm/headless on identical workloads, and prints the tables in
comparison.md.

Every core receives the same bytes at the same grid size and history limit. Rounds interleave the cores in a shuffled
order so load on a shared machine lands on all of them alike. Each run reports its final screen, and the differences
from @xterm/headless under Node, in visible text, cursor, active screen or history, print below the tables.

With --wasm, ThrushCore built for WebAssembly runs the same workloads under Node and Bun beside xterm, through the
thrush package that Wasm/build.ts writes. It has to end on native ThrushCore's replay, byte for byte.

Usage: python3 Benchmarks/comparison/run.py [--rounds 5] [--workloads ascii,vim] [--wasm Wasm/out/package]
"""

import argparse
import hashlib
import json
import os
import platform
import random
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from statistics import median

sys.dont_write_bytecode = True  # A clean checkout stays clean, so the report's revision is exact.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workloads  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
OUT = ROOT / ".build" / "comparison"
TOOLS = OUT / "tools"
HISTORY = 1000
GRIDS = [(80, 24), (240, 60)]
CHUNK = 4096
# V8 and JavaScriptCore take 10 to 20 passes to tier a WebAssembly module up to their optimizing compilers,
# and every core gets the same warmup.
WARMUPS = 30
PASSES = 3
REFERENCE = ROOT / "Tests" / "Fixtures" / "reference"

ZIG = ("0.17.1", "zig-aarch64-macos-0.17.1.tar.xz",
       "75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d",
       ["https://ziglang.org/download/0.17.1/", "https://pkg.machengine.org/zig/"])
GHOSTTY = ("1.0.2", "https://release.files.ghostty.org/libghostty-vt/1.0.2/", {
    "libghostty-vt-1.0.2.tar.gz": "1dcafa8a3357f3a6bbf4f2696e61de611400c5469518716793dfffd35f008b3e",
    "libghostty-vt-1.0.2-deps.tar.gz": "c56156dbea82fdf71f13bf0d704cdf4393b6a04208d7f9691e0d7f60c7f9ca4d",
})


def log(message):
    print(message, file=sys.stderr, flush=True)


def fetch(urls, path, sha256):
    if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == sha256:
        return
    for url in urls:
        try:
            log(f"Downloading {url}")
            # The Ghostty release host rejects Python's default User-Agent.
            request = urllib.request.Request(url, headers={"User-Agent": "thrush-comparison"})
            with urllib.request.urlopen(request, timeout=600) as response:
                data = response.read()
        except OSError as error:
            log(f"  {error}")
            continue
        if hashlib.sha256(data).hexdigest() == sha256:
            path.write_bytes(data)
            return
        log("  checksum mismatch")
    raise SystemExit(f"could not download {path.name} with SHA-256 {sha256}")


def build_ghostty():
    """Builds the pinned libghostty-vt release with ReleaseFast from its verified source tarballs."""
    TOOLS.mkdir(parents=True, exist_ok=True)
    version, base, tarballs = GHOSTTY
    prefix = TOOLS / f"ghostty-{version}"
    if (prefix / "lib" / "libghostty-vt.a").exists():
        return prefix
    zig_version, zig_name, zig_sha, mirrors = ZIG
    fetch([mirror + zig_name for mirror in mirrors], TOOLS / zig_name, zig_sha)
    for name, sha in tarballs.items():
        fetch([base + name], TOOLS / name, sha)
    for name in [zig_name, *tarballs]:
        with tarfile.open(TOOLS / name) as archive:
            archive.extractall(TOOLS, filter="data")
    cache = TOOLS / "zig-cache"
    shutil.rmtree(cache, ignore_errors=True)
    log(f"Building libghostty-vt {version} with Zig {zig_version}")
    # Ghostty's build asks git for its version, and git stops at the tools, so a Thrush release tag isn't read as
    # Ghostty's.
    subprocess.run([TOOLS / zig_name.removesuffix(".tar.xz") / "zig", "build", "--prefix", prefix,
                    "--system", TOOLS / f"libghostty-vt-{version}-deps", "-Doptimize=ReleaseFast"],
                   cwd=TOOLS / f"libghostty-vt-{version}",
                   env={**os.environ, "ZIG_GLOBAL_CACHE_DIR": str(cache), "GIT_CEILING_DIRECTORIES": str(TOOLS)},
                   check=True)
    return prefix


def find_node():
    """Returns a Node.js executable, skipping Bun's node shim."""
    for directory in os.environ.get("PATH", "").split(os.pathsep):
        candidate = Path(directory) / "node"
        if not os.access(candidate, os.X_OK):
            continue
        probe = subprocess.run([candidate, "-e", "process.stdout.write(typeof Bun)"],
                               capture_output=True, text=True)
        if probe.returncode == 0 and probe.stdout == "undefined":
            return str(candidate)
    raise SystemExit("Node.js is required, and only Bun's node shim was found on PATH")


def build_bench():
    """Builds ThrushBench in Release and returns its path."""
    log("Building ThrushBench in Release")
    subprocess.run(["swift", "build", "-c", "release", "--product", "ThrushBench"], cwd=ROOT, check=True,
                   stdout=subprocess.DEVNULL)
    return ROOT / ".build" / "release" / "ThrushBench"


def build(wasm):
    """Builds every core's runner and returns the command that starts each."""
    ghostty = build_ghostty()
    subprocess.run(["cc", "-O2", "-std=c11", "-DGHOSTTY_STATIC", f"-I{ghostty / 'include'}", HERE / "ghostty.c",
                    ghostty / "lib" / "libghostty-vt.a", "-o", OUT / "ghostty"], check=True)
    subprocess.run(["cc", "-O2", "-dynamiclib", HERE / "allocations.c", "-o", OUT / "allocations.dylib"], check=True)
    node, bun = find_node(), shutil.which("bun")
    if not bun:
        raise SystemExit("Bun is required")
    subprocess.run([bun, "install", "--cwd", REFERENCE, "--frozen-lockfile", "--silent"], check=True)
    script = HERE / "javascript.mjs"
    commands = {"thrush": [build_bench(), "--workload"], "ghostty": [OUT / "ghostty"],
                "xterm-node": [node, script, "xterm"], "xterm-bun": [bun, script, "xterm"]}
    if wasm:
        if not (wasm / "core.js").exists():
            raise SystemExit(f"{wasm} isn't an unpacked thrush package. Wasm/build.ts writes one to Wasm/out/package.")
        commands |= {"wasm-node": [node, script, wasm], "wasm-bun": [bun, script, wasm]}
    return commands


def run(command, workload, grid, warmups=WARMUPS, passes=PASSES, env=None):
    """Runs a core once and returns what it reports: each pass's time, its runtime, and its final screen or replay."""
    arguments = [str(argument) for argument in (*command, workload["path"], *grid, CHUNK, warmups, passes, HISTORY)]
    result = subprocess.run(arguments, capture_output=True, text=True, env=env)
    if result.returncode != 0:
        raise SystemExit(f"{' '.join(arguments)} failed:\n{result.stderr}")
    return json.loads(result.stdout)


def measure(commands, inputs, rounds):
    """Runs every core once per workload and grid in each round, in a freshly shuffled order, then counts what the
    native cores allocate. Returns a result for each workload and grid, with each core's runs, a run a round."""
    results = [{"workload": workload, "grid": grid, "runs": {core: [] for core in commands}, "allocations": {}}
               for workload in inputs for grid in GRIDS]
    order = random.Random(1)
    for index in range(rounds):
        started = time.monotonic()
        for result in results:
            for core in order.sample(list(commands), len(commands)):
                result["runs"][core].append(run(commands[core], result["workload"], result["grid"]))
        log(f"Round {index + 1}/{rounds} took {time.monotonic() - started:.0f} s, load {os.getloadavg()[0]:.0f}")
    log("Counting allocations")
    for result in results:
        for core in ("thrush", "ghostty"):
            counted = run(commands[core], result["workload"], result["grid"], 1, 1,
                          {**os.environ, "DYLD_INSERT_LIBRARIES": str(OUT / "allocations.dylib")})
            result["allocations"][core] = counted["passes"][0]["allocations"]
    return results


def screen(result, core):
    """A core's final screen. Trailing blanks and a cursor waiting to wrap are spelled differently by each core."""
    state = result["runs"][core][-1]["state"]
    row, column = state["cursor"]
    fields = {"cursor": [row, min(column, result["grid"][0] - 1)], "alternate": state["alternate"]}
    # libghostty-vt prunes history in whole pages, so its depth lands near the limit rather than on it.
    if core != "ghostty":
        fields["history"] = state["history"]
    return fields | {f"row {index}": text.rstrip(" ") for index, text in enumerate(state["rows"])}


def differences(result):
    """Where a core's final screen isn't xterm's under Node, or a WebAssembly core's replay isn't ThrushCore's."""
    for core, runs in result["runs"].items():
        if core.startswith("wasm"):
            actual, expected = ({"replay": run["replay"]} for run in (runs[-1], result["runs"]["thrush"][-1]))
        else:
            actual, expected = screen(result, core), screen(result, "xterm-node")
        yield from (f"{core}'s {field} is {value!r}, not {expected[field]!r}" for field, value in actual.items()
                    if value != expected[field])


def times(result, core):
    """The median time of each round's passes, in nanoseconds."""
    return [median(sample["wall"] for sample in run["passes"]) for run in result["runs"][core]]


def rate(result, core):
    """The core's MiB/s, from the median of every pass."""
    wall = median(sample["wall"] for run in result["runs"][core] for sample in run["passes"])
    return result["workload"]["bytes"] / (1 << 20) / (wall / 1e9)


def speedup(result, fast, slow):
    """How many times faster `fast` ran than `slow`: the median round, then the range. A round runs the cores back to
    back, so pairing them within it cancels its load."""
    paired = [theirs / ours for theirs, ours in zip(times(result, slow), times(result, fast))]
    return f"{median(paired):.2f}× ({min(paired):.2f}–{max(paired):.2f})"


def table(header, rows, names=1):
    """A Markdown table whose first columns are `names` and the rest numbers."""
    rules = ["---"] * names + ["---:"] * (len(header) - names)
    return "\n".join(f"| {' | '.join(map(str, row))} |" for row in (header, rules, *rows))


def tables(results):
    """The tables comparison.md has under Results, WebAssembly and Allocations."""
    def condition(result):
        return result["workload"]["name"], "{} × {}".format(*result["grid"])

    def row(result):
        xterm = max(("xterm-node", "xterm-bun"), key=lambda core: rate(result, core))
        return [*condition(result), f"{rate(result, 'thrush'):.0f}", f"{rate(result, 'ghostty'):.0f}",
                f"{rate(result, xterm):.0f} ({xterm.removeprefix('xterm-').capitalize()})",
                speedup(result, "thrush", "ghostty"), speedup(result, "thrush", xterm)]

    yield table(["Workload", "Grid", "Thrush MiB/s", "libghostty-vt MiB/s", "xterm MiB/s", "Thrush ÷ libghostty-vt",
                 "Thrush ÷ xterm"], map(row, results), names=2)
    if "wasm-node" in results[0]["runs"]:
        yield table(["Workload", "Grid", "Node MiB/s", "Bun MiB/s", "Node ÷ xterm", "Bun ÷ xterm", "Native ÷ Node",
                     "Native ÷ Bun"],
                    ([*condition(result), *(f"{rate(result, core):.0f}" for core in ("wasm-node", "wasm-bun")),
                      *(speedup(result, f"wasm-{runtime}", f"xterm-{runtime}") for runtime in ("node", "bun")),
                      *(speedup(result, "thrush", f"wasm-{runtime}") for runtime in ("node", "bun"))]
                     for result in results), names=2)
    # Each workload's results come together, one for each grid.
    grids = ["{} × {}".format(*grid) for grid in GRIDS]
    yield table(["Workload", *(f"Thrush {grid}" for grid in grids), *(f"libghostty-vt {grid}" for grid in grids)],
                ([small["workload"]["name"], *(f"{result['allocations'][core]:,}" for core in ("thrush", "ghostty")
                                               for result in (small, large))]
                 for small, large in zip(results[::2], results[1::2])))


def environment():
    def output(*command):
        return subprocess.run(command, capture_output=True, text=True, cwd=ROOT).stdout.strip()

    return {"commit": output("git", "rev-parse", "HEAD"), "dirty": bool(output("git", "status", "--porcelain")),
            "processor": output("sysctl", "-n", "machdep.cpu.brand_string"), "cores": os.cpu_count(),
            "macOS": platform.mac_ver()[0], "swift": output("swift", "--version").partition("\n")[0]}


def write_report(name, **report):
    """Writes what a run measured, with when, where and at which commit, whose files pin every core's version."""
    path = ROOT / ".build" / "benchmarks" / f"{name}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    report = {"recordedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"), "environment": environment()} | report
    path.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    print(f"Report {path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.partition("\n\n")[0])
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--workloads", help="comma-separated subset of workloads")
    parser.add_argument("--wasm", type=Path, help="an unpacked thrush package, such as Wasm/out/package")
    options = parser.parse_args()
    commands = build(options.wasm and options.wasm.resolve())
    inputs = workloads.write(OUT / "workloads")
    if options.workloads:
        inputs = [workload for workload in inputs if workload["name"] in options.workloads.split(",")]
        if not inputs:
            parser.error(f"--workloads takes some of {','.join(workloads.WORKLOADS)}")
    before = os.getloadavg()
    results = measure(commands, inputs, options.rounds)
    print("\n\n".join(tables(results)) + "\n")
    for result in results:
        result["differences"] = list(differences(result))
        if found := result["differences"]:
            print(f"{result['workload']['name']} at {result['grid']} differs in {len(found)} places: {found[0]}")
        for runs in result["runs"].values():
            for measured in runs:
                measured.pop("state", None)
    write_report("comparison", load={"before": before, "after": os.getloadavg()}, results=results)


if __name__ == "__main__":
    main()
