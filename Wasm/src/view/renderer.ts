// Draws a terminal's view with WebGL2, as Sources/Thrush/Renderer draws it with Metal. The core lays out every
// row as quads, and this uploads them as they come, keeps a row's buffer while the core keeps the row, and draws
// each row at its top with the same shader.

import { type ViewExports, words } from "../wasm.ts";
import { GlyphAtlas, texture, tileTable } from "./atlas.ts";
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

/** Where a frame sits in the terminal's lines, in device pixels from the oldest line's top. */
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

// A text tile holds what light ink covers in alpha and what dark ink covers in green. The vertex shader finds how far
// its ink is toward light on the atlas's smoothing, at the step of the ink's luminance, and the fragment shader mixes
// the two.
const vertexShader = `#version 300 es
layout(location = 0) in vec4 rect;
layout(location = 1) in uvec4 paint;  // color token, material (solid, glyph, curl, dots, capsule, image), effects, glyph
uniform vec4 viewport;  // drawable size, row top, blink opacity
uniform vec4 line;  // stroke, curl, advance, the grid's left edge
uniform highp sampler2D palette;
uniform highp usampler2D tiles;
uniform float smoothing[5];
uniform bool encodedLuminance;
uniform vec4 overlay;  // scale, the point it grows from, opacity
uniform uint image;  // the image whose quads draw, or 0 for every other quad
out vec2 uv;
out vec4 ink;
flat out float light;
flat out uint material;
flat out vec4 bounds;  // the glyph's tile, inset half a texel, or a capsule's half size
void main() {
    vec2 unit = vec2(gl_VertexID & 1, gl_VertexID >> 1);
    vec2 pixel = rect.xy + rect.zw * unit + vec2(0, viewport.z);
    pixel = overlay.yz + (pixel - overlay.yz) * overlay.x;
    gl_Position = vec4(pixel / viewport.xy * vec2(2, -2) + vec2(-1, 1), 0, 1);
    if ((paint.y == 6u ? paint.w : 0u) != image) gl_Position = vec4(2, 2, 2, 1);
    uint c = paint.x;
    // An image's paint is its place in its box, so its ink is white, which keeps only the effects' opacity.
    ink = paint.y == 6u ? vec4(1)
        : (c & 0x80000000u) != 0u ? vec4((c >> 16) & 255u, (c >> 8) & 255u, c & 255u, 255u) / 255.0
        : vec4(texelFetch(palette, ivec2(c, 0), 0).bgr, 1);
    ink.a *= overlay.w;
    if ((paint.z & 1u) != 0u) ink.a *= 0.70;
    if ((paint.z & 2u) != 0u) ink.a *= viewport.w;
    if ((paint.z & 4u) != 0u) ink.a *= 0.5;
    if ((paint.z & 8u) != 0u) ink.a *= 0.16;
    // How far text in this ink thickens toward light ink. Core Text smooths in steps, at the ink's luminance rounded
    // to a quarter, so the ink takes the atlas's smoothing at its step.
    float luminance = dot(pow(ink.rgb, vec3(2.2)), vec3(0.2126, 0.7152, 0.0722));
    light = smoothing[int(round(luminance * 4.0))];
    if (encodedLuminance) {
        // Chrome draws text with Skia, which smooths in steps of a coarser luminance. It keeps three bits of each
        // channel and halves them, then weighs them without linearizing and keeps three bits again
        // (SkTypeface_Mac::onFilterRec and SkScalerContext::PreprocessRec). That leaves four steps.
        uvec3 level = uvec3(ink.rgb * 255.0 + 0.5) >> 6u;
        level = level * 36u + (level >> 1u);
        light = smoothing[(54u * level.r + 183u * level.g + 19u * level.b) >> 13u];
    }
    material = paint.y;
    if (material == 1u) {
        // A glyph samples its tile one texel for each pixel, and a color tile draws as the atlas holds it. A glyph
        // the page or its table couldn't hold has no tile, and draws nothing.
        uvec4 tile = texelFetch(tiles, ivec2(paint.w & 1023u, paint.w >> 10), 0);
        uv = vec2(tile.xy) + rect.zw * unit;
        bounds = vec4(vec2(tile.xy) + 0.5, vec2(tile.xy) + rect.zw - 0.5);
        if (tile.z == 2u) material = 4u;
        if (tile.z == 0u) ink = vec4(0);
    } else if (material == 6u) {
        // An image reads its box from where the quad sits in it.
        uv = vec2(c & 65535u, c >> 16) + rect.zw * unit;
    } else if (material == 5u) {
        // A capsule reads each pixel's offset from its middle.
        uv = rect.zw * (unit - 0.5);
        bounds = vec4(rect.zw / 2.0, 0, 0);
    } else {
        // A curl or dots reads each pixel's offset from the grid's left edge and from its band's center.
        uv = vec2(rect.x - line.w, -rect.w / 2.0) + rect.zw * unit;
    }
}`;

const fragmentShader = `#version 300 es
precision highp float;
in vec2 uv;
in vec4 ink;
flat in float light;
flat in uint material;
flat in vec4 bounds;
uniform sampler2D atlas;  // or an image's texture, as its quads draw
uniform vec4 picture;  // the image's rectangle in its box
uniform vec4 line;
uniform vec4 overlay;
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
    } else if (material == 6u) {
        // A pixel reads the texel at its place in the rectangle, which starts at its origin in the box, and nothing
        // outside it. A texture the size of its rectangle reads each texel as is, unless the view draws scaled. A
        // smaller one, from a smaller picture or one that hasn't yet decoded at a new size, blends its four nearest.
        vec2 texel = uv - picture.xy, texels = vec2(textureSize(atlas, 0));
        color = any(lessThan(texel, vec2(0))) || any(greaterThanEqual(texel, picture.zw)) ? vec4(0)
            : (overlay.x == 1.0 && texels == picture.zw
                ? texelFetch(atlas, ivec2(texel), 0)
                : textureLod(atlas, clamp(texel * texels / picture.zw, vec2(0.5), texels - 0.5) / texels, 0.0)) * ink.a;
    } else if (material == 5u) {
        // A capsule's ends are round, with a radius of half its narrower side, so its straight sides cover whole
        // pixels.
        float radius = min(bounds.x, bounds.y);
        float coverage = clamp(0.5 - (length(max(abs(uv) - (bounds.xy - radius), 0.0)) - radius), 0.0, 1.0) * ink.a;
        color = vec4(ink.rgb * coverage, coverage);
    } else {
        // A scaled glyph blends its tile's four nearest texels, and never its neighbor's, as the GPU filters them.
        vec4 glyph = overlay.x == 1.0
            ? texelFetch(atlas, ivec2(uv), 0)
            : textureLod(atlas, clamp(uv, bounds.xy, bounds.zw) / vec2(textureSize(atlas, 0)), 0.0);
        float coverage = mix(glyph.g, glyph.a, light) * ink.a;
        color = material == 4u ? glyph * ink.a : vec4(ink.rgb * coverage, coverage);
    }
}`;

/** A row's quads on the GPU, in the core's layout: a rect as four floats, then four words of paint. */
interface Row {
    vertices: WebGLVertexArrayObject;
    buffer: WebGLBuffer;
    count: number;
    /** The images its quads show, which draw on their own, each with its texture. */
    images: number[];
}

/** An image's texture, and where it draws in its box. */
interface Picture {
    /** Its version and texture size, which a frame that lists it the same way keeps its texture through. */
    key: string;
    /** 1 when it's the alternate buffer's, or else 0. */
    alternate: number;
    rect: [x: number, y: number, width: number, height: number];
    /** Its texture once it decodes, and until then the one it replaced, if any, when both are the same buffer's. */
    texture?: WebGLTexture;
}

const quadWords = 8;
const imageMaterial = 6;
const keptRow = 0xffffffff;
/** The color table's length, the 256 indexed colors and then the theme's eleven, as `Paint` numbers them. */
const colors = 267;

/**
 * The one context every view draws with, on a canvas outside the document, with the shaders and an atlas for each
 * font a view draws in. It's set up as the first view draws, so a view's first layout, which opens its client's
 * socket, waits on no shader.
 */
let context: ReturnType<typeof setUp> | undefined;
/** The renderers that aren't disposed, which draw again once the browser restores the context it lost. */
const renderers = new Set<Renderer>();

/** Draws one terminal's view through the page's one context, and copies it onto the view's canvas. */
export class Renderer {
    /** What the view draws with in the context, once it has drawn, which it gives up as it hides. */
    #gpu: ReturnType<typeof objects> | undefined;
    /** The images the last frame listed. */
    #pictures = new Map<number, Picture>();
    /** The font and scale the view draws in, which names its atlas. */
    #key = "";
    #fontNumbers: number[];
    #line = [0, 0, 0, 0];
    /** The theme's background, `0xrrggbb`. */
    #background = 0;
    /** How opaque the background draws, which is 1 unless the theme's is translucent and the program left it. */
    #backgroundOpacity = 1;
    #style = { font: (_bold: boolean, _italic: boolean) => "", rowHeight: 0, baseline: 0, boxStroke: 0 };
    readonly #output: CanvasRenderingContext2D;
    readonly #core: ViewExports;
    readonly #handle: number;
    readonly #canvas: HTMLCanvasElement;
    readonly #font: Font;
    readonly #redraw: () => void;

    /**
     * The renderer measures the font as it is now, and again when `remeasure` says it changed. It draws on
     * `canvas`, and calls `redraw` when the view must draw again, as after the browser restores the context.
     */
    constructor(core: ViewExports, handle: number, canvas: HTMLCanvasElement, font: Font, redraw: () => void) {
        this.#core = core;
        this.#handle = handle;
        this.#canvas = canvas;
        this.#font = font;
        this.#redraw = redraw;
        this.#fontNumbers = measure(font);
        this.#output = canvas.getContext("2d")!;
        renderers.add(this);
    }

    /**
     * Measures the font again once it changes. Once its faces have `loaded`, which changes the glyphs of every view in
     * the font, their atlas starts over. Lay the view out after it, which moves it to another atlas if it needs one.
     */
    remeasure(loaded?: boolean): void {
        this.#fontNumbers = measure(this.#font);
        if (loaded) context?.atlases.get(this.#key)?.clear();
    }

    /**
     * Lays the view out on a canvas `width` × `height` device pixels, at `scale` device pixels for each CSS pixel,
     * whose bottom `inset` pixels something covers, with the grid `padding` CSS pixels in from the canvas's top,
     * right, bottom and left. The Mac's padding is the default.
     */
    layout(width: number, height: number, scale: number, inset = 0, padding: Padding = [10, 12, 10, 12]): Layout {
        const core = this.#core,
            handle = this.#handle;
        const count = core.thrush_layout(
            handle,
            width,
            height,
            inset,
            scale,
            ...padding,
            ...(this.#fontNumbers as Measured),
        );
        const record = words(core, count);
        const floats = new Float32Array(record.buffer, record.byteOffset, count);
        const font = (bold: boolean, italic: boolean) => css(this.#font, scale, bold, italic);
        this.#style = { font, rowHeight: record[4]!, baseline: record[5]!, boxStroke: record[6]! };
        const key = `${font(false, false)}/${record.subarray(4, 7)}`;
        if (key !== this.#key) {
            // Every tile was drawn in the old font or scale, so the view moves to another atlas and the core's rows
            // start over.
            const old = this.#key;
            this.#key = key;
            this.#free(old);
            core.thrush_reset_rows(handle);
        }
        this.#line = [floats[8]!, floats[9]!, floats[7]!, floats[10]!];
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
     * `focused`, a block cursor outlines its cell. With `cursorBlinks`, a focused cursor blinks unless the program
     * chose a steady one, and unless the page `reducesMotion`, blinking text fades and find's current match grows as
     * it becomes current. Unless `showsCursor`, as while a spinner covers it, the cursor doesn't draw. Unless
     * `marksLinks`, as where a pointer finds them, a link shows nothing until it's engaged. The bar where a jump lands
     * draws in `accent`, a 0xRRGGBB color, or in the theme's blue at -1. The cursor is a block, an underline or a bar
     * at `cursorShape` 0, 1 or 2 until the program chooses its own. Returns where the frame sits in the terminal's
     * lines, as the viewport's position and its latest in device pixels.
     */
    draw(
        focused = true,
        time = 0,
        cursorBlinks = false,
        reducesMotion = false,
        showsCursor = true,
        marksLinks = true,
        accent = -1,
        cursorShape = 0,
    ): Place | undefined {
        const core = this.#core;
        // A view has nothing to draw before its first layout, and sets up nothing.
        if (!this.#key) return;
        context ??= setUp();
        const { gl, atlases } = context;
        // A lost context draws nothing, and the view keeps its last frame until the browser restores it.
        if (gl.isContextLost()) return;
        let atlas = atlases.get(this.#key);
        if (!atlas) atlases.set(this.#key, (atlas = new GlyphAtlas(gl, this.#style)));
        const gpu = (this.#gpu ??= objects(gl));
        if (gpu.generation !== atlas.generation) {
            // The view's tiles are gone, so the core numbers its glyphs from 0 again and builds every row.
            core.thrush_reset_rows(this.#handle);
            gpu.generation = atlas.generation;
        }
        const count = core.thrush_frame(
            this.#handle,
            marksLinks ? 1 : 0,
            showsCursor ? 1 : 0,
            focused ? 1 : 0,
            time,
            cursorBlinks ? 1 : 0,
            cursorShape,
            reducesMotion ? 1 : 0,
            accent,
        );
        if (count === 0) return;
        const fresh = atlas.empty;
        // The frame stays in the module's memory until the next call into it, and its quads go to the GPU from
        // there.
        const frame = words(core, count);
        const floats = new Float32Array(frame.buffer, frame.byteOffset, count);
        const [hasColors, clipTop, clipBottom, firstGlyph, glyphCount, rowCount] = frame;
        const cursorTop = floats[6]!,
            cursorCount = frame[7]!,
            place = {
                position: frame[8]!,
                latest: frame[9]!,
                cursor: { x: floats[11]!, y: floats[12]! },
                spinner: { x: floats[13]!, y: floats[14]!, ink: frame[15]! },
                matches: [frame[16]!, frame[17]!] as [number, number],
            },
            opacity = floats[10]!;
        let at = 18;
        if (hasColors) {
            // Each color is a word, `0xrrggbb`, whose bytes the texture reads as blue, green and red.
            const table = new Uint8Array(frame.buffer, frame.byteOffset + at * 4, colors * 4);
            this.#background = frame[at + 257]!;
            gl.bindTexture(gl.TEXTURE_2D, gpu.palette);
            gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, colors, 1, gl.RGBA, gl.UNSIGNED_BYTE, table);
            this.#backgroundOpacity = floats[at + colors]!;
            at += colors + 1;
        }
        const next = new Map<number, Row>();
        const visible: [Row, number][] = [];
        for (let index = 0; index < rowCount!; index++) {
            const id = frame[at]!,
                top = floats[at + 1]!,
                quads = frame[at + 2]!;
            at += 3;
            let row = next.get(id) ?? gpu.rows.get(id);
            if (quads !== keptRow) {
                row ??= gpu.spares.pop() ?? makeRow(gl);
                upload(gl, row, frame, at, quads);
                at += quads * quadWords;
            }
            if (!row) continue;
            gpu.rows.delete(id);
            next.set(id, row);
            visible.push([row, top]);
        }
        gpu.spares.push(...gpu.rows.values());
        gpu.rows = next;
        if (cursorCount) upload(gl, gpu.cursor, frame, at, cursorCount);
        at += cursorCount * quadWords;
        // Each overlay's top, scale, center, opacity and clip, and its quads.
        const overlays: { row: Row; top: number; placed: [number, number, number, number]; clip: [number, number] }[] =
            [];
        for (let index = 0, count = frame[at++]!; index < count; index++) {
            const row = (gpu.overlays[index] ??= makeRow(gl));
            upload(gl, row, frame, at + 8, frame[at + 1]!);
            const placed: [number, number, number, number] = [
                floats[at + 2]!,
                floats[at + 3]!,
                floats[at + 4]!,
                floats[at + 5]!,
            ];
            overlays.push({ row, top: floats[at]!, placed, clip: [frame[at + 6]!, frame[at + 7]!] });
            at += 8 + row.count * quadWords;
        }
        // The frame lists every image the terminal keeps, so each keeps its texture while it scrolls away or the
        // other buffer shows, and through the rows starting over. One the frame carries a PNG for decodes, and draws
        // the texture it replaces until then, unless that's the other buffer's, which is a different picture. A frame
        // never waits for a decode.
        const pictures = new Map<number, Picture>(),
            kept = this.#pictures;
        for (let index = 0, count = frame[at++]!; index < count; index++) {
            const [id = 0, low, high, x = 0, y = 0, width = 0, height = 0] = frame.subarray(at, at + 7);
            const [textureWidth = 0, textureHeight = 0, alternate = 0, length = 0] = frame.subarray(at + 7, at + 11);
            const key = `${low}/${high}/${textureWidth}/${textureHeight}`,
                bytes = frame.byteOffset + (at + 11) * 4;
            at += 11 + Math.ceil(length / 4);
            let picture = kept.get(id);
            if (picture?.key !== key) {
                if (!length) continue;
                const replaced = picture?.alternate === alternate ? picture.texture : undefined;
                if (!replaced) gl.deleteTexture(picture?.texture ?? null);
                const shown: Picture = (picture = { key, alternate, rect: [x, y, width, height], texture: replaced });
                const decoded = (bitmap?: ImageBitmap) => {
                    // A picture the view still lists takes its texture, or none if its PNG doesn't decode, unless
                    // the context went meanwhile.
                    if (this.#pictures.get(id) === shown && !gl.isContextLost()) {
                        gl.deleteTexture(shown.texture ?? null);
                        shown.texture = bitmap && texture(gl, gl.RGBA8, textureWidth, textureHeight, gl.LINEAR);
                        if (bitmap) gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, bitmap);
                        this.#redraw();
                    }
                    bitmap?.close();
                };
                createImageBitmap(new Blob([new Uint8Array(frame.buffer, bytes, length)]), {
                    resizeWidth: textureWidth,
                    resizeHeight: textureHeight,
                    resizeQuality: "high",
                    premultiplyAlpha: "premultiply",
                }).then(decoded, () => decoded());
            }
            kept.delete(id);
            picture.rect = [x, y, width, height];
            pictures.set(id, picture);
        }
        // What's left is what the frame no longer lists.
        for (const { texture } of kept.values()) gl.deleteTexture(texture ?? null);
        this.#pictures = pictures;
        if (glyphCount && !atlas.add(firstGlyph!, firstGlyph! + glyphCount, frame, at, this.#style, gpu.tiles)) {
            // The page can't hold the frame's new glyphs, so it starts over before drawing any, and every view in
            // the font builds its rows again. A page starts small, since most views show few glyphs, and a larger one
            // starts in its place until it's 2048 pixels on a side, and after that only when a page that just started
            // over can't hold one frame's glyphs. A page that can't grow draws what fits, so this tries a few times
            // at most.
            atlas.clear(fresh || atlas.dimension < 2048);
            return this.draw(focused, time, cursorBlinks, reducesMotion, showsCursor, marksLinks, accent, cursorShape);
        }

        const { width, height } = this.#canvas;
        // The view draws at the shared canvas's bottom left, where GL counts its rows from, and the canvas grows to
        // fit the largest view.
        if (gl.canvas.width < width) gl.canvas.width = width;
        if (gl.canvas.height < height) gl.canvas.height = height;
        gl.viewport(0, 0, width, height);
        gl.disable(gl.SCISSOR_TEST);
        // A translucent background leaves the canvas clear but for the grid's cells, over the element's background.
        const background = this.#backgroundOpacity < 1 ? 0 : this.#background,
            alpha = this.#backgroundOpacity < 1 ? 0 : 1;
        gl.clearColor((background >>> 16) / 255, ((background >>> 8) & 255) / 255, (background & 255) / 255, alpha);
        gl.clear(gl.COLOR_BUFFER_BIT);
        const clip = (top: number, bottom: number) => {
            // GL counts the scissor's rows up from the bottom.
            if (bottom > top) gl.scissor(0, height - bottom, width, bottom - top);
        };
        if (clipBottom! > clipTop!) {
            gl.enable(gl.SCISSOR_TEST);
            clip(clipTop!, clipBottom!);
        }
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, gpu.palette);
        gl.activeTexture(gl.TEXTURE2);
        gl.bindTexture(gl.TEXTURE_2D, gpu.tiles);
        // The atlas's unit stays active, where each image binds its texture as its quads draw.
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, atlas.page);
        gl.uniform4fv(context.uniforms.line, this.#line);
        gl.uniform1fv(context.uniforms.smoothing, atlas.smoothing);
        const drawRow = (row: Row, top: number) => {
            gl.uniform4f(context!.uniforms.viewport, width, height, top, opacity);
            gl.bindVertexArray(row.vertices);
            gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, row.count);
            // Then each image's quads draw with its texture, once it's ready.
            for (const id of row.images) {
                const picture = this.#pictures.get(id);
                if (!picture?.texture) continue;
                gl.bindTexture(gl.TEXTURE_2D, picture.texture);
                gl.uniform4fv(context!.uniforms.picture, picture.rect);
                gl.uniform1ui(context!.uniforms.image, id);
                gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, row.count);
                gl.uniform1ui(context!.uniforms.image, 0);
                gl.bindTexture(gl.TEXTURE_2D, atlas!.page);
            }
        };
        // Rows and the cursor draw as they are, and each overlay at its own scale and opacity.
        gl.uniform4f(context.uniforms.overlay, 1, 0, 0, 1);
        for (const [row, top] of visible) if (row.count) drawRow(row, top);
        for (const overlay of overlays) {
            gl.uniform4fv(context.uniforms.overlay, overlay.placed);
            clip(...overlay.clip);
            if (overlay.row.count) drawRow(overlay.row, overlay.top);
        }
        if (overlays.length) {
            gl.uniform4f(context.uniforms.overlay, 1, 0, 0, 1);
            clip(clipTop!, clipBottom!);
        }
        if (cursorCount) drawRow(gpu.cursor, cursorTop);
        // The frame replaces the last one rather than drawing over it, and resizing the canvas resets how it draws.
        this.#output.globalCompositeOperation = "copy";
        this.#output.drawImage(gl.canvas, 0, gl.canvas.height - height, width, height, 0, 0, width, height);
        return place;
    }

    /** Forgets what the view drew with in a context the browser lost, and draws again in the one it restored. */
    restore() {
        this.#gpu = undefined;
        this.#pictures = new Map();
        this.#core.thrush_reset_rows(this.#handle);
        this.#redraw();
    }

    /**
     * Gives up what the view draws with and its canvas's frame, as while the view is hidden, and keeps its pictures,
     * as the terminal keeps its images, so they draw at once as it shows again. It sets the rest up again as it next
     * draws.
     */
    release() {
        const gpu = this.#gpu;
        if (!gpu) return;
        const gl = context!.gl;
        for (const row of [gpu.cursor, ...gpu.overlays, ...gpu.rows.values(), ...gpu.spares]) {
            gl.deleteVertexArray(row.vertices);
            gl.deleteBuffer(row.buffer);
        }
        gl.deleteTexture(gpu.palette);
        gl.deleteTexture(gpu.tiles);
        this.#gpu = undefined;
        this.#core.thrush_reset_rows(this.#handle);
        this.#canvas.width = this.#canvas.height = 0;
        // Once no view draws, as after the views that show have drawn, the shared canvas gives up its pixels too.
        setTimeout(() => {
            if (![...renderers].some((renderer) => renderer.#gpu)) gl.canvas.width = gl.canvas.height = 1;
        });
    }

    /**
     * Gives up what the view draws with, and its atlas once no other view draws in it. It draws nothing afterward.
     */
    dispose() {
        this.release();
        for (const { texture } of this.#pictures.values()) context?.gl.deleteTexture(texture ?? null);
        renderers.delete(this);
        this.#free(this.#key);
    }

    /** Frees the atlas for `key` once no renderer draws in it. */
    #free(key: string) {
        if ([...renderers].some((renderer) => renderer.#key === key)) return;
        context?.atlases.get(key)?.dispose();
        context?.atlases.delete(key);
    }
}

/**
 * Sets up the context every view draws with, with the shaders, and sets it up again once the browser restores it,
 * when every view draws again. A context that's already lost links no program, and draws nothing until then.
 */
function setUp(canvas = new OffscreenCanvas(1, 1)) {
    const gl = canvas.getContext("webgl2", { antialias: false, depth: false });
    if (!gl) throw new Error("WebGL2 is unavailable");
    if (!context) {
        canvas.addEventListener("webglcontextlost", (event) => {
            event.preventDefault();
            // WebKit takes a context back for a page that makes too many, and gives it back only when asked.
            setTimeout(() => context!.lose?.restoreContext());
        });
        canvas.addEventListener("webglcontextrestored", () => {
            context = setUp(canvas);
            for (const renderer of renderers) renderer.restore();
        });
    }
    const program = link(gl);
    const uniform = (name: string) => program && gl.getUniformLocation(program, name);
    gl.useProgram(program);
    // Every browser built on Chromium, Electron's included, names Chrome in its user agent, and Safari doesn't.
    gl.uniform1i(uniform("encodedLuminance"), Number(navigator.userAgent.includes("Chrome/")));
    for (const [name, unit] of [
        ["atlas", 0],
        ["palette", 1],
        ["tiles", 2],
    ] as const) {
        gl.uniform1i(uniform(name), unit);
    }
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    return {
        gl,
        lose: gl.getExtension("WEBGL_lose_context"),
        uniforms: {
            viewport: uniform("viewport"),
            line: uniform("line"),
            smoothing: uniform("smoothing"),
            overlay: uniform("overlay"),
            picture: uniform("picture"),
            image: uniform("image"),
        },
        atlases: new Map<string, GlyphAtlas>(),
    };
}

/** Sets up what one view draws with in the context: its palette, tile table, cursor's row and the rows it keeps. */
function objects(gl: WebGL2RenderingContext) {
    return {
        palette: texture(gl, gl.RGBA8, colors, 1),
        tiles: tileTable(gl),
        cursor: makeRow(gl),
        /** The overlays' quads, kept to draw the next overlays with. */
        overlays: [] as Row[],
        rows: new Map<number, Row>(),
        spares: [] as Row[],
        /** The atlas's generation the view's tiles belong to. */
        generation: 0,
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
    return { vertices, buffer, count: 0, images: [] };
}

function upload(gl: WebGL2RenderingContext, row: Row, frame: Uint32Array, start: number, count: number) {
    row.count = count;
    row.images = [];
    for (let at = start; at < start + count * quadWords; at += quadWords) {
        const id = frame[at + 7]!;
        if (frame[at + 5] === imageMaterial && !row.images.includes(id)) row.images.push(id);
    }
    if (!count) return;
    gl.bindBuffer(gl.ARRAY_BUFFER, row.buffer);
    gl.bufferData(gl.ARRAY_BUFFER, frame, gl.STATIC_DRAW, start, count * quadWords);
}

export type Padding = [top: number, right: number, bottom: number, left: number];
type Measured = [number, number, number, number, number, number, number, number, number];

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
