// Draws every program capture at each checkpoint in this browser, in both default themes, and compares each
// frame with the Mac view's reference, pixel by pixel. run.ts serves this page and calls `compare`.

import { input, start, words } from "../../src/core.ts";
import { css, macFont } from "../../src/web/font.ts";
import { Renderer } from "../../src/web/renderer.ts";

interface Event {
    bytes?: string;
    resize?: { columns: number; rows: number };
    checkpoint?: boolean;
}

interface Capture {
    path: string;
    columns: number;
    rows: number;
    events: Event[];
}

/** A frame, named by its capture's path, event and theme, and how many of its pixels differ from the Mac's. */
export interface Frame {
    name: string;
    pixels: number;
    differing: number;
}

declare global {
    interface Window {
        /**
         * Compares every frame, and saves an image of the Mac's frame, this browser's and where they differ for
         * each frame that differs on more than `share` of its pixels, or for every frame when `share` is
         * negative.
         */
        compare(share: number): Promise<Frame[]>;
    }
}

/** How far apart two pixels' channels can be before the pixels differ. */
const tolerance = 48;

window.compare = async (share) => {
    const core = start(await WebAssembly.compileStreaming(fetch("/thrush.wasm")));
    // Safari reaches the Mac's font as ui-monospace, and other browsers reach it by its files.
    const faces = document.createElement("style");
    faces.textContent = await (await fetch("/font.css")).text();
    document.head.append(faces);
    for (const style of [0, 1, 2, 3]) await document.fonts.load(css(macFont, 2, (style & 1) > 0, style > 1));
    const captures: Capture[] = await (await fetch("/captures")).json();
    const frames: Frame[] = [];
    for (const capture of captures) {
        const handle = core.thrush_new(capture.columns, capture.rows);
        const canvas = document.createElement("canvas");
        document.body.append(canvas);
        const renderer = new Renderer(core, handle, canvas, macFont);
        const gl = canvas.getContext("webgl2")!;
        const fit = () => {
            // The first layout finds the grid's canvas, and the second lays the view out on it.
            const { width, height } = renderer.layout(0, 0, 2);
            [canvas.width, canvas.height] = [width, height];
            renderer.layout(width, height, 2);
        };
        const theme = (dark: boolean) => {
            const colors = words(core, core.thrush_default_theme(dark ? 1 : 0)).slice();
            input(core, new Uint8Array(colors.buffer));
            core.thrush_theme(handle);
        };
        fit();
        theme(true);
        for (const [index, event] of capture.events.entries()) {
            if (event.resize) {
                core.thrush_resize(handle, event.resize.columns, event.resize.rows);
                fit();
            }
            if (event.bytes) {
                const bytes = Uint8Array.from(atob(event.bytes), (character) => character.charCodeAt(0));
                input(core, bytes);
                core.thrush_write(handle, bytes.length);
            }
            if (!event.checkpoint) {
                renderer.draw();
                continue;
            }
            for (const dark of [true, false]) {
                theme(dark);
                renderer.draw();
                const { width, height } = canvas;
                // Read in the same task as the draw, before the page composites the canvas and clears it.
                const drawn = new Uint8Array(width * height * 4);
                gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, drawn);
                const name = `${capture.path}/${index}-${dark ? "dark" : "light"}`;
                const mac = await reference(name);
                const frame = { name, pixels: width * height, differing: width * height };
                if (mac.width === width && mac.height === height) {
                    frame.differing = 0;
                    for (let y = 0; y < height; y++) {
                        for (let x = 0; x < width; x++) {
                            // GL reads rows from the bottom.
                            const a = ((height - 1 - y) * width + x) * 4,
                                b = (y * width + x) * 3;
                            const apart = Math.max(
                                Math.abs(drawn[a]! - mac.rgb[b]!),
                                Math.abs(drawn[a + 1]! - mac.rgb[b + 1]!),
                                Math.abs(drawn[a + 2]! - mac.rgb[b + 2]!),
                            );
                            if (apart > tolerance) frame.differing++;
                        }
                    }
                }
                frames.push(frame);
                if (share < 0 || frame.differing > frame.pixels * share) await save(name, drawn, width, height, mac);
            }
            theme(true);
        }
        gl.getExtension("WEBGL_lose_context")?.loseContext();
        canvas.remove();
        core.thrush_dispose(handle);
    }
    return frames;
};

/** The Mac view's frame, from a binary PPM. */
async function reference(name: string) {
    const bytes = new Uint8Array(await (await fetch(`/references/${name}`)).arrayBuffer());
    // The header is "P6", the width, the height and 255, each followed by one whitespace character.
    const fields: string[] = [];
    let at = 0;
    while (fields.length < 4) {
        const end = bytes.findIndex((byte, index) => index >= at && (byte === 10 || byte === 32));
        fields.push(String.fromCharCode(...bytes.subarray(at, end)));
        at = end + 1;
    }
    return { width: Number(fields[1]), height: Number(fields[2]), rgb: bytes.subarray(at) };
}

/** Saves the Mac's frame, this browser's and where they differ side by side, as `name`.png. */
async function save(
    name: string,
    drawn: Uint8Array,
    width: number,
    height: number,
    mac: Awaited<ReturnType<typeof reference>>,
) {
    const canvas = document.createElement("canvas");
    [canvas.width, canvas.height] = [mac.width + width * 2, Math.max(mac.height, height)];
    const context = canvas.getContext("2d")!;
    const image = context.createImageData(canvas.width, canvas.height);
    const put = (x: number, y: number, red: number, green: number, blue: number) => {
        image.data.set([red, green, blue, 255], (y * canvas.width + x) * 4);
    };
    for (let y = 0; y < mac.height; y++) {
        for (let x = 0; x < mac.width; x++) {
            const b = (y * mac.width + x) * 3;
            put(x, y, mac.rgb[b]!, mac.rgb[b + 1]!, mac.rgb[b + 2]!);
        }
    }
    for (let y = 0; y < height; y++) {
        for (let x = 0; x < width; x++) {
            const a = ((height - 1 - y) * width + x) * 4,
                b = (y * mac.width + x) * 3;
            const [red, green, blue] = [drawn[a]!, drawn[a + 1]!, drawn[a + 2]!];
            put(mac.width + x, y, red, green, blue);
            // Where the frames differ shows in magenta over this browser's frame, dimmed.
            const differs =
                x >= mac.width ||
                y >= mac.height ||
                Math.max(
                    Math.abs(red - mac.rgb[b]!),
                    Math.abs(green - mac.rgb[b + 1]!),
                    Math.abs(blue - mac.rgb[b + 2]!),
                ) > tolerance;
            if (differs) put(mac.width + width + x, y, 255, 0, 255);
            else put(mac.width + width + x, y, red / 4, green / 4, blue / 4);
        }
    }
    context.putImageData(image, 0, 0);
    const png = await new Promise<Blob>((resolve) => canvas.toBlob((blob) => resolve(blob!), "image/png"));
    await fetch(`/images/${name}.png`, { method: "PUT", body: png });
}
