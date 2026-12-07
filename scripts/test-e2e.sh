#!/bin/bash
# Runs one end-to-end test in the packaged end-to-end test app, on this Mac or a fresh iPhone Duo
# simulator, and keeps its captures and logs in .build/e2e/results/PLATFORM-TEST. Options after the
# test go to its runner, such as --appearance light.
#   scripts/test-e2e.sh mac window-lifecycle|links|echo
#   scripts/test-e2e.sh app TEST
#   scripts/test-e2e.sh iphone interactions|links|SCREEN
#   scripts/test-e2e.sh live mac|simulator
# An iPhone SCREEN is a recorded screen to capture alone, such as editor. An app TEST is one of Thrush for Mac's UI
# tests, named for its file in App/Tests/UITests, so WorkspaceTests.swift is workspace.
# A live test drives the shell, Vim and Codex workflows through real programs, and the Mac's echo check types into
# them, so both need Homebrew's Bash, and they fetch the pinned Codex once.
set -euo pipefail
source "$(dirname "$0")/heavy-lock.sh"
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
usage="Usage: scripts/test-e2e.sh mac|iphone|live|app TEST [OPTIONS...]"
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

# Sets $bash to Homebrew's Bash and fetches Codex, for the checks that run real programs.
programs() {
    bash="$(brew --prefix 2>/dev/null || echo /opt/homebrew)/bin/bash"
    [[ -x "$bash" ]] || { echo "Live tests need Bash with bracketed paste. Run brew install bash." >&2; exit 1; }
    export LIBDISPATCH_COOPERATIVE_POOL_STRICT=1
    fetch_codex
}

case "$platform $test" in
    "mac window-lifecycle") run=(python3 -B Tests/E2E/mac/window-lifecycle.py) ;;
    "mac echo")
        programs
        run=(python3 -B Tests/E2E/mac/echo.py --bash "$bash" --codex-bin "$PWD/$codex_dir/codex") ;;
    "mac links") run=(python3 -B Tests/E2E/mac/ui-test.py "$test") ;;
    "app "*) run=(python3 -B Tests/E2E/mac/ui-test.py --app "$test") ;;
    "iphone interactions") run=(python3 -B Tests/E2E/iphone/interactions.py) ;;
    "iphone links") run=(python3 -B Tests/E2E/iphone/interactions.py --links-only) ;;
    "iphone bar") run=(python3 -B Tests/E2E/iphone/interactions.py --bar) ;;
    "iphone "*) run=(python3 -B Tests/E2E/iphone/simulator.py --test "$test") ;;
    "live mac" | "live simulator")
        programs
        run=(python3 -B Tests/E2E/launch.py --platform "$test" --bash "$bash" --codex-bin "$PWD/$codex_dir/codex") ;;
    *) echo "$usage" >&2; exit 2 ;;
esac

out="$PWD/.build/e2e/results/$platform-$test"
rm -rf "$out"
mkdir -p "$out"
"${run[@]}" --output "$out" "$@"
