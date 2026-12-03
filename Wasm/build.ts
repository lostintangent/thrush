// Builds out/thrush-wasm.tgz, the thrush package: ThrushCore in Embedded Swift for WebAssembly, behind the TypeScript
// in src, which Bun bundles. Run it with `bun build.ts`. It needs the swift.org Swift 6.4.2 toolchain with its Wasm SDK
// and binaryen's wasm-opt. SWIFT names that toolchain's swift when another comes first on the PATH, as Xcode's does,
// and SWIFT_SDKS the directory its SDKs are in when it isn't the default. VERSION sets the package's version, which a
// release takes from its tag.
import { $ } from "bun";
import { mkdirSync, rmSync } from "node:fs";

process.chdir(import.meta.dir);
const swift = process.env.SWIFT ?? "swift";
const sdks = process.env.SWIFT_SDKS ? ["--swift-sdks-path", process.env.SWIFT_SDKS] : [];
const version = process.env.VERSION ?? "0.0.0";
if (!/Swift version 6\.4\.2 /.test(await $`${swift} --version 2>&1`.nothrow().text())) {
    console.error("Build the thrush package with the swift.org Swift 6.4.2 toolchain, setting SWIFT to its swift.");
    process.exit(1);
}

// Two modules compile the same exports. thrush.wasm has the view's, and the module thrush/core carries has replay.
// session.wasm has the protocol's session state, which each TerminalSession drives in its own instance. simd128 lets
// LLVM vectorize the core's loops, such as writing a run of ASCII into a row and moving cells when the screen scrolls,
// which speeds the core up by as much as 1.6×. It needs Safari 16.4 or later. Without incremental LLVM codegen, the
// compiler zeroes the hash of each object file it keeps in a .swift_modhash section, and wasm-opt drops the zeroes.
const products = {
    ThrushWasmView: "out/package/thrush.wasm",
    ThrushWasmCore: "out/core.wasm",
    ThrushWasmSession: "out/package/session.wasm",
};
for (const product of Object.keys(products)) {
    await $`${swift} build -c release --product ${product} --swift-sdk swift-6.4.2-RELEASE_wasm-embedded ${sdks} \
        --scratch-path .build/wasm -Xswiftc -Xcc -Xswiftc -msimd128 \
        -Xswiftc -Xfrontend -Xswiftc -disable-incremental-llvm-codegen`;
}
rmSync("out", { recursive: true, force: true });
mkdirSync("out/package", { recursive: true });
// A browser skips the debug, producers and target features sections, so the modules leave them out.
const features = ["bulk-memory", "sign-ext", "mutable-globals", "nontrapping-float-to-int", "simd"];
for (const [product, output] of Object.entries(products)) {
    await $`wasm-opt -Oz --strip-debug --strip-producers --strip-target-features \
        ${features.map((feature) => `--enable-${feature}`)} .build/wasm/release/${product}.wasm -o ${output}`;
}

// thrush's views compile thrush.wasm while it downloads. thrush/core's Terminal class carries its module as base64,
// so it starts without awaiting a fetch, and a server compiled with Bun reads no file to start it.
const core = Buffer.from(await Bun.file("out/core.wasm").bytes()).toString("base64");
await Bun.write(
    "out/package/module.js",
    `// ThrushCore built for WebAssembly, written by Wasm/build.ts.\nexport default "${core}";\n`,
);
await $`${process.execPath} install --frozen-lockfile --silent`;
// Writing declarations type-checks the sources too, and they keep the doc comments minifying drops.
await Bun.build({
    entrypoints: ["src/index.ts", "src/core.ts"],
    outdir: "out/package",
    target: "browser",
    format: "esm",
    external: ["*/module.js"],
    minify: true,
    dts: true,
});
await Bun.write("out/package/LICENSE", Bun.file("../LICENSE"));
const manifest = await Bun.file("package.json").json();
delete manifest.devDependencies;
await Bun.write("out/package/package.json", JSON.stringify({ ...manifest, version }, null, 4) + "\n");
await $`tar -czf out/thrush-wasm.tgz -C out package`;

const size = (path: string) => Bun.file(path).size;
console.log(
    `thrush ${version}: view module ${size("out/package/thrush.wasm")} bytes,`,
    `core module ${size("out/core.wasm")} bytes, session module ${size("out/package/session.wasm")} bytes,`,
    `package ${size("out/thrush-wasm.tgz")} bytes`,
);

// Everything a page loads to show a terminal must gzip to at most 160 KB, what xterm.js and the addons Thrush
// replaces gzip to, so a build that loads more fails. A page that shows a session loads its module too. pako, zlib
// written in JavaScript, compresses the same bytes on every platform and every Bun, where Bun's own gzip changes with
// Bun's version, so a Mac prints CI's number. It loads here because the install above puts it in node_modules.
const { gzip } = await import("pako");
const budget = 160_000;
const pages = {
    "a view": ["thrush.wasm", "index.js"],
    "a view with a session": ["thrush.wasm", "index.js", "session.wasm"],
};
for (const [page, files] of Object.entries(pages)) {
    let gzipped = 0;
    for (const file of files) gzipped += gzip(await Bun.file(`out/package/${file}`).bytes(), { level: 9 }).length;
    if (gzipped > budget) {
        console.error(`A page that shows ${page} loads ${gzipped} bytes gzipped, more than its budget of ${budget}.`);
        process.exit(1);
    }
    console.log(`A page that shows ${page} loads ${gzipped} bytes gzipped, within its budget of ${budget}.`);
}
