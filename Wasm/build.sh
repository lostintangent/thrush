#!/bin/bash
# Builds out/thrush-wasm.tgz, the thrush package: ThrushCore in Embedded Swift for WebAssembly, behind
# the TypeScript in src, which Bun bundles. It needs the swift.org Swift 6.4.2 toolchain with its Wasm SDK,
# binaryen's wasm-opt and Bun. SWIFT names that toolchain's swift when another comes first on the PATH, as
# Xcode's does, and SWIFT_SDKS the directory its SDKs are in when it isn't the default. VERSION sets
# the package's version, which a release takes from its tag.
set -euo pipefail
cd "$(dirname "$0")"
swift=${SWIFT:-swift}
version=${VERSION:-0.0.0}
if ! "$swift" --version 2>&1 | grep -q 'Swift version 6\.4\.2 '; then
    echo "Build the thrush package with the swift.org Swift 6.4.2 toolchain, setting SWIFT to its swift." >&2
    exit 1
fi

# simd128 lets LLVM vectorize the core's loops, such as writing a run of ASCII into a row and moving cells
# when the screen scrolls, which speeds the core up by as much as 1.6×. It needs Safari 16.4 or later.
"$swift" build -c release --product ThrushWasm --swift-sdk swift-6.4.2-RELEASE_wasm-embedded \
    ${SWIFT_SDKS:+--swift-sdks-path "$SWIFT_SDKS"} --scratch-path .build/wasm -Xswiftc -Xcc -Xswiftc -msimd128
rm -rf out
mkdir -p out/package
wasm-opt -Oz --strip-debug --strip-producers --enable-bulk-memory --enable-sign-ext --enable-mutable-globals \
    --enable-nontrapping-float-to-int --enable-simd .build/wasm/release/ThrushWasm.wasm -o out/package/thrush.wasm

# The package ships the module twice. thrush/web's views compile thrush.wasm while it downloads. The Terminal class
# carries it as base64, so it starts without awaiting a fetch, and a server compiled with Bun reads no file to start it.
printf '// ThrushCore built for WebAssembly, written by Wasm/build.sh.\nexport default "%s";\n' \
    "$(base64 < out/package/thrush.wasm | tr -d '\n')" > out/package/module.js
bun install --frozen-lockfile --silent
# Writing declarations type-checks the sources too.
bun build src/index.ts src/web.ts --outdir out/package --target browser --format esm --external '*/module.js' --dts
# --dts also writes each bundle with its types kept, for Bun's ahead-of-time compiler, which the package leaves out.
rm out/package/*.aot.ts
cp ../LICENSE out/package/
VERSION=$version bun -e 'const manifest = await Bun.file("package.json").json();
delete manifest.devDependencies;
await Bun.write("out/package/package.json", JSON.stringify({ ...manifest, version: process.env.VERSION }, null, 4) + "\n");'
tar -czf out/thrush-wasm.tgz -C out package
printf 'thrush %s: module %d bytes, package %d bytes\n' "$version" "$(wc -c < out/package/thrush.wasm)" \
    "$(wc -c < out/thrush-wasm.tgz)"
