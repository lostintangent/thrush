// The font numbers thrush_layout takes, measured in a browser as Core Text measures them on the Mac.

/** A CSS font family at a size in CSS pixels, and the row height and padding a view lays it out with. */
export interface Font {
    family: string;
    size: number;
    /** Each row's height as a multiple of the size. */
    lineHeight: number;
    /** The space around the grid in CSS pixels, at the sides, the top and the bottom. */
    padding: { x: number; top: number; bottom: number };
}

/** The Mac's font and layout, the system's monospaced font at 13 points. */
export const macFont: Font = {
    family: 'ui-monospace, "SF Mono", Menlo, monospace',
    size: 13,
    lineHeight: 18 / 14,
    padding: { x: 12, top: 10, bottom: 10 },
};

/** Throws unless a view can draw in `font`, 6 to 96 pixels, as on the Mac, with rows 1 to 3 times its size. */
export function checkFont({ size, lineHeight }: Font) {
    if (!(size >= 6 && size <= 96)) throw new RangeError(`A font is 6 to 96 pixels, not ${size}.`);
    if (!(lineHeight >= 1 && lineHeight <= 3)) throw new RangeError(`A line height is 1 to 3, not ${lineHeight}.`);
}

/** The CSS font that draws text at `scale` device pixels for each CSS pixel. */
export function css(font: Font, scale: number, bold = false, italic = false): string {
    // Core Text's bold trait on the system's monospaced font is its semibold, at 571 on the font's weight axis.
    return `${italic ? "italic " : ""}${bold ? "571 " : ""}${font.size * scale}px ${font.family}`;
}

/**
 * The numbers thrush_layout takes after the scale: the size, line height and padding, then a digit's advance,
 * the ascent, the x-height, the top of `l`, the underline's position and thickness, and the width of `│`.
 * A canvas can't measure the underline, so it's NaN and the core takes the system font's.
 *
 * A row is never shorter than the font's ascent and descent. The core sets the baseline at the ascent rounded up
 * to a whole pixel, and a row too short for that holds the descent below a baseline rounded down instead.
 */
export function measure(font: Font): number[] {
    // Chrome and Safari round a font's ascent at the sizes text draws at, so the font is measured large. Safari's
    // text metrics don't bound a glyph's ink, so `│` is drawn there too, and the coverage summed across one row is
    // its stroke's width.
    const context = rasterContext(),
        large = 64;
    context.font = css(font, large);
    const digit = context.measureText("0");
    const width = Math.ceil(digit.width),
        baseline = font.size * large * 2;
    [context.canvas.width, context.canvas.height] = [width, baseline * 2];
    context.font = css(font, large);
    const xHeight = context.measureText("x").actualBoundingBoxAscent / large;
    const ascender = context.measureText("l").actualBoundingBoxAscent / large;
    context.fillText("│", 0, baseline);
    let coverage = 0;
    const row = context.getImageData(0, baseline - large, width, 1).data;
    for (let index = 3; index < row.length; index += 4) coverage += row[index]! / 255;
    context.canvas.remove();
    const ascent = digit.fontBoundingBoxAscent / large,
        descent = digit.fontBoundingBoxDescent / large,
        lineHeight = Math.max(font.lineHeight, (ascent + descent) / font.size);
    return [
        font.size,
        lineHeight,
        font.padding.x,
        font.padding.top,
        font.padding.bottom,
        digit.width / large,
        Math.min(ascent, Math.floor(font.size * lineHeight - descent)),
        xHeight,
        ascender,
        NaN,
        NaN,
        coverage / large,
    ];
}

/**
 * A 2D context for drawing glyphs, in a canvas in the document. On macOS a browser smooths the text a canvas
 * outside the document draws, which thickens strokes by an amount that depends on the ink's color. A canvas in
 * the document takes its style's smoothing, so this one draws plain coverage, as Core Text draws the Mac's.
 */
export function rasterContext(): CanvasRenderingContext2D {
    const canvas = document.createElement("canvas");
    canvas.style.cssText = "display: none; -webkit-font-smoothing: antialiased";
    document.body.append(canvas);
    return canvas.getContext("2d", { willReadFrequently: true })!;
}
