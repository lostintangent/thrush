// The w2 spike's WebGL2 renderer. It is Thrush's Metal renderer (Sources/Thrush/Renderer) drawn with the
// same instanced quads, materials, effects, decorations and box drawing, from the Wasm package's frame.

import type { Frame } from "../../out/package/index.js";

/** The colors TerminalTheme leaves to the view, as 0xrrggbb. */
export interface ViewTheme {
    name: string;
    cursor: number;
    cursorInk: number;
    selection: number;
    selectionInk: number;
}

const Material = { solid: 0, mask: 1, color: 2, curl: 3, dots: 4 } as const;
const Effect = { dim: 1, blink: 2, linkMark: 4 } as const;
const Paint = {
    foreground: 256,
    background: 257,
    cursor: 258,
    cursorInk: 259,
    selection: 260,
    selectionInk: 261,
} as const;
const quadWords = 12;
const wide = 1 << 21,
    rightHalf = 1 << 22,
    loneMark = 1 << 23,
    cluster = 1 << 24;

const vertexSource = `#version 300 es
layout(location = 0) in vec4 rect;
layout(location = 1) in vec4 uv;
layout(location = 2) in uvec4 paint;  // color token, material, effects
uniform vec4 viewport;  // drawable size, row top, blink opacity
uniform highp sampler2D palette;
out vec2 texel;
out vec4 ink;
flat out uint material;
void main() {
    vec2 unit = vec2(gl_VertexID & 1, gl_VertexID >> 1);
    vec2 pixel = rect.xy + rect.zw * unit + vec2(0, viewport.z);
    gl_Position = vec4(pixel / viewport.xy * vec2(2, -2) + vec2(-1, 1), 0, 1);
    texel = uv.xy + uv.zw * unit;
    uint c = paint.x;
    ink = (c & 0x80000000u) != 0u ? vec4(uvec4((c >> 16) & 255u, (c >> 8) & 255u, c & 255u, 255u)) / 255.0
                                  : texelFetch(palette, ivec2(int(c), 0), 0);
    if ((paint.z & 1u) != 0u) ink.a *= 0.70;
    if ((paint.z & 2u) != 0u) ink.a *= viewport.w;
    if ((paint.z & 4u) != 0u) ink.a *= 0.5;
    material = paint.y;
}`;

const fragmentSource = `#version 300 es
precision highp float;
in vec2 texel;
in vec4 ink;
flat in uint material;
uniform sampler2D atlas;
uniform vec4 line;  // stroke, curl, advance
out vec4 color;
float decoration(uint m, vec2 p) {
    float stroke = line.x, curl = line.y, advance = line.z;
    if (m == 3u) {
        float k = 6.283185307 / advance;
        float slope = curl * k * cos(k * p.x);
        return clamp(stroke / 2.0 + 0.5 - abs(p.y - curl * sin(k * p.x)) * inversesqrt(1.0 + slope * slope), 0.0, 1.0);
    }
    float center = (floor(p.x / (2.0 * stroke)) * 2.0 + 0.5) * stroke;
    return clamp(stroke / 2.0 + 0.5 - max(abs(p.x - center), abs(p.y)), 0.0, 1.0);
}
void main() {
    if (material == 0u) { color = vec4(ink.rgb * ink.a, ink.a); return; }
    if (material > 2u) { float c = decoration(material, texel) * ink.a; color = vec4(ink.rgb * c, c); return; }
    vec4 glyph = texture(atlas, texel);
    if (material == 2u) { color = glyph * ink.a; return; }
    float c = glyph.a * ink.a;
    color = vec4(ink.rgb * c, c);
}`;

interface Decorations {
    thickness: number;
    underline: number;
    band: number;
    doubleThickness: number;
    curl: number;
    strikethrough: number;
    overline: number;
}

/** Geometry in device pixels, as GridMetrics computes it from Core Text. */
export class GridMetrics {
    readonly advance: number;
    readonly rowHeight: number;
    readonly baseline: number;
    readonly paddingX: number;
    readonly paddingY: number;
    readonly decorations: Decorations;
    readonly light: number;

    constructor(
        readonly scale: number,
        readonly pointSize = 13,
        readonly family = 'ui-monospace, "SF Mono", Menlo, monospace',
    ) {
        const context = new OffscreenCanvas(1, 1).getContext("2d")!;
        context.font = `${pointSize}px ${family}`;
        const zero = context.measureText("0");
        this.advance = zero.width * scale;
        this.rowHeight = Math.max(1, Math.round(((pointSize * 18) / 14) * scale));
        this.baseline = Math.round(Math.ceil(zero.fontBoundingBoxAscent) * scale);
        this.paddingX = Math.round(12 * scale);
        this.paddingY = Math.round(10 * scale);
        // Canvas exposes no underline metrics, so these are SF Mono's post table in ems.
        const fontThickness = 0.048828125 * pointSize * scale;
        const thickness = Math.max(1, Math.ceil(fontThickness));
        const thin = Math.max(1, Math.round(thickness / 2));
        const band = Math.max(2 * thin + 1, Math.round(thickness + 2 * fontThickness));
        const center = this.baseline + 0.09765625 * pointSize * scale;
        const underline = Math.min(Math.round(center - thickness / 2), this.rowHeight - band);
        const xHeight = context.measureText("x").actualBoundingBoxAscent * scale;
        const ascender = context.measureText("l").actualBoundingBoxAscent * scale;
        const gap = underline - this.baseline;
        this.decorations = {
            thickness,
            underline,
            band,
            doubleThickness: thin,
            curl: (band - thickness) / 2,
            strikethrough: Math.round(this.baseline - xHeight / 2 - thickness / 2),
            overline: Math.max(0, Math.round(this.baseline - ascender - gap - thickness)),
        };
        // WebKit's text metrics don't bound a glyph's ink, so this counts the coverage of one row of a drawn line.
        const ink = rasterContext(Math.ceil(this.advance), this.rowHeight);
        ink.font = this.font(false, false);
        ink.fillText("│", 0, this.baseline);
        const middle = ink.getImageData(0, this.rowHeight >> 1, ink.canvas.width, 1).data;
        ink.canvas.remove();
        let coverage = 0;
        for (let i = 3; i < middle.length; i += 4) coverage += middle[i]! / 255;
        this.light = Math.max(1, Math.round(coverage));
    }

    /** Core Text's bold trait on the system's monospaced font is its semibold, weight 600. */
    font(bold: boolean, italic: boolean): string {
        return `${italic ? "italic " : ""}${bold ? "600 " : ""}${this.pointSize * this.scale}px ${this.family}`;
    }

    x(column: number): number {
        return this.paddingX + Math.round(column * this.advance);
    }
    y(row: number): number {
        return this.paddingY + row * this.rowHeight;
    }

    canvasSize(columns: number, rows: number): [number, number] {
        return [this.x(columns) + this.paddingX, this.y(rows) + this.paddingY];
    }
}

/**
 * A 2D context for rasterizing glyphs. macOS smooths text a canvas outside the document draws, which thickens
 * strokes by an amount that depends on the ink's color. A canvas in the document honors -webkit-font-smoothing,
 * so this one draws coverage as Core Text draws the Metal atlas, with smoothing off.
 */
function rasterContext(width: number, height: number): CanvasRenderingContext2D {
    const canvas = document.createElement("canvas");
    [canvas.width, canvas.height] = [width, height];
    canvas.style.cssText = "display: none; -webkit-font-smoothing: antialiased";
    document.body.append(canvas);
    return canvas.getContext("2d", { willReadFrequently: true })!;
}

interface Tile {
    uv: [number, number, number, number];
    width: number;
    isColor: boolean;
}

/**
 * One append-only RGBA page of glyph tiles on shelves. Mask tiles keep coverage in alpha, and color glyphs
 * keep their own premultiplied colors.
 */
class GlyphAtlas {
    readonly texture: WebGLTexture;
    private readonly entries = new Map<string, Tile>();
    private readonly context: CanvasRenderingContext2D;
    private nextX = 0;
    private nextY = 0;
    private shelf = 0;
    generation = 0;
    uploads = 0;

    constructor(
        private readonly gl: WebGL2RenderingContext,
        private readonly metrics: GridMetrics,
        private readonly dimension = 1024,
    ) {
        this.texture = gl.createTexture()!;
        gl.bindTexture(gl.TEXTURE_2D, this.texture);
        gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, dimension, dimension);
        for (const [key, value] of [
            [gl.TEXTURE_MIN_FILTER, gl.NEAREST],
            [gl.TEXTURE_MAG_FILTER, gl.NEAREST],
            [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE],
            [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE],
        ] as const) {
            gl.texParameteri(gl.TEXTURE_2D, key, value);
        }
        this.context = rasterContext(Math.ceil(metrics.advance * 2) + 2, metrics.rowHeight);
    }

    glyph(text: string, width: number, bold: boolean, italic: boolean): Tile {
        const key = `${text}\u0000${width}${bold ? "b" : ""}${italic ? "i" : ""}`;
        let tile = this.entries.get(key);
        if (tile) return tile;
        const w = Math.max(1, Math.ceil(this.metrics.advance * width)),
            h = this.metrics.rowHeight;
        const context = this.context;
        context.clearRect(0, 0, w, h);
        context.font = this.metrics.font(bold, italic);
        // Pure red ink keeps a mask glyph's green and blue at zero, so any other color marks a color glyph.
        context.fillStyle = "#f00";
        const advance = context.measureText(text).width;
        context.fillText(text, Math.max(0, (w - advance) / 2), this.metrics.baseline);
        const pixels = context.getImageData(0, 0, w, h).data;
        let isColor = false;
        for (let i = 0; i < pixels.length && !isColor; i += 4) isColor = pixels[i + 1]! > 0 || pixels[i + 2]! > 0;
        tile = this.place(pixels, w, h, isColor);
        this.entries.set(key, tile);
        return tile;
    }

    /** A box-drawing character drawn to fill a cell `width` pixels wide and a row tall exactly. */
    box(code: number, width: number): Tile {
        const key = `box${code}:${width}`;
        let tile = this.entries.get(key);
        if (tile) return tile;
        const h = this.metrics.rowHeight,
            context = this.context;
        if (width > context.canvas.width) context.canvas.width = width;
        context.clearRect(0, 0, width, h);
        context.save();
        drawBox(context, code, width, h, this.metrics.light);
        context.restore();
        tile = this.place(context.getImageData(0, 0, width, h).data, width, h, false);
        this.entries.set(key, tile);
        return tile;
    }

    private place(pixels: Uint8ClampedArray, width: number, height: number, isColor: boolean): Tile {
        if (this.nextX + width > this.dimension) {
            this.nextX = 0;
            this.nextY += this.shelf;
            this.shelf = 0;
        }
        if (this.nextY + height > this.dimension) {
            this.entries.clear();
            this.generation++;
            this.nextX = this.nextY = this.shelf = 0;
        }
        // getImageData unpremultiplies, and the shader blends premultiplied color like Core Graphics' bitmaps.
        for (let i = 0; i < pixels.length; i += 4) {
            const a = pixels[i + 3]! / 255;
            pixels[i]! *= a;
            pixels[i + 1]! *= a;
            pixels[i + 2]! *= a;
        }
        const gl = this.gl;
        gl.bindTexture(gl.TEXTURE_2D, this.texture);
        gl.texSubImage2D(
            gl.TEXTURE_2D,
            0,
            this.nextX,
            this.nextY,
            width,
            height,
            gl.RGBA,
            gl.UNSIGNED_BYTE,
            new Uint8Array(pixels.buffer, pixels.byteOffset, pixels.length),
        );
        this.uploads++;
        const d = this.dimension;
        const tile: Tile = {
            uv: [this.nextX / d, this.nextY / d, width / d, height / d],
            width,
            isColor,
        };
        this.nextX += width;
        this.shelf = Math.max(this.shelf, height);
        return tile;
    }
}

/** The token a core color draws with: an indexed or default slot in the color table, or a direct color. */
function token(bits: number, fallback: number): number {
    const kind = bits >>> 24;
    if (kind === 0) return fallback;
    return kind === 1 ? bits & 255 : (0x80000000 | (bits & 0xffffff)) >>> 0;
}

const decoder = new TextDecoder();

/** One row's quads, in the layout of Quad in the vertex shader. */
class RowBuilder {
    count = 0;
    blinks = false;
    readonly floats: Float32Array;
    readonly words: Uint32Array;

    constructor(
        private readonly metrics: GridMetrics,
        private readonly atlas: GlyphAtlas,
        private readonly clusters: Map<number, string>,
        scratch: ArrayBuffer,
    ) {
        this.floats = new Float32Array(scratch);
        this.words = new Uint32Array(scratch);
    }

    quad(
        x: number,
        y: number,
        width: number,
        height: number,
        u: number,
        v: number,
        uw: number,
        vh: number,
        color: number,
        material: number,
        effects: number,
    ) {
        const i = this.count++ * quadWords,
            f = this.floats,
            w = this.words;
        f[i] = x;
        f[i + 1] = y;
        f[i + 2] = width;
        f[i + 3] = height;
        f[i + 4] = u;
        f[i + 5] = v;
        f[i + 6] = uw;
        f[i + 7] = vh;
        w[i + 8] = color;
        w[i + 9] = material;
        w[i + 10] = effects;
        w[i + 11] = 0;
        if (effects & Effect.blink) this.blinks = true;
    }

    fill(x: number, y: number, width: number, height: number, color: number, effects = 0) {
        this.quad(x, y, width, height, 0, 0, 0, 0, color, Material.solid, effects);
    }

    cell(cells: Uint32Array, index: number, column: number, available: number, underCursor = false) {
        const { metrics } = this,
            base = index * 6;
        const glyph = cells[base]!,
            attributes = cells[base + 4]!;
        const width = glyph & wide ? 2 : glyph & (rightHalf | loneMark) ? 0 : 1;
        const columns = Math.min(Math.max(1, width), available);
        const x = metrics.x(column),
            w = metrics.x(column + columns) - x,
            h = metrics.rowHeight;
        let ink = token(cells[base + 1]!, Paint.foreground),
            paper = token(cells[base + 2]!, Paint.background);
        if (attributes & 16) [ink, paper] = [paper, ink];
        let underline = token(cells[base + 3]!, ink);
        if (underCursor) {
            ink = Paint.cursorInk;
            paper = Paint.cursor;
            underline = ink;
        }
        if (paper !== Paint.background) this.fill(x, 0, w, h, paper);
        if (attributes & 32) return;
        const effects = (attributes & 2 ? Effect.dim : 0) | (attributes & 8 && !underCursor ? Effect.blink : 0);
        const scalar = glyph & 0x1fffff;
        if (scalar !== 0 && scalar !== 32) {
            const tile =
                scalar >= 0x2500 && scalar <= 0x259f && !(glyph & cluster)
                    ? this.atlas.box(scalar, w)
                    : this.atlas.glyph(
                          this.clusters.get(index) ?? String.fromCodePoint(scalar),
                          Math.max(1, width),
                          (attributes & 1) !== 0,
                          (attributes & 4) !== 0,
                      );
            // Sample one atlas pixel per backing pixel, even when the cell is a pixel narrower than the tile.
            const drawn = Math.min(w, tile.width),
                [u, v, uw, vh] = tile.uv;
            this.quad(
                x,
                0,
                drawn,
                h,
                u,
                v,
                (uw * drawn) / tile.width,
                vh,
                ink,
                tile.isColor ? Material.color : Material.mask,
                effects,
            );
        }
        const line = metrics.decorations;
        const linked = cells[base + 5] !== 0;
        switch ((attributes >> 8) & 7) {
            case 0:
                if (linked) this.dashes(column, columns, underline, effects | Effect.linkMark);
                break;
            case 1:
                this.fill(x, line.underline, w, line.thickness, underline, effects);
                break;
            case 2:
                for (const y of [line.underline, line.underline + line.band - line.doubleThickness]) {
                    this.fill(x, y, w, line.doubleThickness, underline, effects);
                }
                break;
            case 3:
                this.pattern(Material.curl, x, line.underline, w, line.band, underline, effects);
                break;
            case 4:
                this.pattern(Material.dots, x, line.underline, w, line.thickness, underline, effects);
                break;
            case 5:
                this.dashes(column, columns, underline, effects);
                break;
        }
        if (attributes & 64) this.fill(x, line.strikethrough, w, line.thickness, ink, effects);
        if (attributes & 128) this.fill(x, line.overline, w, line.thickness, ink, effects);
    }

    /** Each column clears its middle third, so every dash bridges two cells and keeps the grid's rhythm. */
    dashes(column: number, columns: number, color: number, effects: number) {
        const { metrics } = this,
            line = metrics.decorations;
        for (let c = column; c < column + columns; c++) {
            const left = metrics.x(c),
                right = metrics.x(c + 1);
            const gap = Math.round((right - left) / 3),
                start = left + Math.round((right - left - gap) / 2);
            this.fill(left, line.underline, start - left, line.thickness, color, effects);
            this.fill(start + gap, line.underline, right - start - gap, line.thickness, color, effects);
        }
    }

    pattern(material: number, x: number, y: number, width: number, height: number, color: number, effects: number) {
        this.quad(x, y, width, height, x - this.metrics.x(0), -height / 2, width, height, color, material, effects);
    }
}

interface Row {
    vao: WebGLVertexArrayObject;
    buffer: WebGLBuffer;
    count: number;
    blinks: boolean;
}

/** What the rows a frame named cost to draw: how many were built, and how many glyphs went to the atlas. */
export interface DrawStats {
    built: number;
    uploads: number;
}

type Screen = Pick<
    Frame,
    "columns" | "rows" | "rowWords" | "cells" | "colors" | "clusters" | "text" | "alternate" | "cursor"
>;

export class Renderer {
    readonly gl: WebGL2RenderingContext;
    private readonly program: WebGLProgram;
    private readonly uniforms: Record<"viewport" | "palette" | "atlas" | "line", WebGLUniformLocation | null>;
    private readonly atlas: GlyphAtlas;
    private readonly palette: WebGLTexture;
    private readonly cursor: Row;
    private rows = new Map<number, Row>();
    private shape = "";
    private scratch = new ArrayBuffer(0);
    private table = new Uint8Array(262 * 4);
    private paletteKey = "";

    constructor(
        private readonly canvas: HTMLCanvasElement,
        private readonly metrics: GridMetrics,
    ) {
        const gl = canvas.getContext("webgl2", {
            antialias: false,
            alpha: false,
            preserveDrawingBuffer: true,
        });
        if (!gl) throw new Error("WebGL2 is unavailable");
        this.gl = gl;
        this.program = link(gl, vertexSource, fragmentSource);
        this.uniforms = {
            viewport: gl.getUniformLocation(this.program, "viewport"),
            palette: gl.getUniformLocation(this.program, "palette"),
            atlas: gl.getUniformLocation(this.program, "atlas"),
            line: gl.getUniformLocation(this.program, "line"),
        };
        this.atlas = new GlyphAtlas(gl, metrics);
        this.palette = gl.createTexture()!;
        gl.bindTexture(gl.TEXTURE_2D, this.palette);
        gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, 262, 1);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
        gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
        this.cursor = this.makeRow();
    }

    discardGeometry() {
        for (const row of this.rows.values()) {
            this.gl.deleteBuffer(row.buffer);
            this.gl.deleteVertexArray(row.vao);
        }
        this.rows.clear();
    }

    private makeRow(): Row {
        const gl = this.gl,
            vao = gl.createVertexArray()!,
            buffer = gl.createBuffer()!;
        gl.bindVertexArray(vao);
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
        for (const location of [0, 1, 2]) {
            gl.enableVertexAttribArray(location);
            gl.vertexAttribDivisor(location, 1);
        }
        gl.vertexAttribPointer(0, 4, gl.FLOAT, false, quadWords * 4, 0);
        gl.vertexAttribPointer(1, 4, gl.FLOAT, false, quadWords * 4, 16);
        gl.vertexAttribIPointer(2, 4, gl.UNSIGNED_INT, quadWords * 4, 32);
        gl.bindVertexArray(null);
        return { vao, buffer, count: 0, blinks: false };
    }

    private upload(row: Row, builder: RowBuilder) {
        const gl = this.gl;
        gl.bindBuffer(gl.ARRAY_BUFFER, row.buffer);
        gl.bufferData(gl.ARRAY_BUFFER, builder.words.subarray(0, builder.count * quadWords), gl.STATIC_DRAW);
        row.count = builder.count;
        row.blinks = builder.blinks;
    }

    private builder(columns: number, clusters: Map<number, string>): RowBuilder {
        // A cell is at most nine quads, and two dashes for each of its columns.
        const bytes = (columns * 3 + 9) * quadWords * 4;
        if (this.scratch.byteLength < bytes) this.scratch = new ArrayBuffer(bytes);
        return new RowBuilder(this.metrics, this.atlas, clusters, this.scratch);
    }

    /**
     * Draws `frame` and returns what it cost. `theme` supplies the colors the frame's table leaves to the
     * view: cursor ink and selection.
     */
    draw(frame: Screen, theme: ViewTheme, { blinkOpacity = 1, focused = true } = {}): DrawStats {
        const { gl, metrics } = this;
        const { columns, rows: rowCount, rowWords, cells } = frame;
        const shape = `${columns}x${rowCount}:${frame.alternate}`;
        if (shape !== this.shape) {
            this.discardGeometry();
            this.shape = shape;
        }
        this.setPalette(frame.colors, theme);
        const clusters = new Map<number, string>();
        for (let i = 0; i < frame.clusters.length; i += 3) {
            const start = frame.clusters[i + 1]!;
            clusters.set(
                frame.clusters[i]!,
                decoder.decode(frame.text.subarray(start, start + frame.clusters[i + 2]!)),
            );
        }
        const uploads = this.atlas.uploads,
            generation = this.atlas.generation;
        let built = 0;
        const next = new Map<number, Row>();
        for (let y = 0; y < rowCount; y++) {
            const key = rowWords[y * 2]!;
            let row = this.rows.get(key) ?? next.get(key);
            if (!row) {
                row = this.makeRow();
                const builder = this.builder(columns, clusters);
                for (let x = 0; x < columns;) {
                    builder.cell(cells, y * columns + x, x, columns - x);
                    x += cells[(y * columns + x) * 6]! & wide ? 2 : 1;
                }
                this.upload(row, builder);
                built++;
            }
            this.rows.delete(key);
            next.set(key, row);
        }
        this.discardGeometry();
        this.rows = next;
        // A full page started over, so rows built before it point at tiles it has since replaced.
        if (this.atlas.generation !== generation) {
            this.discardGeometry();
            return this.draw(frame, theme, { blinkOpacity, focused });
        }

        const cursor = frame.cursor;
        let cursorRow = -1;
        if (cursor.visible && cursor.row < rowCount) {
            let x = Math.min(cursor.column, columns - 1);
            const at = (column: number) => cells[(cursor.row * columns + column) * 6]!;
            if (x > 0 && at(x) & rightHalf && at(x - 1) & wide) x -= 1;
            const span = at(x) & wide ? 2 : 1;
            const builder = this.builder(2, clusters);
            const left = metrics.x(x),
                right = metrics.x(Math.min(columns, x + span)),
                h = metrics.rowHeight;
            const thickness = Math.max(1, Math.round(2 * metrics.scale));
            if (cursor.shape === "block" && !focused) {
                const edge = Math.max(1, Math.round(metrics.scale));
                builder.fill(left, 0, right - left, edge, Paint.cursor);
                builder.fill(left, h - edge, right - left, edge, Paint.cursor);
                builder.fill(left, edge, edge, h - 2 * edge, Paint.cursor);
                builder.fill(right - edge, edge, edge, h - 2 * edge, Paint.cursor);
            } else if (cursor.shape === "block") {
                builder.cell(cells, cursor.row * columns + x, x, columns - x, true);
            } else if (cursor.shape === "bar") {
                builder.fill(left, 0, Math.min(thickness, right - left), h, Paint.cursor);
            } else {
                builder.fill(left, h - thickness, right - left, thickness, Paint.cursor);
            }
            this.upload(this.cursor, builder);
            cursorRow = cursor.row;
        }

        const width = this.canvas.width,
            height = this.canvas.height;
        gl.viewport(0, 0, width, height);
        const background = this.table.subarray(Paint.background * 4, Paint.background * 4 + 3);
        gl.disable(gl.SCISSOR_TEST);
        gl.clearColor(background[0]! / 255, background[1]! / 255, background[2]! / 255, 1);
        gl.clear(gl.COLOR_BUFFER_BIT);
        gl.enable(gl.SCISSOR_TEST);
        gl.scissor(0, metrics.paddingY, width, Math.max(0, height - 2 * metrics.paddingY));
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        gl.useProgram(this.program);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, this.atlas.texture);
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, this.palette);
        gl.uniform1i(this.uniforms.atlas, 0);
        gl.uniform1i(this.uniforms.palette, 1);
        const line = metrics.decorations;
        gl.uniform4f(this.uniforms.line, line.thickness, line.curl, metrics.advance, 0);
        const drawRow = (row: Row | undefined, y: number) => {
            if (!row?.count) return;
            gl.uniform4f(this.uniforms.viewport, width, height, metrics.y(y), blinkOpacity);
            gl.bindVertexArray(row.vao);
            gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, row.count);
        };
        for (let y = 0; y < rowCount; y++) drawRow(this.rows.get(rowWords[y * 2]!), y);
        if (cursorRow >= 0) drawRow(this.cursor, cursorRow);
        gl.bindVertexArray(null);
        return { built, uploads: this.atlas.uploads - uploads };
    }

    /** The frame's 259 resolved colors, then cursor ink and selection from the theme, as Paint.table makes them. */
    private setPalette(colors: Uint32Array, theme: ViewTheme) {
        const key = colors.join() + theme.name;
        if (key === this.paletteKey) return;
        this.paletteKey = key;
        const rgb = Array.from(colors);
        const [foreground, background, cursor] = rgb.slice(256) as [number, number, number];
        // The theme's ink suits only the theme's cursor. Under a program's, keep the glyph readable.
        const cursorInk =
            cursor === theme.cursor
                ? theme.cursorInk
                : contrast(cursor, foreground) > contrast(cursor, background)
                  ? foreground
                  : background;
        rgb.push(cursorInk, theme.selection, theme.selectionInk);
        rgb.forEach((c, i) => this.table.set([(c >> 16) & 255, (c >> 8) & 255, c & 255, 255], i * 4));
        const gl = this.gl;
        gl.bindTexture(gl.TEXTURE_2D, this.palette);
        gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 262, 1, gl.RGBA, gl.UNSIGNED_BYTE, this.table);
    }
}

function luminance(c: number): number {
    const linear = (v: number) => ((v /= 255) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
    return 0.2126 * linear((c >> 16) & 255) + 0.7152 * linear((c >> 8) & 255) + 0.0722 * linear(c & 255);
}

function contrast(a: number, b: number): number {
    const [x, y] = [luminance(a), luminance(b)];
    return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
}

function link(gl: WebGL2RenderingContext, vertex: string, fragment: string): WebGLProgram {
    const program = gl.createProgram()!;
    for (const [type, source] of [
        [gl.VERTEX_SHADER, vertex],
        [gl.FRAGMENT_SHADER, fragment],
    ] as const) {
        const shader = gl.createShader(type)!;
        gl.shaderSource(shader, source);
        gl.compileShader(shader);
        if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) ?? "");
        gl.attachShader(program, shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) ?? "");
    return program;
}

// Box drawing, as BoxDrawing.swift draws it: each character fills its cell exactly from the cell's own pixels.

const table: string[] = [
    " l l",
    " h h",
    "l l ",
    "h h ",
    " l l",
    " h h",
    "l l ",
    "h h ",
    " l l",
    " h h",
    "l l ",
    "h h ",
    " ll ",
    " hl ",
    " lh ",
    " hh ",
    "  ll",
    "  lh",
    "  hl",
    "  hh",
    "ll  ",
    "lh  ",
    "hl  ",
    "hh  ",
    "l  l",
    "l  h",
    "h  l",
    "h  h",
    "lll ",
    "lhl ",
    "hll ",
    "llh ",
    "hlh ",
    "hhl ",
    "lhh ",
    "hhh ",
    "l ll",
    "l lh",
    "h ll",
    "l hl",
    "h hl",
    "h lh",
    "l hh",
    "h hh",
    " lll",
    " llh",
    " hll",
    " hlh",
    " lhl",
    " lhh",
    " hhl",
    " hhh",
    "ll l",
    "ll h",
    "lh l",
    "lh h",
    "hl l",
    "hl h",
    "hh l",
    "hh h",
    "llll",
    "lllh",
    "lhll",
    "lhlh",
    "hlll",
    "llhl",
    "hlhl",
    "hllh",
    "hhll",
    "llhh",
    "lhhl",
    "hhlh",
    "lhhh",
    "hlhh",
    "hhhl",
    "hhhh",
    " l l",
    " h h",
    "l l ",
    "h h ",
    " d d",
    "d d ",
    " dl ",
    " ld ",
    " dd ",
    "  ld",
    "  dl",
    "  dd",
    "ld  ",
    "dl  ",
    "dd  ",
    "l  d",
    "d  l",
    "d  d",
    "ldl ",
    "dld ",
    "ddd ",
    "l ld",
    "d dl",
    "d dd",
    " dld",
    " ldl",
    " ddd",
    "ld d",
    "dl l",
    "dd d",
    "ldld",
    "dldl",
    "dddd",
    " ll ",
    "  ll",
    "l  l",
    "ll  ",
    "    ",
    "    ",
    "    ",
    "   l",
    "l   ",
    " l  ",
    "  l ",
    "   h",
    "h   ",
    " h  ",
    "  h ",
    " h l",
    "l h ",
    " l h",
    "h l ",
];

function arms(code: number) {
    const [up = " ", right = " ", down = " ", left = " "] = table[code - 0x2500]!;
    return { up, right, down, left };
}

function drawBox(context: CanvasRenderingContext2D, code: number, width: number, height: number, light: number) {
    context.fillStyle = "#fff";
    context.strokeStyle = "#fff";
    let transposed = false;
    const length = () => (transposed ? height : width),
        depth = () => (transposed ? width : height);
    const fill = (x0: number, x1: number, y0: number, y1: number) => {
        if (x1 > x0 && y1 > y0) context.fillRect(x0, y0, x1 - x0, y1 - y0);
    };
    const fillAlong = ([a0, a1]: readonly [number, number], [c0, c1]: readonly [number, number]) =>
        transposed ? fill(c0, c1, a0, a1) : fill(a0, a1, c0, c1);
    // A line's pixels across an axis, centered. A double line's strokes lie either side of the light line's place.
    const band = (weight: string, across: number): [number, number] => {
        const stroke = weight === "h" ? 2 * light : light,
            start = Math.trunc((across - stroke) / 2);
        return weight === "d" ? [start - light, start + 2 * light] : [start, start + stroke];
    };
    const round = Math.round;
    if (code >= 0x2580) {
        const x = (e: number) => round((width * e) / 8),
            y = (e: number) => round((height * e) / 8);
        if (code === 0x2580) fill(0, width, 0, y(4));
        else if (code <= 0x2588) fill(0, width, y(0x2588 - code), height);
        else if (code <= 0x258f) fill(0, x(0x2590 - code), 0, height);
        else if (code === 0x2590) fill(x(4), width, 0, height);
        else if (code <= 0x2593) {
            context.globalAlpha = (code - 0x2590) / 4;
            fill(0, width, 0, height);
        } else if (code === 0x2594) fill(0, width, 0, y(1));
        else if (code === 0x2595) fill(x(7), width, 0, height);
        else {
            const quarters = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14][code - 0x2596]!;
            for (const [bit, x0, x1, y0, y1] of [
                [1, 0, x(4), 0, y(4)],
                [2, x(4), width, 0, y(4)],
                [4, 0, x(4), y(4), height],
                [8, x(4), width, y(4), height],
            ] as const) {
                if (quarters & bit) fill(x0, x1, y0, y1);
            }
        }
        return;
    }
    if ((code >= 0x2504 && code <= 0x250b) || (code >= 0x254c && code <= 0x254f)) {
        const a = arms(code),
            count = code >= 0x254c ? 2 : code >= 0x2508 ? 4 : 3;
        transposed = a.up !== " ";
        const weight = transposed ? a.up : a.left,
            n = length();
        const gap = Math.max(1, round(n / count / 4));
        for (let dash = 0; dash < count; dash++) {
            const start = round((n * dash) / count),
                end = round((n * (dash + 1)) / count);
            fillAlong([start + Math.trunc(gap / 2), end - (gap - Math.trunc(gap / 2))], band(weight, depth()));
        }
        return;
    }
    if (code >= 0x256d && code <= 0x2570) {
        const a = arms(code);
        const cx = band("l", width)[0] + light / 2,
            cy = band("l", height)[0] + light / 2;
        const radius = Math.min(cx, width - cx, cy, height - cy);
        const end = [cx, a.down === " " ? 0 : height] as const;
        context.beginPath();
        context.moveTo(a.right === " " ? 0 : width, cy);
        context.arcTo(cx, cy, end[0], end[1], radius);
        context.lineTo(end[0], end[1]);
        context.lineWidth = light;
        context.lineCap = "butt";
        context.stroke();
        return;
    }
    if (code >= 0x2571 && code <= 0x2573) {
        const reach = light / Math.hypot(width, height);
        context.beginPath();
        if (code !== 0x2572) {
            context.moveTo(width * (1 + reach), -height * reach);
            context.lineTo(-width * reach, height * (1 + reach));
        }
        if (code !== 0x2571) {
            context.moveTo(-width * reach, -height * reach);
            context.lineTo(width * (1 + reach), height * (1 + reach));
        }
        context.lineWidth = light;
        context.lineCap = "butt";
        context.stroke();
        return;
    }
    const a = arms(code);
    for (transposed of [false, true]) {
        const [left, right, up, down] = transposed ? [a.up, a.down, a.left, a.right] : [a.left, a.right, a.up, a.down];
        const n = length(),
            d = depth(),
            center = band("l", n);
        const middle = round(n / 2);
        const junction: [number, number] =
            up === " " && down === " "
                ? [middle, middle]
                : band([up, down].includes("h") ? "h" : [up, down].includes("d") ? "d" : "l", n);
        const stopsShort = up === "d" && down === "d" && left !== right;
        const leftEnd = stopsShort ? center[0] : junction[1],
            rightStart = stopsShort ? center[1] : junction[0];
        for (const [weight, isLeft] of [
            [left, true],
            [right, false],
        ] as const) {
            if (weight === " ") continue;
            const along = (end: number): [number, number] => (isLeft ? [0, end] : [end, n]);
            if (weight === "d") {
                const outer = band("d", d),
                    inner = band("l", d);
                for (const [stroke, turns] of [
                    [[outer[0], inner[0]], up === "d"],
                    [[inner[1], outer[1]], down === "d"],
                ] as const) {
                    const end = isLeft ? (turns ? center[0] : junction[1]) : turns ? center[1] : junction[0];
                    fillAlong(along(end), stroke);
                }
            } else {
                fillAlong(along(isLeft ? leftEnd : rightStart), band(weight, d));
            }
        }
    }
}
