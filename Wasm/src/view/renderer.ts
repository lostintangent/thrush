// Draws a terminal's view with WebGL2, as Sources/Thrush/Renderer draws it with Metal. The core lays out every
// row as quads, and this uploads them as they come, keeps a row's buffer while the core keeps the row, and draws
// each row at its top with the same shader.

import { type ViewExports, words } from "../wasm.ts";
import { GlyphAtlas } from "./atlas.ts";
import { css, type Font, measure } from "./font.ts";

/** A view's layout, in device pixels, from thrush_layout. */
export interface Layout {
    /** The grid that fits the canvas. */
    columns: number;
    rows: number;
    /** The canvas the terminal's grid takes. */
    width: number;
    height: number;
    /** How tall each row is, and how wide each column. */
    rowHeight: number;
    advance: number;
}

/** Where a drawing sits in the terminal's lines, in device pixels from the oldest line's top. */
export interface Place {
    /** The canvas's top. */
    position: number;
    /** Where the canvas's top shows the newest output. */
    latest: number;
    /** The top left of the cursor's cell on the canvas, which is NaN while its row isn't shown. */
    cursor: { x: number; y: number };
    /** The top left of the cell the spinner covers, and its ink, the cursor's color, `0xrrggbb`. */
    spinner: { x: number; y: number; ink: number };
    /** How many matches find has, and the current match's number, counting from the newest at 1, or 0 for none. */
    matches: [count: number, current: number];
}

const vertexShader = `#version 300 es
layout(location = 0) in vec4 rect;
layout(location = 1) in uvec4 paint;  // color token, material (solid, glyph, curl, dots), effects, glyph
uniform vec4 viewport;  // drawable size, row top, blink opacity
uniform vec4 line;  // stroke, curl, advance, the grid's left edge
uniform highp sampler2D palette;
uniform highp usampler2D tiles;
out vec2 uv;
out vec4 ink;
flat out uint material;
void main() {
    vec2 unit = vec2(gl_VertexID & 1, gl_VertexID >> 1);
    vec2 pixel = rect.xy + rect.zw * unit + vec2(0, viewport.z);
    gl_Position = vec4(pixel / viewport.xy * vec2(2, -2) + vec2(-1, 1), 0, 1);
    material = paint.y;
    if (material == 1u) {
        // A glyph samples its tile one texel for each pixel, and a color tile draws as the atlas holds it.
        uvec4 tile = texelFetch(tiles, ivec2(paint.w & 1023u, paint.w >> 10), 0);
        uv = vec2(tile.xy) + rect.zw * unit;
        if (tile.z != 0u) material = 4u;
    } else {
        // A curl or dots reads each pixel's offset from the grid's left edge and from its band's center.
        uv = vec2(rect.x - line.w, -rect.w / 2.0) + rect.zw * unit;
    }
    uint c = paint.x;
    ink = (c & 0x80000000u) != 0u ? vec4((c >> 16) & 255u, (c >> 8) & 255u, c & 255u, 255u) / 255.0
                                  : texelFetch(palette, ivec2(c, 0), 0);
    if ((paint.z & 1u) != 0u) ink.a *= 0.70;
    if ((paint.z & 2u) != 0u) ink.a *= viewport.w;
    if ((paint.z & 4u) != 0u) ink.a *= 0.5;
    if ((paint.z & 8u) != 0u) ink.a *= 0.16;
}`;

const fragmentShader = `#version 300 es
precision highp float;
in vec2 uv;
in vec4 ink;
flat in uint material;
uniform sampler2D atlas;
uniform vec4 line;
out vec4 color;
// How much of a pixel a curly or dotted underline covers. One wave spans each cell's advance, and dots are
// squares a stroke wide and a stroke apart.
float decoration(vec2 p) {
    float stroke = line.x, curl = line.y, advance = line.z;
    if (material == 2u) {
        float k = 6.283185307179586 / advance;
        float slope = curl * k * cos(k * p.x);
        return clamp(stroke / 2.0 + 0.5 - abs(p.y - curl * sin(k * p.x)) * inversesqrt(1.0 + slope * slope), 0.0, 1.0);
    }
    float center = (floor(p.x / (2.0 * stroke)) * 2.0 + 0.5) * stroke;
    return clamp(stroke / 2.0 + 0.5 - max(abs(p.x - center), abs(p.y)), 0.0, 1.0);
}
void main() {
    if (material == 0u) {
        color = vec4(ink.rgb * ink.a, ink.a);
    } else if (material == 2u || material == 3u) {
        float coverage = decoration(uv) * ink.a;
        color = vec4(ink.rgb * coverage, coverage);
    } else {
        vec4 glyph = texelFetch(atlas, ivec2(uv), 0);
        float coverage = glyph.a * ink.a;
        color = material == 4u ? glyph * ink.a : vec4(ink.rgb * coverage, coverage);
    }
}`;

/** A row's quads on the GPU, in the core's layout: a rect as four floats, then four words of paint. */
interface Row {
    vertices: WebGLVertexArrayObject;
    buffer: WebGLBuffer;
    count: number;
}

const quadWords = 8;
const keptRow = 0xffffffff;
/** The color table's length, the 256 indexed colors and then the theme's ten, as `Paint` numbers them. */
const colors = 266;

/**
 * The contexts of the renderers that have drawn and aren't disposed, in the order they last drew. WebKit keeps 16
 * contexts at most, and for a new one it loses the one drawn least recently and never restores it. So before a
 * renderer makes or takes back a context, it marks every live one as just drawn, in this order, and WebKit loses a
 * disposed view's, which it keeps until the canvas is collected, or one of the app's, and only then the live one that
 * drew least recently. A live view that loses its context anyway takes it back, at once while WebKit can keep every
 * live view's, and otherwise as it next draws, so past 16 views an idle one gives its context to a busy one.
 */
const live = new Set<WebGL2RenderingContext>();

const pixel = new Uint8Array(4);

/** Marks every live context as just drawn. Reading a pixel does, and unlike a draw, it shows the browser no new frame. */
function touch() {
    for (const gl of live) gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
}

/**
 * Draws one terminal's view into a canvas. It sets up WebGL as it first draws, so a view's first layout, which opens
 * its session's socket, waits on no shader.
 */
export class Renderer {
    /** What it draws with on the canvas's context, once it has drawn. */
    private gpu: ReturnType<typeof setUp> | undefined;
    private fontNumbers: number[];
    private scale = 0;
    private line = [0, 0, 0, 0];
    private background = [0, 0, 0];
    private style = { font: (_bold: boolean, _italic: boolean) => "", rowHeight: 0, baseline: 0, boxStroke: 0 };

    /**
     * The renderer measures the font as it is now, and again when `remeasure` says its faces have loaded. It draws on
     * `canvas` until `release` puts another in its place.
     */
    constructor(
        private readonly core: ViewExports,
        private readonly handle: number,
        public canvas: HTMLCanvasElement,
        private readonly font: Font,
    ) {
        this.fontNumbers = measure(font);
    }

    /** Measures the font again once its faces have loaded, and starts the atlas over. Lay the view out after it. */
    remeasure(): void {
        this.fontNumbers = measure(this.font);
        this.gpu?.atlas.clear();
        this.core.thrush_reset_rows(this.handle);
    }

    /**
     * Lays the view out on a canvas `width` × `height` device pixels, at `scale` device pixels for each CSS pixel,
     * whose bottom `inset` pixels something covers.
     */
    layout(width: number, height: number, scale: number, inset = 0): Layout {
        const { core, handle } = this;
        const count = core.thrush_layout(handle, width, height, inset, scale, ...(this.fontNumbers as Measured));
        const record = words(core, count);
        const floats = new Float32Array(record.buffer, record.byteOffset, count);
        if (scale !== this.scale) {
            // Every tile was drawn at the old scale, so the atlas and the core's rows start over.
            this.scale = scale;
            this.gpu?.atlas.clear();
            core.thrush_reset_rows(handle);
        }
        this.style = {
            font: (bold, italic) => css(this.font, scale, bold, italic),
            rowHeight: record[4]!,
            baseline: record[5]!,
            boxStroke: record[6]!,
        };
        this.line = [floats[8]!, floats[9]!, floats[7]!, floats[10]!];
        return {
            columns: record[0]!,
            rows: record[1]!,
            width: record[2]!,
            height: record[3]!,
            rowHeight: record[4]!,
            advance: floats[7]!,
        };
    }

    /**
     * Takes the terminal's latest output and draws it at `time`, in seconds on the clock the page draws by. Unless
     * `focused`, a block cursor outlines its cell. With `blinksCursor`, a focused cursor blinks unless the program
     * chose a steady one, and unless the page `reducesMotion`, blinking text fades. Unless `showsCursor`, as while a
     * spinner covers it, the cursor doesn't draw. Returns where the drawing sits in the terminal's lines, as the
     * viewport's position and its latest in device pixels.
     */
    draw(focused = true, time = 0, blinksCursor = false, reducesMotion = false, showsCursor = true): Place | undefined {
        const core = this.core;
        const count = core.thrush_draw(
            this.handle,
            showsCursor ? 1 : 0,
            focused ? 1 : 0,
            time,
            blinksCursor ? 1 : 0,
            reducesMotion ? 1 : 0,
        );
        // A view has nothing to draw before its first layout, and sets up nothing.
        if (count === 0) return;
        if (!this.gpu) {
            touch();
            this.gpu = setUp(this.canvas);
        }
        const gpu = this.gpu,
            { gl, atlas } = gpu;
        live.delete(gl);
        live.add(gl);
        // A lost context draws nothing. The renderer asks for it back, and once the browser restores it, `restore` has
        // the core build every row.
        if (gl.isContextLost()) {
            this.takeBack();
            return;
        }
        const fresh = atlas.empty;
        // The drawing stays in the module's memory until the next call into it, and its quads go to the GPU from
        // there.
        const drawing = words(core, count);
        const floats = new Float32Array(drawing.buffer, drawing.byteOffset, count);
        const [flags, clipTop, clipBottom, firstGlyph, glyphCount, rowCount] = drawing;
        const cursorTop = floats[6]!,
            cursorCount = drawing[7]!,
            place = {
                position: drawing[8]!,
                latest: drawing[9]!,
                cursor: { x: floats[11]!, y: floats[12]! },
                spinner: { x: floats[13]!, y: floats[14]!, ink: drawing[15]! },
                matches: [drawing[16]!, drawing[17]!] as [number, number],
            },
            opacity = floats[10]!;
        let at = 18;
        if (flags! & 1) {
            const table = new Uint8Array(colors * 4);
            for (let index = 0; index < colors; index++) {
                const color = drawing[at + index]!;
                table.set([color >>> 16, (color >>> 8) & 255, color & 255, 255], index * 4);
            }
            this.background = [table[257 * 4]!, table[257 * 4 + 1]!, table[257 * 4 + 2]!];
            gl.bindTexture(gl.TEXTURE_2D, gpu.palette);
            gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, colors, 1, gl.RGBA, gl.UNSIGNED_BYTE, table);
            at += colors;
        }
        const next = new Map<number, Row>();
        const visible: [Row, number][] = [];
        for (let index = 0; index < rowCount!; index++) {
            const id = drawing[at]!,
                top = floats[at + 1]!,
                quads = drawing[at + 2]!;
            at += 3;
            let row = next.get(id) ?? gpu.rows.get(id);
            if (quads !== keptRow) {
                row ??= gpu.spares.pop() ?? makeRow(gl);
                upload(gl, row, drawing, at, quads);
                at += quads * quadWords;
            }
            if (!row) continue;
            gpu.rows.delete(id);
            next.set(id, row);
            visible.push([row, top]);
        }
        gpu.spares.push(...gpu.rows.values());
        gpu.rows = next;
        if (cursorCount) upload(gl, gpu.cursor, drawing, at, cursorCount);
        at += cursorCount * quadWords;
        if (!atlas.add(firstGlyph!, firstGlyph! + glyphCount!, drawing, at, this.style)) {
            // The page can't hold the drawing's new glyphs, so it starts over before drawing any. The core numbers
            // glyphs from 0 again and builds every row. A page starts small, since most views show few glyphs, and
            // a larger one starts in its place until it's 2048 pixels on a side, and after that only when a page
            // that just started over can't hold one drawing's glyphs.
            atlas.clear(fresh || atlas.dimension < 2048);
            core.thrush_reset_rows(this.handle);
            return this.draw(focused, time, blinksCursor, reducesMotion, showsCursor);
        }

        const { width, height } = this.canvas;
        gl.viewport(0, 0, width, height);
        gl.disable(gl.SCISSOR_TEST);
        const [red, green, blue] = this.background;
        gl.clearColor(red! / 255, green! / 255, blue! / 255, 1);
        gl.clear(gl.COLOR_BUFFER_BIT);
        if (clipBottom! > clipTop!) {
            // GL counts the scissor's rows up from the bottom.
            gl.enable(gl.SCISSOR_TEST);
            gl.scissor(0, height - clipBottom!, width, clipBottom! - clipTop!);
        }
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, atlas.page);
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, gpu.palette);
        gl.activeTexture(gl.TEXTURE2);
        gl.bindTexture(gl.TEXTURE_2D, atlas.tiles);
        gl.uniform4fv(gpu.uniforms.line, this.line);
        const drawRow = (row: Row, top: number) => {
            gl.uniform4f(gpu.uniforms.viewport, width, height, top, opacity);
            gl.bindVertexArray(row.vertices);
            gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, row.count);
        };
        for (const [row, top] of visible) if (row.count) drawRow(row, top);
        if (flags! & 2 && cursorCount) drawRow(gpu.cursor, cursorTop);
        return place;
    }

    /** Sets up the context again once the browser restores it, and has the core build every row for it. */
    restore() {
        this.gpu?.atlas.dispose();
        this.gpu = setUp(this.canvas);
        this.core.thrush_reset_rows(this.handle);
    }

    /** Hears that the browser lost the canvas's context, and takes it back while the browser can keep every live one. */
    lost() {
        if (live.size <= 16) setTimeout(() => this.takeBack());
    }

    /**
     * Gives up the context and the memory it draws with, as while the view is hidden, and puts a new canvas in the
     * canvas's place, which sets up a context as it next draws. The browser gives a lost context back only in a later
     * task, and a new canvas's at once, so a view that shows again draws before the page paints it. Returns whether it
     * gave one up.
     */
    release(): boolean {
        if (!this.gpu) return false;
        this.dispose();
        const canvas = this.canvas.cloneNode() as HTMLCanvasElement;
        this.canvas.replaceWith(canvas);
        this.canvas = canvas;
        this.gpu = undefined;
        this.core.thrush_reset_rows(this.handle);
        return true;
    }

    /** Asks for a live context back that the browser lost and won't restore itself, as WebKit won't one it recycled. */
    private takeBack() {
        if (!this.gpu || !live.has(this.gpu.gl)) return;
        touch();
        this.gpu.lose?.restoreContext();
    }

    /**
     * Removes the atlas's canvas from the document and loses the context, if it set one up. The renderer draws nothing
     * afterward. WebKit keeps a lost context's drawing buffer until it collects the canvas, so the canvas shrinks to a
     * pixel first, which frees the buffer at once.
     */
    dispose() {
        if (!this.gpu) return;
        live.delete(this.gpu.gl);
        this.gpu.atlas.dispose();
        this.canvas.width = this.canvas.height = 1;
        if (!this.gpu.gl.isContextLost()) this.gpu.lose?.loseContext();
    }
}

/**
 * Sets up the canvas's context to draw a view, with the shaders, the glyph atlas, the palette, the cursor's row, the
 * rows it keeps and what loses it, which a context has only until it's lost. A context that's already lost links no
 * program, and the renderer draws nothing until the browser restores it.
 */
function setUp(canvas: HTMLCanvasElement) {
    const gl = canvas.getContext("webgl2", { alpha: false, antialias: false, depth: false });
    if (!gl) throw new Error("WebGL2 is unavailable");
    const program = link(gl);
    const uniform = (name: string) => program && gl.getUniformLocation(program, name);
    gl.useProgram(program);
    for (const [name, unit] of [
        ["atlas", 0],
        ["palette", 1],
        ["tiles", 2],
    ] as const) {
        gl.uniform1i(uniform(name), unit);
    }
    const atlas = new GlyphAtlas(gl);
    const palette = gl.createTexture()!;
    gl.bindTexture(gl.TEXTURE_2D, palette);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, colors, 1);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    return {
        gl,
        lose: gl.getExtension("WEBGL_lose_context"),
        program,
        uniforms: { viewport: uniform("viewport"), line: uniform("line") },
        atlas,
        palette,
        cursor: makeRow(gl),
        rows: new Map<number, Row>(),
        spares: [] as Row[],
    };
}

function makeRow(gl: WebGL2RenderingContext): Row {
    const vertices = gl.createVertexArray()!,
        buffer = gl.createBuffer()!;
    gl.bindVertexArray(vertices);
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 4, gl.FLOAT, false, quadWords * 4, 0);
    gl.vertexAttribDivisor(0, 1);
    gl.enableVertexAttribArray(1);
    gl.vertexAttribIPointer(1, 4, gl.UNSIGNED_INT, quadWords * 4, 16);
    gl.vertexAttribDivisor(1, 1);
    return { vertices, buffer, count: 0 };
}

function upload(gl: WebGL2RenderingContext, row: Row, drawing: Uint32Array, start: number, count: number) {
    row.count = count;
    if (!count) return;
    gl.bindBuffer(gl.ARRAY_BUFFER, row.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, drawing, gl.STATIC_DRAW, start, count * quadWords);
}

type Measured = [number, number, number, number, number, number, number, number, number, number, number, number];

/** Compiles and links the view's shaders, or returns null once the context is lost, which gives null for each. */
function link(gl: WebGL2RenderingContext): WebGLProgram | null {
    const program = gl.createProgram();
    if (!program) return null;
    for (const [type, source, name] of [
        [gl.VERTEX_SHADER, vertexShader, "vertex"],
        [gl.FRAGMENT_SHADER, fragmentShader, "fragment"],
    ] as const) {
        const shader = gl.createShader(type);
        if (!shader) return null;
        gl.shaderSource(shader, source);
        gl.compileShader(shader);
        if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS) && !gl.isContextLost())
            throw new Error(`The view's ${name} shader didn't compile: ${gl.getShaderInfoLog(shader)}`);
        gl.attachShader(program, shader);
    }
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS) && !gl.isContextLost())
        throw new Error(`The view's shaders didn't link: ${gl.getProgramInfoLog(program)}`);
    return program;
}
