/** What a glyph's key needs from the layout to draw its tile: the CSS fonts and the row's pixels. */
export interface GlyphStyle {
    font(bold: boolean, italic: boolean): string;
    rowHeight: number;
    baseline: number;
    boxStroke: number;
}

/**
 * A tile's x and y in the page, and its kind, 1 for text and 2 for a glyph that keeps its own colors. A tile table
 * holds one for each glyph number, and a glyph the page or the table can't hold has kind 0 and draws nothing.
 */
type Tile = [number, number, number];

const none: Tile = [0, 0, 0];

/** A glyph new to the page: its tile, its width, and where its key starts and ends in a drawing's words. */
interface Placed {
    tile: Tile;
    width: number;
    start: number;
    end: number;
}

const tableWidth = 1024,
    tableRows = 32;

/**
 * The canvas every atlas draws its new glyphs on, made as the first one does. It's outside the document, where a browser
 * smooths text as it does the page's own.
 */
let raster: OffscreenCanvasRenderingContext2D | undefined;

/** A view's tile table, the tile of each of its glyph numbers, for the shader and as it's built here. */
export type TileTable = ReturnType<typeof tileTable>;

export function tileTable(gl: WebGL2RenderingContext) {
    return {
        texture: texture(gl, gl.RGBA16UI, tableWidth, tableRows),
        entries: new Uint16Array(tableWidth * tableRows * 4),
    };
}

/**
 * One RGBA page of glyph tiles on shelves, each a row tall, which every view in a font shares. Smoothing thickens light
 * ink more than dark, so a text tile keeps what light ink covers in alpha and what dark ink covers in green, and the
 * shader mixes the two by `smoothing`. A color glyph such as an emoji keeps its own colors, premultiplied. Each view's
 * tile table tells the shader where its glyph numbers' tiles are.
 *
 * New glyphs draw on a canvas two shelves tall, each at its tile's place across the page, in light ink on the top shelf
 * and dark ink below. A shelf of them is read back at once and goes to the page as one tile row.
 */
export class GlyphAtlas {
    page!: WebGLTexture;
    dimension = 512;
    /** How many times the page has started over, which tells a view its tiles are gone. */
    generation = 0;
    private readonly entries = new Map<string, Tile>();
    private readonly context = (raster ??= new OffscreenCanvas(1, 1).getContext("2d", { willReadFrequently: true })!);
    private nextX = 0;
    private nextY = 0;
    private shelf = 0;
    private readonly largest: number;
    /** How much smoothing thickens text in 16 grays from black to white, as a share of how much it thickens white. */
    readonly smoothing: Float32Array;

    constructor(
        private readonly gl: WebGL2RenderingContext,
        style: GlyphStyle,
    ) {
        this.largest = gl.getParameter(gl.MAX_TEXTURE_SIZE);
        this.smoothing = smoothing(style);
        this.clear();
    }

    /** Frees the page. */
    dispose() {
        this.gl.deleteTexture(this.page);
    }

    /** Whether nothing has been drawn on the page since it was cleared. */
    get empty(): boolean {
        return this.entries.size === 0;
    }

    /** Starts the page over, at twice the size when `grow`, up to the largest the GPU takes. */
    clear(grow = false) {
        const gl = this.gl;
        if (grow) this.dimension = Math.min(this.dimension * 2, this.largest);
        if (grow || !this.page) {
            if (this.page) gl.deleteTexture(this.page);
            this.page = texture(gl, gl.RGBA8, this.dimension, this.dimension);
        }
        this.entries.clear();
        this.nextX = this.nextY = this.shelf = 0;
        this.generation++;
    }

    /**
     * Gives a view's glyph numbers `first` up to `end` the tiles for the keys in `words` from `start`, and sends their
     * entries in its tile `table` to the GPU. Returns false, having drawn none of them, when the page or the table
     * can't hold them all, and then the page must start over. A page that just started over draws the ones it can
     * hold instead once growing wouldn't help, as it's as large as the GPU takes or the table is what's full.
     */
    add(first: number, end: number, words: Uint32Array, start: number, style: GlyphStyle, table: TileTable): boolean {
        const last = Math.min(end, tableWidth * tableRows),
            partial = this.empty && (this.dimension === this.largest || last < end);
        if (last < end && !partial) return false;
        const height = style.rowHeight,
            tiles: Tile[] = [],
            placed: Placed[] = [];
        // Every new glyph finds its tile before any draws, so a drawing the page can't hold costs no drawing.
        for (let number = first, at = start; number < last; number++) {
            const kind = words[at]!,
                keyEnd = at + (kind & 255 ? 3 + words[at + 2]! : 4 + Math.ceil(words[at + 3]! / 4)),
                key = words.subarray(at, keyEnd).join();
            let tile = this.entries.get(key);
            if (!tile) {
                const width = words[at + 1]!;
                if (this.nextX + width > this.dimension) {
                    this.nextX = 0;
                    this.nextY += this.shelf;
                    this.shelf = 0;
                }
                if (this.nextY + height <= this.dimension && width <= this.dimension) {
                    tile = [this.nextX, this.nextY, 1];
                    this.entries.set(key, tile);
                    placed.push({ tile, width, start: at, end: keyEnd });
                    this.nextX += width;
                    this.shelf = Math.max(this.shelf, height);
                } else if (partial) tile = none;
                else return false;
            }
            tiles.push(tile);
            at = keyEnd;
        }

        const canvas = this.context.canvas;
        if (canvas.width < this.dimension || canvas.height < 2 * height) {
            canvas.width = Math.max(canvas.width, this.dimension);
            canvas.height = Math.max(canvas.height, 2 * height);
        }
        for (let from = 0, index = 0; from < placed.length; from = index) {
            const [left, y] = placed[from]!.tile;
            while (placed[index]?.tile[1] === y) this.draw(placed[index++]!, left, words, style);
            this.upload(placed.slice(from, index), height);
        }
        tiles.forEach((tile, index) => table.entries.set(tile, (first + index) * 4));
        this.commit(table, first, last);
        return true;
    }

    /**
     * Draws a new glyph on both of the canvas's shelves, as far from their left as its tile is from the shelf's first
     * new tile at `left`, and nowhere outside its tile.
     */
    private draw({ tile, width, start, end }: Placed, left: number, words: Uint32Array, style: GlyphStyle) {
        const context = this.context,
            x = tile[0] - left,
            height = style.rowHeight;
        for (const [y, ink] of [
            [0, "#fff"],
            [height, "#000"],
        ] as const) {
            context.save();
            context.beginPath();
            context.rect(x, y, width, height);
            context.clip();
            context.clearRect(x, y, width, height);
            context.translate(x, y);
            context.fillStyle = context.strokeStyle = ink;
            if (words[start]! & 255) box(context, words, start + 3, end, style.boxStroke);
            else text(context, words, start, style);
            context.restore();
        }
    }

    /**
     * Sends the canvas's glyphs `placed`, side by side on one shelf, to their tiles in the page, and marks the ones
     * that drew in their own colors.
     */
    private upload(placed: Placed[], height: number) {
        const [left, y] = placed[0]!.tile,
            last = placed.at(-1)!,
            width = last.tile[0] + last.width - left,
            drawn = this.context.getImageData(0, 0, width, 2 * height).data,
            dark = width * height * 4,
            pixels = new Uint8Array(dark);
        for (const glyph of placed) {
            const x = glyph.tile[0] - left;
            if (colored(drawn, width, height, x, glyph.width)) glyph.tile[2] = 2;
            for (let row = x * 4; row < dark; row += width * 4) {
                for (let index = row; index < row + glyph.width * 4; index += 4) {
                    const alpha = drawn[index + 3]!;
                    if (glyph.tile[2] === 2) {
                        // The canvas gives its colors back unpremultiplied, and the shader blends them premultiplied.
                        for (let channel = index; channel < index + 3; channel++) {
                            pixels[channel] = (drawn[channel]! * alpha + 127) / 255;
                        }
                    } else pixels[index + 1] = drawn[dark + index + 3]!;
                    pixels[index + 3] = alpha;
                }
            }
        }
        const gl = this.gl;
        gl.bindTexture(gl.TEXTURE_2D, this.page);
        gl.texSubImage2D(gl.TEXTURE_2D, 0, left, y, width, height, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
    }

    /** Sends a tile table's entries for glyph numbers `first` up to `end` to the GPU. */
    private commit(table: TileTable, first: number, end: number) {
        if (end <= first) return;
        const gl = this.gl,
            top = Math.floor(first / tableWidth),
            rows = Math.ceil(end / tableWidth) - top;
        gl.bindTexture(gl.TEXTURE_2D, table.texture);
        gl.texSubImage2D(
            gl.TEXTURE_2D,
            0,
            0,
            top,
            tableWidth,
            rows,
            gl.RGBA_INTEGER,
            gl.UNSIGNED_SHORT,
            table.entries,
            top * tableWidth * 4,
        );
    }
}

/**
 * Whether the glyph `width` wide at `x` in `pixels`, rows `stride` wide, drew in its own colors. Light ink's `height`
 * rows are above dark ink's, and only a color glyph draws a pixel the same in both.
 */
function colored(pixels: Uint8ClampedArray, stride: number, height: number, x: number, width: number): boolean {
    const dark = stride * height * 4;
    for (let row = x * 4; row < dark; row += stride * 4) {
        for (let index = row; index < row + width * 4; index += 4) {
            if (pixels[index + 3]! && pixels[dark + index + 3]! && pixels[index + 1] === pixels[dark + index + 1]) {
                return true;
            }
        }
    }
    return false;
}

/**
 * Draws a text key on the baseline, centered in the width its columns take. A glyph wider than its columns
 * keeps its size while its ink fits its tile, as near their middle as the tile allows, and otherwise shrinks about the
 * row's middle until its ink fits.
 */
function text(context: OffscreenCanvasRenderingContext2D, words: Uint32Array, start: number, style: GlyphStyle) {
    const kind = words[start]!,
        room = words[start + 1]!,
        width = words[start + 2]!;
    const bytes = new Uint8Array(words.buffer, words.byteOffset + (start + 4) * 4, words[start + 3]!);
    const characters = decoder.decode(bytes);
    context.font = style.font((kind & 256) !== 0, (kind & 512) !== 0);
    const advance = context.measureText(characters).width;
    if (advance <= width) {
        // Core Text on a Retina screen puts a glyph on the half pixel at or before its origin, and browsers round
        // theirs their own ways, so the origin starts on that half pixel for every browser to draw where the Mac does.
        context.fillText(characters, Math.floor(width - advance) / 2, style.baseline);
        return;
    }
    const [left, right] = ink(context.font, characters, advance, style),
        inked = right - left;
    if (inked > room) {
        const scale = room / inked;
        context.translate(0, (style.rowHeight / 2) * (1 - scale));
        context.scale(scale, scale);
    }
    context.fillText(characters, Math.max(0, (width - inked) / 2) - left, style.baseline);
}

/**
 * Where the ink of `characters` starts and ends from its origin, in whole pixels. WebKit's text metrics give a glyph's
 * advance for its ink, so the ink's found by drawing it.
 */
function ink(font: string, characters: string, advance: number, style: GlyphStyle): [number, number] {
    const margin = style.rowHeight,
        width = Math.ceil(advance) + 2 * margin;
    // A new size clears the canvas and its state.
    [scratch.canvas.width, scratch.canvas.height] = [width, style.rowHeight];
    scratch.font = font;
    scratch.fillText(characters, margin, style.baseline);
    const pixels = scratch.getImageData(0, 0, width, style.rowHeight).data;
    let left = width,
        right = 0;
    for (let index = 3; index < pixels.length; index += 4) {
        if (!pixels[index]) continue;
        const x = (index >> 2) % width;
        [left, right] = [Math.min(left, x), Math.max(right, x + 1)];
    }
    return right > left ? [left - margin, right - margin] : [0, advance];
}

/** Draws a box-drawing key's shapes, from the words between `start` and `end`. */
function box(
    context: OffscreenCanvasRenderingContext2D,
    words: Uint32Array,
    start: number,
    end: number,
    stroke: number,
) {
    const floats = new Float32Array(words.buffer, words.byteOffset, words.length);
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

/**
 * How much smoothing thickens text in 16 grays from black to white, as a share of how much it thickens white, from the
 * digits drawn a row apart in each.
 */
function smoothing(style: GlyphStyle): Float32Array {
    const font = style.font(false, false),
        height = style.rowHeight;
    scratch.font = font;
    const width = Math.ceil(scratch.measureText("0123456789").width);
    // A new size clears the canvas and its state.
    [scratch.canvas.width, scratch.canvas.height] = [width, 16 * height];
    scratch.font = font;
    for (let step = 0; step < 16; step++) {
        scratch.fillStyle = `rgb(${step * 17} ${step * 17} ${step * 17})`;
        scratch.fillText("0123456789", 0, step * height + style.baseline);
    }
    const pixels = scratch.getImageData(0, 0, width, 16 * height).data,
        inks = new Float32Array(16);
    for (let index = 3; index < pixels.length; index += 4)
        inks[Math.floor(index / (width * height * 4))]! += pixels[index]!;
    const white = inks[15]! - inks[0]!;
    return inks.map((ink) => (white > 0 ? (ink - inks[0]!) / white : 0));
}

export function texture(gl: WebGL2RenderingContext, format: number, width: number, height: number): WebGLTexture {
    const texture = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texStorage2D(gl.TEXTURE_2D, 1, format, width, height);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return texture;
}

const decoder = new TextDecoder(),
    scratch = new OffscreenCanvas(1, 1).getContext("2d", { willReadFrequently: true })!;
