// The s3 spike page: plays a recording into the Wasm core to a checkpoint, then draws its frame with WebGL2.
// Query: ?program=copilot&checkpoint=Edit%20permission&appearance=dark

import { Terminal, type Frame, type Theme } from "../../out/package/index.js";
import { GridMetrics, Renderer, type DrawStats, type ViewTheme } from "./renderer.ts";

// TerminalTheme's two themes: the palette the core resolves colors from, and what the view keeps.
const themes: Record<string, { palette: Theme; view: ViewTheme }> = {
    dark: {
        palette: {
            foreground: 0xe3eaf0,
            background: 0x131d27,
            cursor: 0xfd9a01,
            ansi: [
                0x0b1016, 0xe28282, 0x93cba2, 0xdebb7b, 0x88b6e5, 0xbba0d7, 0x78c4ce, 0xc1cdd4, 0x8697a4, 0xf49c98,
                0xb2dfb5, 0xf2d69c, 0xa9cfff, 0xd3b9f2, 0x9ce0e4, 0xf4f7f9,
            ],
        },
        view: {
            name: "dark",
            cursor: 0xfd9a01,
            cursorInk: 0x131d27,
            selection: 0x466b85,
            selectionInk: 0xf8fbfe,
        },
    },
    light: {
        palette: {
            foreground: 0x233442,
            background: 0xfbfdfe,
            cursor: 0x995500,
            ansi: [
                0x000000, 0xa43d46, 0x30683e, 0x79601c, 0x2b608f, 0x764d80, 0x276a70, 0x6d767c, 0x586d7b, 0xbb3147,
                0x197539, 0x856100, 0x16699e, 0x864887, 0x007278, 0x757575,
            ],
        },
        view: {
            name: "light",
            cursor: 0x995500,
            cursorInk: 0xffffff,
            selection: 0x7391a6,
            selectionInk: 0x101c25,
        },
    },
};

interface Capture {
    columns: number;
    rows: number;
    events: {
        name?: string;
        bytes?: string;
        resize?: { columns: number; rows: number };
        checkpoint?: boolean;
    }[];
}

const query = new URLSearchParams(location.search);
const program = query.get("program") ?? "copilot",
    checkpoint = query.get("checkpoint") ?? "Edit permission";
const appearance = query.get("appearance") ?? "dark",
    theme = themes[appearance]!;
const capture: Capture = await (await fetch(`captures/${program}.capture.json`)).json();

/** A terminal that has played `capture` up to its checkpoint. */
function play(): Terminal {
    const terminal = new Terminal(capture.columns, capture.rows);
    terminal.setTheme(theme.palette);
    for (const event of capture.events) {
        if (event.checkpoint && event.name === checkpoint) return terminal;
        if (event.resize) terminal.resize(event.resize.columns, event.resize.rows);
        if (event.bytes) terminal.write(Uint8Array.from(atob(event.bytes), (c) => c.charCodeAt(0)));
    }
    throw new Error(`No checkpoint named ${checkpoint}`);
}

const start = performance.now();
const terminal = play();
const playMs = performance.now() - start;
const frame = terminal.frame(0);

// The native frame the Mac's capture drew, when the capture tool wrote one, to show both drew the same words.
// Its generation counts differently, since setting the theme in the package starts a new one.
const native = await fetch(`frames/${program}-${checkpoint.replaceAll(" ", "-")}-${appearance}.bin`);
const nativeWords = native.ok ? new Uint32Array(await native.arrayBuffer()) : undefined;
const sameAsNative =
    nativeWords &&
    nativeWords.length === frame.words.length &&
    nativeWords.every((w, i) => w === frame.words[i] || i === 10 || i === 11);

const metrics = new GridMetrics(devicePixelRatio);
const canvas = document.querySelector<HTMLCanvasElement>("#terminal")!;
function size(columns: number, rows: number) {
    [canvas.width, canvas.height] = metrics.canvasSize(columns, rows);
    canvas.style.width = `${canvas.width / devicePixelRatio}px`;
    canvas.style.height = `${canvas.height / devicePixelRatio}px`;
}
const hex = (color: number) => `#${color.toString(16).padStart(6, "0")}`;
document.body.style.background = hex(frame.colors[257]!);
document.body.style.color = hex(frame.colors[256]!);
size(frame.columns, frame.rows);
const renderer = new Renderer(canvas, metrics);
renderer.draw(frame, theme.view);

/** Which of the families the renderer asks for this browser has, by whether text measures unlike its fallback. */
function fonts(): Record<string, boolean> {
    const context = new OffscreenCanvas(1, 1).getContext("2d")!;
    const width = (font: string) => {
        context.font = font;
        return context.measureText("0iW│✓界").width;
    };
    return Object.fromEntries(
        ["ui-monospace", '"SF Mono"', "Menlo"].map((family) => [
            family,
            [`13px ${family}, serif`, `13px ${family}, sans-serif`].every(
                (font, i) => width(font) !== width(i ? "13px sans-serif" : "13px serif"),
            ),
        ]),
    );
}

const results = {
    userAgent: navigator.userAgent,
    devicePixelRatio,
    program,
    checkpoint,
    appearance,
    grid: `${frame.columns}×${frame.rows}`,
    canvas: `${canvas.width}×${canvas.height}`,
    fonts: fonts(),
    advance: metrics.advance / devicePixelRatio,
    rowHeight: metrics.rowHeight,
    baseline: metrics.baseline,
    playMs: +playMs.toFixed(1),
    sameAsNative,
    timings: [] as object[],
};
Object.assign(window, { results, measure });
document.body.dataset.ready = "true";

/**
 * Times each way a frame is drawn: the CPU's part, then the whole frame with the GPU's part, from a run of
 * draws that a pixel read back waits on, so the GPU works through them as it would frames in a row.
 */
function measure() {
    const gl = renderer.gl,
        pixel = new Uint8Array(4);
    const time = (label: string, repeats: number, draw: () => DrawStats | void) => {
        let cpu = 0,
            stats: DrawStats | void = undefined;
        gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
        const start = performance.now();
        for (let i = 0; i < repeats; i++) {
            const before = performance.now();
            stats = draw();
            cpu += performance.now() - before;
        }
        gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
        const frame = (performance.now() - start) / repeats;
        results.timings.push({
            label,
            repeats,
            cpuMs: +(cpu / repeats).toFixed(3),
            frameMs: +frame.toFixed(3),
            ...stats,
        });
    };
    const cold = new Renderer(document.createElement("canvas"), metrics);
    time("first frame, every glyph new", 1, () => cold.draw(frame, theme.view));
    time("every row built, glyphs cached", 100, () => {
        renderer.discardGeometry();
        return renderer.draw(frame, theme.view);
    });
    time("no row built", 200, () => renderer.draw(frame, theme.view));
    // Typing: the core takes a keystroke's echo and writes a frame, and the renderer builds the rows it changed.
    const typist = play();
    let key = 0;
    time("typing: write a character, read the frame, draw", 200, () => {
        typist.write(new TextEncoder().encode("abcdefghij"[key++ % 10]!));
        return renderer.draw(typist.frame(0), theme.view);
    });
    const big = tile(frame, 200, 60);
    size(200, 60);
    time("200×60, every row built", 50, () => {
        renderer.discardGeometry();
        return renderer.draw(big, theme.view);
    });
    time("200×60, one row built", 100, () => {
        big.rowWords[0] = 0x7fff0000 + key++;
        return renderer.draw(big, theme.view);
    });
    time("200×60, no row built", 100, () => renderer.draw(big, theme.view));
    size(frame.columns, frame.rows);
    renderer.draw(terminal.frame(0), theme.view);
    return results;
}

/** The frame's cells repeated across a grid of `columns` by `rows`, each row new to the renderer. */
function tile(frame: Frame, columns: number, rows: number): Frame {
    const cells = new Uint32Array(columns * rows * 6),
        rowWords = new Uint32Array(rows * 2),
        clusters: number[] = [];
    const from = new Map<number, number>();
    for (let i = 0; i < frame.clusters.length; i += 3) from.set(frame.clusters[i]!, i);
    for (let y = 0; y < rows; y++) {
        rowWords[y * 2] = 0x40000000 + y;
        for (let x = 0; x < columns; x++) {
            const source = (y % frame.rows) * frame.columns + (x % frame.columns),
                glyph = frame.cells[source * 6]!;
            // A wide glyph the tile's edge cuts in half is left out.
            if (
                (x % frame.columns === frame.columns - 1 && glyph & (1 << 21)) ||
                (x % frame.columns === 0 && glyph & (1 << 22))
            )
                continue;
            cells.set(frame.cells.subarray(source * 6, source * 6 + 6), (y * columns + x) * 6);
            const at = from.get(source);
            if (at !== undefined) clusters.push(y * columns + x, frame.clusters[at + 1]!, frame.clusters[at + 2]!);
        }
    }
    return {
        ...frame,
        columns,
        rows,
        rowWords,
        cells,
        clusters: new Uint32Array(clusters),
        text: frame.text.slice(),
        cursor: { ...frame.cursor, visible: false },
    };
}
