#!/bin/bash
# Runs one end-to-end test in the packaged end-to-end test app, on this Mac or a fresh iPhone Duo
# simulator, and keeps its captures and logs in .build/e2e/results/PLATFORM-TEST. Options after the
# test go to its runner, such as --appearance light.
#   scripts/test-e2e.sh mac window-lifecycle|voiceover|links|spinners|text-blink|program-colors|appearance-reports|benchmark
#   scripts/test-e2e.sh iphone rendering|interactions|links|swipes|benchmark|TEST
#   scripts/test-e2e.sh live mac|simulator
# An iPhone TEST is a registered test that the rendering run captures alone, such as cursor-spinners.
# A live test drives the shell, Vim and Codex workflows through real programs, so it needs Homebrew's Bash,
# and it fetches the pinned Codex once. appearance-reports needs Neovim on the PATH.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
usage="Usage: scripts/test-e2e.sh mac|iphone|live TEST [OPTIONS...]"
[[ $# -ge 2 ]] || { echo "$usage" >&2; exit 2; }
platform=$1 test=$2
shift 2

# Fetches Codex 0.166.0 into $codex_dir once, checked against its release's SHA-256 digests. Call it as a
# plain command, since bash ignores set -e inside a command substitution.
codex_dir=.build/e2e/codex-0.166.0
fetch_codex() {
    local dir=$codex_dir target cli host
    case "$(uname -m)" in
        arm64) target=aarch64-apple-darwin
            cli=c48824462fc57681eafb0925d97b11b589010475613904f570b42fea53e240d5
            host=7abd50fe5f033495a7b693c45fb82dc57093a18f1c4ba3e8043577de46c5c7c5 ;;
        x86_64) target=x86_64-apple-darwin
            cli=db0c38713c36199b12e7c8d1629386c35a4ce8f99e1c9ce72f1725a74df67b57
            host=b35c775d5e5f8d60d05e0de7154e5bbbf320b6d0e28a3237d42cc8a742ccaf65 ;;
    esac
    if [[ ! -x "$dir/codex" ]]; then
        rm -rf "$dir" && mkdir -p "$dir/release"
        for pair in "codex $cli" "codex-code-mode-host $host"; do
            set -- $pair
            curl --fail --silent --show-error --location --retry 3 -o "$dir/$1.tar.gz" \
                "https://github.com/openai/codex/releases/download/rust-v0.166.0/$1-$target.tar.gz"
            echo "$2  $dir/$1.tar.gz" | shasum -a 256 --check --quiet >&2
            tar -xzf "$dir/$1.tar.gz" -C "$dir/release"
        done
        # Codex runs its code-mode host from beside its own executable, and warns on screen without it.
        mv "$dir/release/codex-code-mode-host-$target" "$dir/codex-code-mode-host"
        mv "$dir/release/codex-$target" "$dir/codex"
        rm -rf "$dir/release" "$dir"/*.tar.gz
    fi
    test "$("$dir/codex" --version)" = "codex-cli 0.166.0"
}

case "$platform $test" in
    "mac window-lifecycle") run=(python3 -B Tests/E2E/mac/window-lifecycle.py --sample-server) ;;
    "mac voiceover" | "mac links") run=(python3 -B Tests/E2E/mac/ui-test.py "$test") ;;
    # A disposable hosted Mac first selects normal motion, which a person's own Mac keeps as they set it.
    "mac spinners") run=(python3 -B Tests/E2E/mac/spinners.py ${CI:+--prepare-hosted-motion}) ;;
    "mac text-blink" | "mac program-colors" | "mac appearance-reports") run=(python3 -B "Tests/E2E/mac/$test.py") ;;
    "mac benchmark") run=(scripts/benchmark-app.sh mac) ;;
    "iphone rendering") run=(python3 -B Tests/E2E/iphone/simulator.py) ;;
    "iphone interactions") run=(python3 -B Tests/E2E/iphone/interactions.py) ;;
    "iphone links" | "iphone swipes") run=(python3 -B Tests/E2E/iphone/interactions.py "--$test-only") ;;
    "iphone benchmark") run=(scripts/benchmark-app.sh simulator) ;;
    "iphone "*) run=(python3 -B Tests/E2E/iphone/simulator.py --test "$test") ;;
    "live mac" | "live simulator")
        bash="$(brew --prefix 2>/dev/null || echo /opt/homebrew)/bin/bash"
        [[ -x "$bash" ]] || { echo "Live tests need Bash with bracketed paste. Run brew install bash." >&2; exit 1; }
        export LIBDISPATCH_COOPERATIVE_POOL_STRICT=1
        fetch_codex
        run=(python3 -B Tests/E2E/launch.py --platform "$test" --bash "$bash" --codex-bin "$PWD/$codex_dir/codex") ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

out="$PWD/.build/e2e/results/$platform-$test"
run_test() {
    rm -rf "$out"
    mkdir -p "$out"
    if [[ $test == benchmark ]]; then
        "${run[@]}" "$out" "$@"
    else
        "${run[@]}" --output "$out" "$@"
    fi
}
status=0
run_test "$@" || status=$?

# SimLaunchHost, the Mac process that runs every booted phone, can crash when the Mac unmounts a runtime disk
# image under it (Apple's 191574717). When a phone test's runner finds that the crash shut its phone down before
# any of its failures, it says so in checks.json, and the test runs once more on a fresh phone after the Mac
# answers again. The first attempt stays in first-attempt, and checks.json names the retry and the first attempt's
# failures.
if (( status )) && [[ -f "$out/checks.json" ]] && [[ "$(jq -r '.hostCrash.isTheFailure // false' "$out/checks.json")" == true ]]; then
    first="$out.first-attempt"
    rm -rf "$first"
    mv "$out" "$first"
    waited=$(python3 -B -c 'import sys; sys.path.insert(0, "Tests/E2E"); import harness
try:
    print(round(harness.await_host()))
except harness.HostSilent as error:
    sys.exit(str(error))')
    retry="$(jq -r .hostCrash.report "$first/checks.json") So the test ran again on a fresh phone (the host answered after $waited s). The first attempt is in first-attempt."
    echo "Retrying after the simulator failed: $retry"
    status=0
    run_test "$@" || status=$?
    mv "$first" "$out/first-attempt"
    [[ -f "$out/checks.json" ]] || echo '{}' > "$out/checks.json"
    jq --arg retry "$retry" --slurpfile first "$out/first-attempt/checks.json" '
        .retries = [$retry] + [$first[0].retries[]? | "first attempt: " + .] + (.retries // [])
        | .firstAttempt = ($first[0] | {firstFailure, failures} | with_entries(select(.value != null)))' \
        "$out/checks.json" > "$out/checks.json.new"
    mv "$out/checks.json.new" "$out/checks.json"
fi
exit $status
