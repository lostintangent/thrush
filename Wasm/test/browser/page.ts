// Draws program captures at each checkpoint in this browser, in both default themes, and compares each frame
// pixel by pixel with the Mac view's, or with another browser's drawn the same way. run.ts serves this page and
// calls `compare`.

import { css, type Font, macFont } from "../../src/view/font.ts";
import { Renderer } from "../../src/view/renderer.ts";
import { input, start, type ViewExports, words } from "../../src/wasm.ts";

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

/** What the page draws, and the frames it compares them with. */
export interface Comparison {
    /** A font family to draw with in place of the Mac's. */
    family?: string;
    /** The paths of the captures to draw, rather than every one. */
    captures?: string[];
    /** Whose frames to compare with: "mac" for the Mac view's, or the name of a browser that kept its own. */
    against: string[];
    /** Keeps each frame under this browser's name, for the browsers after it to compare with. */
    keep?: string;
}

/**
 * A frame, named by its capture's path, event and theme, whose frame it's compared with, and how many of its
 * pixels differ.
 */
export interface Frame {
    name: string;
    against: string;
    pixels: number;
    differing: number;
}

declare global {
    interface Window {
        /**
         * Draws and compares each frame, and saves an image of the other frame, this browser's and where they
         * differ for each that differs on more than `share` of its pixels, or for every frame when `share` is
         * negative.
         */
        compare(share: number, comparison: Comparison): Promise<Frame[]>;
    }
}

/** How far apart two pixels' channels can be before the pixels differ. */
const tolerance = 48;

let started: Promise<ViewExports> | undefined;

window.compare = async (share, comparison) => {
    const core = await (started ??= startCore());
    const font = { ...macFont, family: comparison.family ?? macFont.family };
    for (const style of [0, 1, 2, 3]) await document.fonts.load(css(font, 2, (style & 1) > 0, style > 1));
    const captures: Capture[] = await (await fetch("/captures")).json();
    const frames: Frame[] = [];
    // A busy GPU can take a canvas's context away mid-capture, and a lost context reads as black. That's the GPU's
    // failure rather than the view's, so the capture draws once more on a new canvas, and fails if it's lost again.
    for (const capture of captures) {
        if (comparison.captures && !comparison.captures.includes(capture.path)) continue;
        let drawn = await draw(core, capture, font, share, comparison);
        if (!drawn) {
            console.warn(`WebGL lost its context drawing ${capture.path}, so it draws again on a new canvas.`);
            drawn = await draw(core, capture, font, share, comparison);
        }
        if (!drawn) throw new Error(`WebGL lost its context twice drawing ${capture.path}.`);
        frames.push(...drawn);
    }
    return frames;
};

/** Draws a capture on a new canvas and compares each frame, or returns nothing once WebGL loses the context. */
async function draw(
    core: ViewExports,
    capture: Capture,
    font: Font,
    share: number,
    comparison: Comparison,
): Promise<Frame[] | undefined> {
    const frames: Frame[] = [];
    const handle = core.thrush_new(capture.columns, capture.rows);
    const canvas = document.createElement("canvas");
    document.body.append(canvas);
    const renderer = new Renderer(core, handle, canvas, font);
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
    // The page's clock runs 6 seconds a draw, five cycles of blinking text and longer than synchronized output
    // holds the view, so each frame shows the screen with blinking text at full strength, as the Mac's do.
    let time = 0;
    try {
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
            renderer.draw(true, (time += 6));
            if (!event.checkpoint) continue;
            for (const dark of [true, false]) {
                theme(dark);
                renderer.draw(true, (time += 6));
                const { width, height } = canvas;
                // Read in the same task as the draw, before the page composites the canvas and clears it, from the
                // context the renderer made as it first drew.
                const gl = canvas.getContext("webgl2")!;
                const drawn = new Uint8Array(width * height * 4);
                gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, drawn);
                if (gl.isContextLost()) return undefined;
                const name = `${capture.path}/${index}-${dark ? "dark" : "light"}`;
                const image = { width, height, rgb: rgb(drawn, width, height) };
                if (comparison.keep)
                    await fetch(`/frames/${comparison.keep}/${name}`, { method: "PUT", body: ppm(image) });
                for (const against of comparison.against) {
                    const other = await load(against, name);
                    const frame = { name, against, pixels: width * height, differing: differing(image, other) };
                    frames.push(frame);
                    if (share < 0 || frame.differing > frame.pixels * share)
                        await save(`${against}/${name}`, image, other);
                }
            }
            theme(true);
        }
        return frames;
    } finally {
        renderer.dispose();
        canvas.remove();
        core.thrush_dispose(handle);
    }
}

/** Starts the core, and adds the Mac's font faces. */
async function startCore(): Promise<ViewExports> {
    // Safari reaches the Mac's font as ui-monospace, and other browsers reach it by its files.
    const faces = document.createElement("style");
    faces.textContent = await (await fetch("/font.css")).text();
    document.head.append(faces);
    return start<ViewExports>(await WebAssembly.compileStreaming(fetch("/package/thrush.wasm")));
}

interface Image {
    width: number;
    height: number;
    rgb: Uint8Array<ArrayBuffer>;
}

/** A drawing's pixels from the top row down, as RGB. GL reads them as RGBA from the bottom row up. */
function rgb(drawn: Uint8Array, width: number, height: number): Uint8Array<ArrayBuffer> {
    const rgb = new Uint8Array(width * height * 3);
    for (let y = 0; y < height; y++) {
        for (let x = 0; x < width; x++) {
            const a = ((height - 1 - y) * width + x) * 4;
            rgb.set(drawn.subarray(a, a + 3), (y * width + x) * 3);
        }
    }
    return rgb;
}

/** Whether two pixels differ at `a` in one image and `b` in the other. */
function differs(one: Uint8Array, a: number, other: Uint8Array, b: number): boolean {
    return (
        Math.max(
            Math.abs(one[a]! - other[b]!),
            Math.abs(one[a + 1]! - other[b + 1]!),
            Math.abs(one[a + 2]! - other[b + 2]!),
        ) > tolerance
    );
}

/** How many of the image's pixels differ from the other's, which is all of them when their sizes differ. */
function differing(image: Image, other: Image): number {
    if (image.width !== other.width || image.height !== other.height) return image.width * image.height;
    let count = 0;
    for (let at = 0; at < image.rgb.length; at += 3) if (differs(image.rgb, at, other.rgb, at)) count++;
    return count;
}

/** The frame named `name` that `against` drew, from a binary PPM. */
async function load(against: string, name: string): Promise<Image> {
    const bytes = new Uint8Array(await (await fetch(`/frames/${against}/${name}`)).arrayBuffer());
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

/** The image as a binary PPM. */
function ppm({ width, height, rgb }: Image): Blob {
    return new Blob([`P6\n${width} ${height}\n255\n`, rgb]);
}

/** Saves the other frame, this browser's and where they differ side by side, as `name`.png. */
async function save(name: string, image: Image, other: Image) {
    const canvas = document.createElement("canvas");
    [canvas.width, canvas.height] = [other.width + image.width * 2, Math.max(other.height, image.height)];
    const context = canvas.getContext("2d")!;
    const output = context.createImageData(canvas.width, canvas.height);
    const put = (x: number, y: number, red: number, green: number, blue: number) => {
        output.data.set([red, green, blue, 255], (y * canvas.width + x) * 4);
    };
    for (let y = 0; y < other.height; y++) {
        for (let x = 0; x < other.width; x++) {
            const b = (y * other.width + x) * 3;
            put(x, y, other.rgb[b]!, other.rgb[b + 1]!, other.rgb[b + 2]!);
        }
    }
    for (let y = 0; y < image.height; y++) {
        for (let x = 0; x < image.width; x++) {
            const a = (y * image.width + x) * 3,
                b = (y * other.width + x) * 3;
            const [red, green, blue] = [image.rgb[a]!, image.rgb[a + 1]!, image.rgb[a + 2]!];
            put(other.width + x, y, red, green, blue);
            // Where the frames differ shows in magenta over this browser's frame, dimmed.
            if (x >= other.width || y >= other.height || differs(image.rgb, a, other.rgb, b)) {
                put(other.width + image.width + x, y, 255, 0, 255);
            } else {
                put(other.width + image.width + x, y, red / 4, green / 4, blue / 4);
            }
        }
    }
    context.putImageData(output, 0, 0);
    const png = await new Promise<Blob>((resolve) => canvas.toBlob((blob) => resolve(blob!), "image/png"));
    await fetch(`/images/${name}.png`, { method: "PUT", body: png });
}
