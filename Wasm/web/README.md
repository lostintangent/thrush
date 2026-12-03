# WebGL2 renderer spike

This is spike code for w2, and it lives only on `spike/web`. It draws one recorded screen with WebGL2 from the Wasm package's frame, so it can sit beside the Mac's Metal drawing of the same screen.

- `src/renderer.ts` ports the Metal renderer to WebGL2: the same instanced quads, materials, effects, decorations and box drawing.
- `src/main.ts` plays a conformance capture into the Wasm `Terminal` up to a checkpoint and draws its frame. It also checks the frame against the native one word for word and times drawing.
- `frame/main.swift` is the `WebFrame` tool. It plays the same capture natively, writes the frame's words and draws the screen with `MetalRenderer` to a PNG.
- `capture.ts` serves the page with Bun and screenshots it in Chromium, WebKit and Firefox through Playwright.

Run it from the repository root with the full Xcode toolchain:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
(cd Wasm && ./build.sh)
swift build --product WebFrame
mkdir -p .build/web/frames
for screen in "copilot:Edit permission" "decorations:Spelling in true color"; do
    program=${screen%%:*} checkpoint=${screen#*:}
    for appearance in dark light; do
        name=.build/web/frames/$program-${checkpoint// /-}-$appearance
        .build/debug/WebFrame Tests/Fixtures/reference/conformance/programs/$program.capture.json \
            "$checkpoint" $appearance $name.bin $name.metal.png
    done
done
cd Wasm/web && bun install && bun run build && bun capture.ts ../../.build/web/frames ../../.build/web/captures
```

`capture.ts` draws the copilot and decorations screens in both appearances at 2× and writes each browser's PNGs and `report.json`, which holds the timings and whether each frame matched the native one.
