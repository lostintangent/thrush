#!/bin/bash
# Measure Thrush for Mac against the bars in docs/app/README.md. The run builds the app, copies it under a bundle ID of
# its own, with its own server, folder and defaults, so it never touches the workspace or login item of a Thrush
# someone is using, and plays every motion in design.md at real speed while the app times its own frames.
#
#   scripts/bench-app.sh               build, play the motion run and report each motion against the 8.3 ms bar
#   scripts/bench-app.sh --no-build    use the app the last build left in .build/app/mac
#
# The app prints each motion's name and wall-clock start as it plays, so a recording of the window can find its frames.
# The report lands in .build/benchmarks/app.json. Launch arguments after `--` reach the app, such as
# `-NSRequiresAquaSystemAppearance YES` for Light or `-reduceMotion YES`.
set -euo pipefail
cd "$(dirname "$0")/.."
build=true
if [[ "${1:-}" == --no-build ]]; then build=false; shift; fi
if [[ "${1:-}" == -- ]]; then shift; fi
forms=("$@")

if $build; then scripts/build-app.sh app mac >/dev/null; fi
id=dev.thrush.desktop.benchmark
bench="$PWD/.build/app-benchmark"
copy="$bench/Thrush.app"
executable="$copy/Contents/MacOS/Thrush"
folder="$HOME/Library/Application Support/$id"
reports="$PWD/.build/benchmarks"
mkdir -p "$reports"

rm -rf "$bench" && mkdir -p "$bench"
cp -R .build/app/mac/Thrush.app "$copy"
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
trap clean EXIT
clean

# The run's own server, which the app finds through the address it writes, as it finds the login item's.
"$executable" --server </dev/null >"$bench/server.log" 2>&1 &
server=$!
for _ in $(seq 100); do
    if [[ -f "$folder/Server.json" ]] && grep -q "\"process\":$server" "$folder/Server.json"; then break; fi
    sleep 0.05
done
grep -q "\"process\":$server" "$folder/Server.json" || { echo "The benchmark's server didn't start." >&2; exit 1; }

echo "Playing the motion run. Each motion's name and start follow."
load=$(sysctl -n vm.loadavg)
"$executable" --motion-run "$bench/motions.json" ${forms[@]+"${forms[@]}"} </dev/null

python3 - "$bench/motions.json" "$reports/app.json" "$load" <<'PY'
import json
import os
import platform
import subprocess
import sys
from pathlib import Path

source, destination, load = sys.argv[1:]
report = json.loads(Path(source).read_text())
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
Path(destination).write_text(json.dumps(report, indent=2) + "\n")
for failure in report["failures"]:
    print(f"The run's moment didn't happen, so its frames measure something else: {failure}", file=sys.stderr)
sys.exit(1 if report["failures"] else 0)
PY
