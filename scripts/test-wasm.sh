#!/bin/bash
# Builds the thrush package and checks it. Its TypeScript must be formatted, lint clean and type-check. Through
# every program capture, both WebAssembly modules return the same replies as native ThrushCore, the core's module
# the same replays and the view's the same drawings, byte for byte. The packed tarball then installs, type-checks
# and runs under Bun, under Node 22.18 or later and as a Bun-compiled binary. Wasm/build.ts lists what the build
# needs, and the native build uses the swift on the PATH.
set -euo pipefail
cd "$(dirname "$0")/../Wasm"
bun build.ts
# test/package.ts imports the packed package, so it's type-checked once that installs below.
bun fmt --check src test build.ts
bun lint src test build.ts
bun check
swift build -c release --product NativeReplay --scratch-path .build/native
bun test/identity.mjs .build/native/release/NativeReplay

project=$(mktemp -d)
trap 'rm -rf "$project"' EXIT
cp test/package.ts "$project"
tarball="$PWD/out/thrush-wasm.tgz"
cd "$project"
echo '{ "type": "module" }' > package.json
echo '{ "compilerOptions": { "strict": true, "lib": ["es2022", "dom"] } }' > tsconfig.json
bun add "$tarball"
bun package.ts
node package.ts
bun build package.ts --check --compile --outfile package
rm -rf node_modules
./package
