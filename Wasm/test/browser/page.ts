// Draws program captures at each checkpoint in this browser, in both default themes, then find's pop and a copy's
// glow part way through, a failed command and an image, and compares each frame pixel by pixel with the Mac view's,
// or with another browser's drawn the same way. run.ts serves this page and calls `compare`.

import { css, type Font, macFont } from "../../src/view/font.ts";
import { Renderer } from "../../src/view/renderer.ts";
import { input, startView, type ViewExports, words } from "../../src/wasm.ts";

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
const tolerance = 56;

let started: Promise<ViewExports> | undefined;

window.compare = async (share, comparison) => {
    const core = await (started ??= startCore());
    const font = { ...macFont, family: comparison.family ?? macFont.family };
    for (const style of [0, 1, 2, 3]) await document.fonts.load(css(font, 2, (style & 1) > 0, style > 1));
    const captures: Capture[] = await (await fetch("/captures")).json();
    const frames: Frame[] = [];
    // A busy GPU can take the context away mid-capture, and a lost context draws nothing. That's the GPU's failure
    // rather than the view's, so once the browser restores it, the capture draws once more, and fails if it's lost
    // again.
    for (const capture of captures) {
        if (comparison.captures && !comparison.captures.includes(capture.path)) continue;
        let drawn = await draw(core, capture, font, share, comparison);
        if (!drawn) {
            console.warn(`WebGL lost its context drawing ${capture.path}, so it draws again once it's restored.`);
            await new Promise((done) => setTimeout(done, 1000));
            drawn = await draw(core, capture, font, share, comparison);
        }
        if (!drawn) throw new Error(`WebGL lost its context twice drawing ${capture.path}.`);
        frames.push(...drawn);
    }
    if (!comparison.captures) {
        const drawn = (await animate(core, font, share, comparison)) ?? (await animate(core, font, share, comparison));
        if (!drawn) throw new Error("WebGL lost its context twice drawing the animations.");
        frames.push(...drawn);
    }
    return frames;
};

/**
 * A view of a new terminal on a new canvas, laid out at 2×, and how it takes a default theme. It calls `redraw` when
 * it must draw again, as once an image decodes.
 */
function open(core: ViewExports, columns: number, rows: number, font: Font, redraw = () => {}) {
    const handle = core.thrush_new(columns, rows, 1000);
    const canvas = document.createElement("canvas");
    document.body.append(canvas);
    const renderer = new Renderer(core, handle, canvas, font, redraw);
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
    const close = () => {
        renderer.dispose();
        canvas.remove();
        core.thrush_dispose(handle);
    };
    fit();
    theme(true);
    return { handle, canvas, renderer, fit, theme, close };
}

/** Compares the canvas's frame, which is `name`, with each frame the comparison names, and keeps it if asked. */
async function check(canvas: HTMLCanvasElement, name: string, share: number, comparison: Comparison) {
    const frames: Frame[] = [];
    const { width, height } = canvas;
    const image = canvas.getContext("2d")!.getImageData(0, 0, width, height);
    if (comparison.keep) await fetch(`/frames/${comparison.keep}/${name}`, { method: "PUT", body: await png(canvas) });
    for (const against of comparison.against) {
        const other = await load(against, name);
        const frame = { name, against, pixels: width * height, differing: differing(image, other) };
        frames.push(frame);
        if (share < 0 || frame.differing > frame.pixels * share) await save(`${against}/${name}`, image, other);
    }
    return frames;
}

/** Draws a capture on a new canvas and compares each frame, or returns nothing once WebGL loses the context. */
async function draw(
    core: ViewExports,
    capture: Capture,
    font: Font,
    share: number,
    comparison: Comparison,
): Promise<Frame[] | undefined> {
    const frames: Frame[] = [];
    const { handle, canvas, renderer, fit, theme, close } = open(core, capture.columns, capture.rows, font);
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
                // A new theme always draws, unless the context is lost.
                if (!renderer.draw(true, (time += 6))) return undefined;
                const name = `${capture.path}/${index}-${dark ? "dark" : "light"}`;
                frames.push(...(await check(canvas, name, share, comparison)));
            }
            theme(true);
        }
        return frames;
    } finally {
        close();
    }
}

/**
 * Draws find's pop on the bottom row four refreshes of a 60 Hz display in, then a copy's glow over the match find
 * selects as it ends, at the moments the Mac's references show them, in each default theme on a view of its own.
 * Then a failed command's part of the command bar, on another, and an image beside text once it decodes, on
 * another, sent as the PNG the Mac's references showed. Returns nothing once WebGL loses the context.
 */
async function animate(
    core: ViewExports,
    font: Font,
    share: number,
    comparison: Comparison,
): Promise<Frame[] | undefined> {
    const frames: Frame[] = [];
    const encoder = new TextEncoder();
    const send = (text: string) => {
        const bytes = encoder.encode(text);
        input(core, bytes);
        return bytes.length;
    };
    const image = new Uint8Array(await (await fetch("/frames/mac/animations/image")).arrayBuffer());
    // What toy sends to show it as image 42 in a box 6 columns wide and 3 rows tall: the PNG, then a row of
    // placeholders for each row of the box, which take their columns from the first, with text beside and under it.
    const marks = ["\u0305", "\u030d", "\u030e"];
    const [first, second, third] = marks.map(
        (mark) => `\x1b[38;5;42m\u{10eeee}${mark}${marks[0]}${"\u{10eeee}".repeat(5)}`,
    );
    const pictured =
        `\x1b[?25l\x1b_Ga=T,U=1,f=100,q=2,i=42,c=6,r=3;${btoa(String.fromCharCode(...image))}\x1b\\` +
        `${first}\x1b[m Ada\r\n${second}\x1b[m \x1b[1mbold\r\n${third}\x1b[m\r\nunder it`;
    for (const dark of [true, false]) {
        const { handle, canvas, renderer, theme, close } = open(core, 20, 2, font);
        try {
            theme(dark);
            // The arrow draws across the space after it, which the match covers too.
            core.thrush_write(handle, send("\x1b[?25la \u2192 b\r\nok \u2192 go"));
            renderer.draw(true, 6);
            core.thrush_find(handle, send("\u2192 go"), 0);
            for (let refresh = 0; refresh <= 4; refresh++) {
                if (!renderer.draw(true, 12 + refresh / 60)) return undefined;
            }
            frames.push(...(await check(canvas, `animations/pop-${dark ? "dark" : "light"}`, share, comparison)));
            core.thrush_end_find(handle);
            core.thrush_glow_copy(handle);
            if (!renderer.draw(true, 18)) return undefined;
            frames.push(...(await check(canvas, `animations/glow-${dark ? "dark" : "light"}`, share, comparison)));
        } finally {
            close();
        }
        const commands = open(core, 20, 4, font);
        try {
            commands.theme(dark);
            const [a, c] = ["\x1b]133;A\x07", "\x1b]133;C\x07"];
            const d = (status: number) => `\x1b]133;D;${status}\x07`;
            const session = `\x1b[?25l${a}$ ls\r\n${c}x\r\n${d(0)}${a}$ false\r\n${c}${d(1)}${a}$ `;
            core.thrush_write(commands.handle, send(session));
            if (!commands.renderer.draw(true, 6)) return undefined;
            frames.push(
                ...(await check(commands.canvas, `animations/failed-${dark ? "dark" : "light"}`, share, comparison)),
            );
        } finally {
            commands.close();
        }
        let decoded = () => {};
        const view = open(core, 20, 4, font, () => decoded());
        try {
            view.theme(dark);
            core.thrush_write(view.handle, send(pictured));
            if (!view.renderer.draw(true, 6)) return undefined;
            await new Promise<void>((done, fail) => {
                decoded = done;
                setTimeout(() => fail(new Error("The image never decoded.")), 10_000);
            });
            if (!view.renderer.draw(true, 12)) return undefined;
            frames.push(
                ...(await check(view.canvas, `animations/image-${dark ? "dark" : "light"}`, share, comparison)),
            );
        } finally {
            view.close();
        }
    }
    return frames;
}

/** Starts the core, and adds the Mac's font faces. */
async function startCore(): Promise<ViewExports> {
    // Safari reaches the Mac's font as ui-monospace, and other browsers reach it by its files.
    const faces = document.createElement("style");
    faces.textContent = await (await fetch("/font.css")).text();
    document.head.append(faces);
    return startView(await WebAssembly.compileStreaming(fetch("/package/thrush.wasm")));
}

/** Whether two pixels differ at `a` in one image and `b` in the other. */
function differs(one: Uint8ClampedArray, a: number, other: Uint8ClampedArray, b: number): boolean {
    return (
        Math.max(
            Math.abs(one[a]! - other[b]!),
            Math.abs(one[a + 1]! - other[b + 1]!),
            Math.abs(one[a + 2]! - other[b + 2]!),
        ) > tolerance
    );
}

/** How many of the image's pixels differ from the other's, which is all of them when their sizes differ. */
function differing(image: ImageData, other: ImageData): number {
    if (image.width !== other.width || image.height !== other.height) return image.width * image.height;
    let count = 0;
    for (let at = 0; at < image.data.length; at += 4) if (differs(image.data, at, other.data, at)) count++;
    return count;
}

/** The frame named `name` that `against` drew. */
async function load(against: string, name: string): Promise<ImageData> {
    const bitmap = await createImageBitmap(await (await fetch(`/frames/${against}/${name}`)).blob());
    const context = document.createElement("canvas").getContext("2d")!;
    [context.canvas.width, context.canvas.height] = [bitmap.width, bitmap.height];
    context.drawImage(bitmap, 0, 0);
    return context.getImageData(0, 0, bitmap.width, bitmap.height);
}

/** The canvas as a PNG. */
function png(canvas: HTMLCanvasElement): Promise<Blob> {
    return new Promise((resolve) => canvas.toBlob((blob) => resolve(blob!), "image/png"));
}

/** Saves the other frame, this browser's and where they differ side by side, as `name`.png. */
async function save(name: string, image: ImageData, other: ImageData) {
    const canvas = document.createElement("canvas");
    [canvas.width, canvas.height] = [other.width + image.width * 2, Math.max(other.height, image.height)];
    const context = canvas.getContext("2d")!;
    context.putImageData(other, 0, 0);
    context.putImageData(image, other.width, 0);
    // Where the frames differ shows in magenta over this browser's frame, dimmed.
    const marked = new ImageData(image.data.slice(), image.width, image.height);
    for (let y = 0; y < image.height; y++) {
        for (let x = 0; x < image.width; x++) {
            const a = (y * image.width + x) * 4,
                b = (y * other.width + x) * 4;
            if (x >= other.width || y >= other.height || differs(image.data, a, other.data, b))
                marked.data.set([255, 0, 255], a);
            else for (let channel = a; channel < a + 3; channel++) marked.data[channel]! /= 4;
        }
    }
    context.putImageData(marked, other.width + image.width, 0);
    await fetch(`/images/${name}.png`, { method: "PUT", body: await png(canvas) });
}
