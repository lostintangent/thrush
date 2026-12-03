import { rasterContext } from "./font.ts";

/** What a glyph's key needs from the layout to draw its tile: the CSS fonts and the row's pixels. */
export interface GlyphStyle {
    font(bold: boolean, italic: boolean): string;
    rowHeight: number;
    baseline: number;
    boxStroke: number;
}

/** A tile's x and y in the page, and 1 when it keeps its own colors. The tile table holds one for each glyph number. */
type Tile = [number, number, number];

const tableWidth = 1024,
    tableRows = 32;

/**
 * One RGBA page of glyph tiles on shelves, each a row tall, in premultiplied color. A text tile keeps its
 * coverage in alpha, and a color glyph such as an emoji keeps its own colors. The tile table tells the shader
 * where each glyph number's tile is.
 */
export class GlyphAtlas {
    page!: WebGLTexture;
    readonly tiles: WebGLTexture;
    dimension: number;
    private readonly table = new Uint16Array(tableWidth * tableRows * 4);
    private readonly entries = new Map<string, Tile>();
    private readonly context = rasterContext();
    private nextX = 0;
    private nextY = 0;
    private shelf = 0;
    uploads = 0;

    constructor(
        private readonly gl: WebGL2RenderingContext,
        dimension = 2048,
    ) {
        this.dimension = dimension;
        this.tiles = texture(gl, gl.RGBA16UI, tableWidth, tableRows);
        this.clear();
    }

    /** Removes the canvas glyphs are drawn in from the document. */
    dispose() {
        this.context.canvas.remove();
    }

    /** Whether nothing has been drawn on the page since it was cleared. */
    get empty(): boolean {
        return this.entries.size === 0;
    }

    /** Starts the page over, at twice the size when `grow`, up to the largest the GPU takes. */
    clear(grow = false) {
        const gl = this.gl;
        if (grow) this.dimension = Math.min(this.dimension * 2, gl.getParameter(gl.MAX_TEXTURE_SIZE));
        if (grow || !this.page) {
            if (this.page) gl.deleteTexture(this.page);
            this.page = texture(gl, gl.RGBA8, this.dimension, this.dimension);
        }
        this.entries.clear();
        this.nextX = this.nextY = this.shelf = 0;
    }

    /**
     * Gives glyph `number` the tile for the key in `words` at `start`, and returns where the next key starts, or
     * -1 when the page or the table is full.
     */
    add(number: number, words: Uint32Array, start: number, style: GlyphStyle): number {
        const kind = words[start]!;
        const end = start + (kind & 255 ? 3 + words[start + 2]! : 4 + Math.ceil(words[start + 3]! / 4));
        if (number >= tableWidth * tableRows) return -1;
        const key = words.subarray(start, end).join();
        let tile = this.entries.get(key);
        if (!tile) {
            const width = words[start + 1]!,
                height = style.rowHeight;
            if (this.nextX + width > this.dimension) {
                this.nextX = 0;
                this.nextY += this.shelf;
                this.shelf = 0;
            }
            if (this.nextY + height > this.dimension || width > this.dimension) return -1;
            const context = this.context;
            if (context.canvas.width < width || context.canvas.height < height) {
                context.canvas.width = Math.max(context.canvas.width, width);
                context.canvas.height = Math.max(context.canvas.height, height);
            }
            context.clearRect(0, 0, width, height);
            if (kind & 255) box(context, words, start + 3, end, style.boxStroke);
            else text(context, words, start, style);
            const pixels = context.getImageData(0, 0, width, height).data;
            let isColor = false;
            for (let index = 0; index < pixels.length; index += 4) {
                // Text draws in pure red, so any green or blue marks a color glyph.
                if (!(kind & 255) && (pixels[index + 1]! > 0 || pixels[index + 2]! > 0)) isColor = true;
                // The canvas gives colors without their alpha applied, and the shader blends them premultiplied.
                const alpha = pixels[index + 3]! / 255;
                pixels[index]! *= alpha;
                pixels[index + 1]! *= alpha;
                pixels[index + 2]! *= alpha;
            }
            const gl = this.gl;
            gl.bindTexture(gl.TEXTURE_2D, this.page);
            gl.texSubImage2D(
                gl.TEXTURE_2D,
                0,
                this.nextX,
                this.nextY,
                width,
                height,
                gl.RGBA,
                gl.UNSIGNED_BYTE,
                pixels,
            );
            tile = [this.nextX, this.nextY, isColor ? 1 : 0];
            this.entries.set(key, tile);
            this.nextX += width;
            this.shelf = Math.max(this.shelf, height);
            this.uploads += 1;
        }
        this.table.set(tile, number * 4);
        return end;
    }

    /** Sends the table's entries for glyph numbers `first` up to `end` to the GPU. */
    commit(first: number, end: number) {
        if (end <= first) return;
        const gl = this.gl,
            top = Math.floor(first / tableWidth),
            rows = Math.ceil(end / tableWidth) - top;
        gl.bindTexture(gl.TEXTURE_2D, this.tiles);
        gl.texSubImage2D(
            gl.TEXTURE_2D,
            0,
            0,
            top,
            tableWidth,
            rows,
            gl.RGBA_INTEGER,
            gl.UNSIGNED_SHORT,
            this.table,
            top * tableWidth * 4,
        );
    }
}

/** Draws a text key in red, centered in its tile on the baseline. */
function text(context: CanvasRenderingContext2D, words: Uint32Array, start: number, style: GlyphStyle) {
    const kind = words[start]!,
        width = words[start + 1]!;
    const bytes = new Uint8Array(words.buffer, words.byteOffset + (start + 4) * 4, words[start + 3]!);
    const characters = decoder.decode(bytes);
    context.font = style.font((kind & 256) !== 0, (kind & 512) !== 0);
    context.fillStyle = "#f00";
    const advance = context.measureText(characters).width;
    // Core Text on a Retina screen puts a glyph on the half pixel at or before its origin, and browsers round
    // theirs their own ways, so the origin starts on that half pixel for every browser to draw where the Mac does.
    context.fillText(characters, Math.floor(Math.max(0, width - advance)) / 2, style.baseline);
}

/** Draws a box-drawing key's shapes in white, from the words between `start` and `end`. */
function box(context: CanvasRenderingContext2D, words: Uint32Array, start: number, end: number, stroke: number) {
    const floats = new Float32Array(words.buffer, words.byteOffset, words.length);
    context.fillStyle = context.strokeStyle = "#fff";
    context.lineWidth = stroke;
    context.lineCap = "butt";
    for (let at = start; at < end;) {
        if (words[at] === 0) {
            const x = words[at + 1]!,
                y = words[at + 3]!;
            context.globalAlpha = floats[at + 5]!;
            context.fillRect(x, y, words[at + 2]! - x, words[at + 4]! - y);
            context.globalAlpha = 1;
            at += 6;
            continue;
        }
        const steps = words[at + 1]!;
        context.beginPath();
        at += 2;
        for (let step = 0; step < steps; step++) {
            const kind = words[at]!,
                f = (offset: number) => floats[at + 1 + offset]!;
            if (kind === 0) context.moveTo(f(0), f(1));
            else if (kind === 1) context.lineTo(f(0), f(1));
            else context.arcTo(f(0), f(1), f(2), f(3), f(4));
            at += kind === 2 ? 6 : 3;
        }
        context.stroke();
    }
}

function texture(gl: WebGL2RenderingContext, format: number, width: number, height: number): WebGLTexture {
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texStorage2D(gl.TEXTURE_2D, 1, format, width, height);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return texture;
}

const decoder = new TextDecoder();
