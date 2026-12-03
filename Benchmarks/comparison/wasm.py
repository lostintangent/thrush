#!/usr/bin/env python3
"""Measure ThrushCore built for WebAssembly against @xterm/headless and native ThrushCore.

The thrush package runs each comparison workload through its Terminal.write under Node (V8) and
Bun (JavaScriptCore), beside @xterm/headless in the same two runtimes and native ThrushCore. Rounds
interleave the cores in a shuffled order. Each run warms up for 30 passes, not run.py's 3, because V8 and
JavaScriptCore still run part of the module in their baseline tiers after 3, and a web client's terminal
lives long enough to reach their optimizing ones. Native ThrushCore's screen must match @xterm/headless
under Node, as in run.py, and each WebAssembly run must end on native ThrushCore's replay, byte for byte.

Usage: python3 Benchmarks/comparison/wasm.py --package DIR --native ROOT [--rounds 5] [--profile]

PACKAGE is an unpacked thrush package. ROOT is a checkout of the revision the package was built from,
where `swift build -c release --product ThrushBench` and, in Wasm, `swift build -c release --product
NativeReplay --scratch-path .build/native` have run.
"""

import argparse
import base64
import gzip
import hashlib
import json
import os
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run  # noqa: E402
import workloads  # noqa: E402

HERE = run.HERE
STARTUPS = 15
WARMUPS = 30
PASSES = 5


def commands(package, native, profile):
    node, bun = run.find_node(), shutil.which("bun")
    wasm, xterm = str(HERE / "wasm.mjs"), str(HERE / "xterm.mjs")
    cores = {
        "thrush": [str(native / ".build" / "release" / "ThrushBench"), "--workload"],
        "wasm-node": [node, wasm, str(package), "write"],
        "wasm-bun": [bun, wasm, str(package), "write"],
        "xterm-node": [node, xterm],
        "xterm-bun": [bun, xterm],
    }
    if profile:
        cores["copy-node"] = [node, wasm, str(package), "copy"]
        cores["copy-bun"] = [bun, wasm, str(package), "copy"]
    return cores, node, bun


def native_replays(native, inputs):
    """Native ThrushCore's replay after each workload, written in one piece."""
    tool = native / "Wasm" / ".build" / "native" / "release" / "NativeReplay"
    replays = {}
    with tempfile.TemporaryDirectory() as directory:
        for workload in inputs:
            data = base64.b64encode(Path(workload["path"]).read_bytes()).decode()
            for grid in run.GRIDS:
                capture = Path(directory) / f"{workload['name']}-{grid[0]}x{grid[1]}.json"
                capture.write_text(json.dumps({"columns": grid[0], "rows": grid[1], "events": [{"bytes": data}]}))
                out = subprocess.run([tool, capture], capture_output=True, check=True).stdout
                # The tool prints the reply and then the replay, each after its length.
                reply = int.from_bytes(out[:4], "little")
                start = 4 + reply + 4
                replay = out[start:start + int.from_bytes(out[4 + reply:start], "little")]
                replays[(workload["name"], grid)] = {"bytes": len(replay),
                                                     "sha256": hashlib.sha256(replay).hexdigest()}
    return replays


def startup(node, bun, package):
    results = {}
    for name, runtime in (("node", node), ("bun", bun)):
        runs = []
        for _ in range(STARTUPS):
            out = subprocess.run([runtime, HERE / "wasm.mjs", package, "startup"], capture_output=True, text=True,
                                 check=True).stdout
            runs.append(json.loads(out))
        median = lambda key, part=None: statistics.median(  # noqa: E731
            (run_["parts"][key] if part else run_[key]) for run_ in runs)
        results[name] = {
            "runtime": runs[0]["runtime"], "runs": STARTUPS,
            "medianTotalNanoseconds": median("totalNanoseconds"),
            "medianImportNanoseconds": median("importNanoseconds"),
            "medianFirstTerminalNanoseconds": median("firstTerminalNanoseconds"),
            "medianDecodeNanoseconds": median("decodeNanoseconds", True),
            "medianCompileNanoseconds": median("compileNanoseconds", True),
            "medianInstantiateNanoseconds": median("instantiateNanoseconds", True),
        }
    return results


def sizes(package):
    text = (package / "module.js").read_text()
    module = base64.b64decode(text.split('"')[1])
    found = {"moduleBytes": len(module), "moduleGzipBytes": len(gzip.compress(module, 9)),
             "moduleJSBytes": len(text.encode()), "moduleJSGzipBytes": len(gzip.compress(text.encode(), 9))}
    if shutil.which("brotli"):
        found["moduleBrotliBytes"] = len(subprocess.run(["brotli", "-c", "-q", "11"], input=module,
                                                        capture_output=True, check=True).stdout)
    xterm = run.REFERENCE / "node_modules" / "@xterm" / "xterm" / "lib" / "xterm.js"
    if xterm.exists():
        data = xterm.read_bytes()
        found["xtermJSBytes"], found["xtermJSGzipBytes"] = len(data), len(gzip.compress(data, 9))
    return found


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--package", type=Path, required=True)
    parser.add_argument("--native", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--workloads", help="comma-separated subset of workloads")
    parser.add_argument("--profile", action="store_true", help="also time copying each chunk in alone")
    parser.add_argument("--output", type=Path, default=run.ROOT / ".build" / "benchmarks" / "wasm.json")
    options = parser.parse_args()
    package, native = options.package.resolve(), options.native.resolve()

    subprocess.run([shutil.which("bun"), "install", "--cwd", run.REFERENCE, "--frozen-lockfile", "--silent"],
                   check=True)
    cores, node, bun = commands(package, native, options.profile)
    inputs = workloads.write(run.ROOT / ".build" / "comparison" / "workloads")
    if options.workloads:
        inputs = [workload for workload in inputs if workload["name"] in options.workloads.split(",")]

    before = run.environment()
    samples, states, replays, runtimes = {}, {}, {}, {}
    order = random.Random(1)
    for round_index in range(options.rounds):
        started = time.monotonic()
        for workload in inputs:
            for grid in run.GRIDS:
                key = (workload["name"], grid)
                names = list(cores)
                order.shuffle(names)
                for core in names:
                    result = run.run_core(cores[core], workload["path"], grid, WARMUPS, PASSES)
                    samples.setdefault(key, {}).setdefault(core, []).append(result["passes"])
                    if "state" in result:
                        states.setdefault(key, {})[core] = result["state"]
                    if "replay" in result and not core.startswith("copy"):
                        replays.setdefault(key, {})[core] = result["replay"]
                    if "runtime" in result:
                        runtimes[core] = result["runtime"]
        run.log(f"Round {round_index + 1}/{options.rounds} took {time.monotonic() - started:.0f} s, "
                f"load {os.getloadavg()[0]:.0f}")

    run.log("Replaying natively")
    expected = native_replays(native, inputs)
    run.log("Timing startup")
    started = startup(node, bun, package)

    results = []
    for workload in inputs:
        for grid in run.GRIDS:
            key = (workload["name"], grid)
            rates, rounds = {}, {}
            for core, runs_ in samples[key].items():
                wall = [sample["wall"] for passes in runs_ for sample in passes]
                rates[core] = workload["bytes"] / (1 << 20) / (statistics.median(wall) / 1e9)
                rounds[core] = [statistics.median(sample["wall"] for sample in passes) for passes in runs_]

            def paired(slow, fast):
                ratios = [a / b for a, b in zip(rounds[slow], rounds[fast])]
                return {"median": statistics.median(ratios), "roundRange": [min(ratios), max(ratios)]}

            differences = run.compare(states[key], grid[0])
            for core, replay in replays[key].items():
                if replay != expected[key]:
                    differences[core] = [{"field": "replay", "expected": expected[key], "actual": replay}]
            entry = {"workload": workload["name"], "columns": grid[0], "rows": grid[1],
                     "mibPerSecond": rates,
                     "speedup": {"wasmOverXtermNode": paired("xterm-node", "wasm-node"),
                                 "wasmOverXtermBun": paired("xterm-bun", "wasm-bun"),
                                 "nativeOverWasmNode": paired("wasm-node", "thrush"),
                                 "nativeOverWasmBun": paired("wasm-bun", "thrush")},
                     "replayBytes": expected[key]["bytes"], "differences": differences}
            if options.profile:
                entry["copyShare"] = {engine: statistics.median(
                    c / w for c, w in zip(rounds[f"copy-{engine}"], rounds[f"wasm-{engine}"]))
                    for engine in ("node", "bun")}
            results.append(entry)

    report = {
        "schemaVersion": 1,
        "recordedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "environment": before, "environmentAfter": run.environment(),
        "method": {"rounds": options.rounds, "warmupsPerRun": WARMUPS, "passesPerRun": PASSES,
                   "chunkBytes": run.CHUNK, "historyRows": run.HISTORY},
        "package": str(package), "native": str(native), "runtimes": runtimes,
        "sizes": sizes(package), "startup": started, "results": results,
    }
    options.output.parent.mkdir(parents=True, exist_ok=True)
    options.output.write_text(json.dumps(report, indent=2) + "\n")

    print("| Workload | Grid | Native | Wasm V8 | Wasm JSC | xterm V8 | xterm JSC | Wasm/xterm V8 | Wasm/xterm JSC "
          "| Native/Wasm V8 | Native/Wasm JSC | Screens |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |")
    for entry in results:
        r, s = entry["mibPerSecond"], entry["speedup"]
        screens = "match" if not entry["differences"] else "differ: " + ", ".join(sorted(entry["differences"]))
        print(f"| {entry['workload']} | {entry['columns']}×{entry['rows']} | {r['thrush']:.0f} | {r['wasm-node']:.0f} "
              f"| {r['wasm-bun']:.0f} | {r['xterm-node']:.0f} | {r['xterm-bun']:.0f} "
              f"| {s['wasmOverXtermNode']['median']:.2f}× | {s['wasmOverXtermBun']['median']:.2f}× "
              f"| {s['nativeOverWasmNode']['median']:.2f}× | {s['nativeOverWasmBun']['median']:.2f}× | {screens} |")
    for entry in results:
        for core, found in entry["differences"].items():
            print(f"{entry['workload']} {entry['columns']}×{entry['rows']} {core}: {found[0]}")
    print(json.dumps({"sizes": report["sizes"], "startup": started}, indent=2))
    print(f"Report {options.output}")


if __name__ == "__main__":
    main()
