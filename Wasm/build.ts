// Builds out/thrush-wasm.tgz, the thrush package: ThrushCore in Embedded Swift for WebAssembly, behind the TypeScript
// in src, which Bun bundles. Run it with `bun build.ts`. It needs the swift.org Swift 6.4.2 toolchain with its Wasm SDK
// and binaryen's wasm-opt. SWIFT names that toolchain's swift when another comes first on the PATH, as Xcode's does,
// and SWIFT_SDKS the directory its SDKs are in when it isn't the default. VERSION sets the package's version, which a
// release takes from its tag.
import { $ } from "bun";
import { mkdirSync, readdirSync, rmSync } from "node:fs";

process.chdir(import.meta.dir);
const swift = process.env.SWIFT ?? "swift";
const sdks = process.env.SWIFT_SDKS ? ["--swift-sdks-path", process.env.SWIFT_SDKS] : [];
const version = process.env.VERSION ?? "0.0.0";
if (!/Swift version 6\.4\.2 /.test(await $`${swift} --version 2>&1`.nothrow().text())) {
    console.error("Build the thrush package with the swift.org Swift 6.4.2 toolchain, setting SWIFT to its swift.");
    process.exit(1);
}

// Two modules compile the same exports. thrush.wasm has the view's, and the module thrush/core carries has replay.
// The view also runs each client's state, and thrush/core carries a separate module for its first server. simd128
// lets LLVM vectorize the core's loops, such as writing a run of ASCII into a row and moving cells when the screen
// scrolls, which speeds the core up by as much as 1.6×.
// Without incremental LLVM codegen, the compiler zeroes the hash of each object file it keeps in a .swift_modhash
// section, and wasm-opt drops the zeroes.
const products = {
    ThrushWasmView: "out/package/thrush.wasm",
    ThrushWasmCore: "out/core.wasm",
    ThrushWasmServer: "out/server.wasm",
};
for (const product of Object.keys(products)) {
    await $`${swift} build -c release --product ${product} --swift-sdk swift-6.4.2-RELEASE_wasm-embedded ${sdks} \
        --scratch-path .build/wasm -Xswiftc -Xcc -Xswiftc -msimd128 \
        -Xswiftc -Xfrontend -Xswiftc -disable-incremental-llvm-codegen`;
}
rmSync("out", { recursive: true, force: true });
mkdirSync("out/package", { recursive: true });
// A browser skips the debug, producers and target features sections, so the modules leave them out. The linker starts
// the data at 4096 and puts the stack above it, so nothing lives below 1024, and wasm-opt may fold the constant in each
// address, such as a field's offset, into its load or store. After the first -Oz, --gufa follows what each value can be
// across the whole module, and a second -Oz drops the code that proves dead, so the page loads about 0.7 KB less at the
// same speed. --converge runs the passes again until the module stops shrinking, for 0.1 KB less. The page's module
// also orders its functions by name. A type's functions then sit side by side, since their mangled names share its
// prefix, so gzip finds the bytes they repeat close together and the page loads about 2.7 KB less. wasm-opt inlines
// every function with one caller, which puts the link finder and box drawing inside the export that draws a frame.
// Kept out of line, they sit beside the rest of their types too, and the page loads about 0.8 KB less at the same
// speed. The page doesn't load the other two, so they keep wasm-opt's order.
const features = ["bulk-memory", "sign-ext", "mutable-globals", "nontrapping-float-to-int", "simd"];
for (const [product, output] of Object.entries(products)) {
    const page = product === "ThrushWasmView";
    const apart = page ? ["--no-inline=*LinkFinder*", "--no-inline=*BoxDrawing*"] : [];
    const order = page ? ["--reorder-functions-by-name"] : [];
    await $`wasm-opt ${apart} -Oz --gufa -Oz --converge ${order} --low-memory-unused --strip-debug --strip-producers \
        --strip-target-features ${features.map((feature) => `--enable-${feature}`)} \
        .build/wasm/release/${product}.wasm -o ${output}`;
}

// thrush's views compile thrush.wasm while it downloads. thrush/core carries its two modules as base64, so each
// starts without awaiting a fetch, and a server compiled with Bun reads no file to start them. It carries the shells'
// scripts the same way, from the folder the Mac's server compiles in.
const base64 = async (path: string) => Buffer.from(await Bun.file(path).bytes()).toString("base64");
const shells: Record<string, string> = {};
for (const name of readdirSync("../Sources/ThrushServer/Shells")) {
    shells[name.slice(0, name.indexOf("."))] = await Bun.file(`../Sources/ThrushServer/Shells/${name}`).text();
}
await Bun.write(
    "out/package/module.js",
    `// ThrushCore and the protocol's ServerState built for WebAssembly, and the shells' scripts, written by Wasm/build.ts.\n` +
        `export const core = "${await base64("out/core.wasm")}";\nexport const server = "${await base64("out/server.wasm")}";\n` +
        `export const shells = ${JSON.stringify(shells)};\n`,
);
await $`${process.execPath} install --frozen-lockfile --silent`;
// Each entry point builds on its own, so neither carries code only the other uses. Writing declarations type-checks
// the sources too, and they keep the doc comments minifying drops. Bun minifies less while it writes them, so a second
// build writes the JavaScript again without them, and the page loads about 0.1 KB less.
for (const entrypoint of ["src/index.ts", "src/core.ts"]) {
    for (const dts of [true, false]) {
        await Bun.build({
            entrypoints: [entrypoint],
            root: "src",
            outdir: "out/package",
            target: "browser",
            format: "esm",
            external: ["*/module.js"],
            minify: true,
            dts,
        });
    }
}
// Minifying leaves strings alone, so the shaders and the view's CSS shrink here, and the page loads about 0.9 KB less.
// A shader keeps its version on a line of its own, loses its comments, and keeps a space only between two words. CSS
// keeps the spaces around a sign, which calc() needs.
const shader = (body: string) =>
    body
        .replace(/\/\/.*/g, "")
        .replace(/\s+/g, " ")
        .replace(/ ?([^\w .]) ?/g, "$1")
        .trim();
const css = (text: string) =>
    text
        .replace(/\s+/g, " ")
        .replace(/ ?([;{},]) ?|(:) /g, "$1$2")
        .trim();
const index = Bun.file("out/package/index.js");
await Bun.write(
    index,
    (await index.text())
        .replace(/(`#version 300 es\n)([^`]*)`/g, (_, version, body) => `${version}${shader(body)}\``)
        .replace(
            /(cssText=|replaceSync\()(["`])([^"`]*)\2/g,
            (_, call, quote, text) => call + quote + css(text) + quote,
        ),
);
await Bun.write("out/package/LICENSE", Bun.file("../LICENSE"));
const manifest = await Bun.file("package.json").json();
delete manifest.devDependencies;
await Bun.write("out/package/package.json", JSON.stringify({ ...manifest, version }, null, 4) + "\n");
await $`tar -czf out/thrush-wasm.tgz -C out package`;

const size = (path: string) => Bun.file(path).size;
console.log(
    `thrush ${version}: view module ${size("out/package/thrush.wasm")} bytes,`,
    `core module ${size("out/core.wasm")} bytes,`,
    `server module ${size("out/server.wasm")} bytes,`,
    `package ${size("out/thrush-wasm.tgz")} bytes`,
);

// Everything a page loads to show a terminal aims to gzip to at most 166 KB, what xterm.js and the addons Thrush
// replaces gzip to, and a build that loads more than 174,655 bytes fails, where kitty images take 9.0 KB above 168 KB,
// a program's copies and waiting for a shell to draw its prompt again 0.16 KB together, fading the text a delete key
// erases 1.5 KB, sending fish a click on its command line 0.3 KB, a view's own cursor shape 0.17 KB, a program's
// pointer shapes 0.40 KB, drawing a frame without looking for URLs it won't show 0.05 KB, moving to a line's start and
// end with ⌘← and ⌘→ 0.10 KB and selecting to them with ⇧⌘← and ⇧⌘→ 0.01 KB, less the 5.0 KB that keeping the link
// finder and box drawing out of line, packing the link finder's and kitty placeholders' Unicode tables, naming a
// chord's key by its Unicode scalars, writing replies straight into the output buffer, mapping keys with a switch,
// minifying the shaders and CSS, giving the renderer private members, sharing one text decoder and reading a box
// glyph's arms in place win back.
// pako, zlib written in JavaScript, compresses the same bytes on every platform and every Bun, where Bun's own gzip
// changes with Bun's version, so a Mac prints CI's number.
// It loads here because the install above puts it in node_modules.
const { gzip } = await import("pako");
const budget = 174_655;
let gzipped = 0;
for (const file of ["thrush.wasm", "index.js"]) {
    gzipped += gzip(await Bun.file(`out/package/${file}`).bytes(), { level: 9 }).length;
}
if (gzipped > budget) {
    console.error(`A page that shows a terminal loads ${gzipped} bytes gzipped, more than its budget of ${budget}.`);
    process.exit(1);
}
console.log(`A page that shows a terminal loads ${gzipped} bytes gzipped, within its budget of ${budget}.`);
