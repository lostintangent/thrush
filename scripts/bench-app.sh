#!/bin/bash
# Measure Thrush for Mac against the bars in docs/app/README.md. The run builds the app with its benchmark, copies it
# under a bundle ID of its own, with its own server, folder and defaults, so it never touches the workspace or login
# item of a Thrush someone is using, and plays every motion in design.md at real speed while the app times its own
# frames. Then it fills the window with 20 tabs of a build's output and measures their memory, the app at rest, and a
# build streaming in a tab shown and then hidden. Last it opens the app again and times how soon it restores them.
#
#   scripts/bench-app.sh               build, play the motion run and report each motion against the 8.3 ms bar
#   scripts/bench-app.sh --no-build    use the app the last build left in .build/benchmark/mac
#
# The app prints each motion's name and wall-clock start as it plays, so a recording of the window can find its frames.
# The report lands in .build/benchmarks/app.json. Launch arguments after `--` reach the app, such as
# `-NSRequiresAquaSystemAppearance YES` for Light or `-reduceMotion YES`.
set -euo pipefail
# The app knows its server by the path its process runs from, which has no symbolic links, so the copy's path has none
# either, as a checkout under /tmp would. Otherwise the app starts a second server that outlives the run.
cd -P "$(dirname "$0")/.."
build=true
if [[ "${1:-}" == --no-build ]]; then build=false; shift; fi
if [[ "${1:-}" == -- ]]; then shift; fi
forms=("$@")

if $build; then scripts/build-app.sh benchmark mac >/dev/null; fi
id=dev.thrush.desktop.benchmark
bench="$PWD/.build/app-benchmark"
copy="$bench/Thrush.app"
executable="$copy/Contents/MacOS/Thrush"
folder="$HOME/Library/Application Support/$id"
reports="$PWD/.build/benchmarks"
mkdir -p "$reports"

# Every checkout's copy shares the bundle ID's folder, defaults and saved state, and two runs at once would also time
# each other's frames, so a run waits for the one playing to finish. A run that died leaves its lock to the next.
lock="/tmp/$id.lock"
until mkdir "$lock" 2>/dev/null; do
    holder=$(cat "$lock/process" 2>/dev/null || true)
    if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then rm -rf "$lock"; continue; fi
    if [[ -z "${waiting:-}" ]]; then echo "Waiting for another run of the app's benchmark to finish."; waiting=true; fi
    sleep 1
done
echo $$ >"$lock/process"
trap 'rm -rf "$lock"' EXIT

rm -rf "$bench" && mkdir -p "$bench"
cp -R .build/benchmark/mac/Thrush.app "$copy"
# Without its login item the copy can't register one, and it starts its server itself if the run's server ends.
rm -rf "$copy/Contents/Library/LaunchAgents"
plutil -replace CFBundleIdentifier -string "$id" "$copy/Contents/Info.plist"
codesign --remove-signature "$copy"
codesign --sign - --options runtime --entitlements App/Thrush.entitlements "$copy"

server=
clean() {
    if [[ -n "$server" ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    rm -rf "$folder" "$HOME/Library/Saved Application State/$id.savedState"
    defaults delete "$id" >/dev/null 2>&1 || true
}
trap 'clean; rm -rf "$lock"' EXIT
clean

# The run's own server, which the app finds through the address it writes, as it finds the login item's.
"$executable" --server </dev/null >"$bench/server.log" 2>&1 &
server=$!
for _ in $(seq 100); do
    if [[ -f "$folder/Server.json" ]] && grep -q "\"process\":$server" "$folder/Server.json"; then break; fi
    sleep 0.05
done
grep -q "\"process\":$server" "$folder/Server.json" || { echo "The benchmark's server didn't start." >&2; exit 1; }

# A build's log of 10,100 colored lines under 80 columns, enough to fill each tab's 10,000 rows of history, and a
# script that streams it at about 1,000 lines a second, in batches of 10 as a build's jobs finish.
mkdir -p "$bench/build"
python3 - "$bench/build" <<'LOG'
import sys
from pathlib import Path

folder = Path(sys.argv[1])
modules = ["Parser", "Terminal", "Screen", "Viewport", "Renderer", "Session", "Input", "Replay"]
lines = []
for n in range(10_100):
    module, file = modules[n % len(modules)], f"File{n % 97}.swift"
    if n % 10 == 7:
        lines.append(f"\033[1mSources/{module}/{file}:{n % 400 + 1}:{n % 60 + 1}: \033[35mwarning:\033[0m\033[1m "
                     f"'v{n % 9}' was never used\033[0m")
    else:
        lines.append(f"[{n * 100 // 10_100:3}%] \033[32mCompiling {module} {file}\033[0m")
(folder / "build.log").write_text("\n".join(lines) + "\n")
(folder / "stream.py").write_text("""import sys, time
lines = open(sys.argv[1], "rb").read().splitlines(keepends=True)
start = 0
try:
    while True:
        sys.stdout.buffer.write(b"".join(lines[start:start + 10]))
        sys.stdout.buffer.flush()
        start = (start + 10) % len(lines)
        time.sleep(0.01)
except KeyboardInterrupt:
    pass
""")
LOG

echo "Playing the motion run. Each motion's name and start follow."
load=$(sysctl -n vm.loadavg)
"$executable" --motion-run "$bench/motions.json" --build "$bench/build" ${forms[@]+"${forms[@]}"} </dev/null
echo "Launching again to restore the build's tabs."
"$executable" --launch-run "$bench/launch.json" ${forms[@]+"${forms[@]}"} </dev/null

python3 - "$bench/motions.json" "$bench/launch.json" "$reports/app.json" "$load" <<'PY'
import json
import os
import platform
import subprocess
import sys
from pathlib import Path

source, launch, destination, load = sys.argv[1:]
report = json.loads(Path(source).read_text())
report["launch"] = json.loads(Path(launch).read_text())
output = lambda *command: subprocess.run(command, capture_output=True, text=True).stdout.strip()
before, after = float(load.strip("{} ").split()[0]), os.getloadavg()[0]
report["environment"] = {
    "commit": output("git", "rev-parse", "HEAD"),
    "worktreeDirty": bool(output("git", "status", "--porcelain")),
    "processor": output("sysctl", "-n", "machdep.cpu.brand_string"),
    "coreCount": os.cpu_count(),
    "os": platform.mac_ver()[0],
    "loadAverage": {"before": before, "after": after},
}
budget = 1000 / 120
print(f"\nFrames at {1000 / report['frameInterval']:.0f} Hz. Each frame's main-thread work stays under {budget:.1f} ms, "
      "and the display shows no frame twice.\nWork is the main thread's processor time, awake is its wall time, and "
      "other is the processor time of the app's other threads, in ms. The one-minute load average was "
      f"{before:.0f} before the run and {after:.0f} after.\n")
print(f"{'Motion':<16} {'Frames':>6} {'Missed':>6}  {'Work p95':>8} {'max':>6}  {'Awake p95':>9} {'max':>6}  "
      f"{'Other p95':>9} {'max':>6}")
met = True
for moment in report["moments"]:
    work, awake, other = moment["work"], moment["awake"], moment["otherThreads"]
    ok = work["maximum"] < budget and moment["missedFrames"] == 0
    met &= ok
    print(f"{moment['name']:<16} {moment['frames']:>6} {moment['missedFrames']:>6}  {work['p95']:>8.2f} "
          f"{work['maximum']:>6.2f}  {awake['p95']:>9.2f} {awake['maximum']:>6.2f}  {other['p95']:>9.2f} "
          f"{other['maximum']:>6.2f}{'' if ok else '  over'}")
print("\nEvery motion meets the bar." if met else "\nSome motions miss the bar.")
if build := report.get("build"):
    memory = build["appMemory"] < 250 and build["serverMemory"] < 250
    hidden = build["hiddenStream"] < build["shownStream"]
    print(f"\n{build['tabs']} tabs of a build at {build['columns']} columns, each with 10,000 rows of history, take "
          f"{build['appMemory']:.0f} MiB in the app and {build['serverMemory']:.0f} MiB in its server, against 250 MiB "
          f"each.{'' if memory else '  over'}\nAt rest the app uses {build['idleWork']:.2f} ms of processor time a "
          f"second, and its main thread woke {build['idleWakes']} times in 5 s, "
          f"{'with the cursor blinking' if build['idleBlinks'] else 'with no cursor blinking'}"
          f". With nothing taking typing it uses {build['steadyWork']:.2f} ms and woke {build['steadyWakes']} times.\n"
          f"A build streaming about 1,000 lines a second costs it {build['shownStream']:.0f} ms of processor time a second "
          f"shown and {build['hiddenStream']:.0f} ms hidden.{'' if hidden else '  over'}")
launch = report["launch"]
steps = [launch.get(name) for name in ("window", "keys", "restored")]
fast = all(step is not None and step["wall"] < bar for step, bar in zip(steps, (300, 500, 1000)))
print(f"\nLaunched again with its {launch['tabs']} tabs, the app showed its window, its shell took keys and every tab "
      "was restored at these times after its process started, against 300, 500 and 1,000 ms. Work is the processor "
      f"time all its threads used by then.{'' if fast else '  over'}")
for name, step in zip(("Window", "Keys", "Restored"), steps):
    print(f"{name:<10} " + ("never" if step is None else f"{step['wall']:>6.0f} ms, work {step['work']:>5.0f} ms"))
Path(destination).write_text(json.dumps(report, indent=2) + "\n")
for failure in report["failures"]:
    print(f"The run's moment didn't happen, so its frames measure something else: {failure}", file=sys.stderr)
sys.exit(1 if report["failures"] else 0)
PY
