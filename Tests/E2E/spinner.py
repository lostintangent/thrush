"""Verify a mounted cursor spinner against the peer's expected cell and the native framebuffer."""
from collections import Counter
import math

from harness import Capture, edges, luminance


def grid_pixels(state, image):
    window = state.get("windowPoints", state.get("windowFrame"))
    (_, _), (width, height) = window
    scale = image.width / width
    if abs(image.height - height * scale) > 1:
        raise ValueError("The framebuffer does not cover the measured window.")
    grid = tuple(round(v * scale) for v in edges(state["gridFrame"]))
    x, y, r, b = grid
    if not 0 <= x < r <= image.width or not 0 <= y < b <= image.height:
        raise ValueError(f"Grid outside framebuffer: {grid}.")
    return scale, grid


def measure(image, state, appearance, row, column, expected_label):
    label = state.get("cursorSpinnerLabel")
    if label != expected_label:
        raise ValueError(f"Expected native spinner label {expected_label!r}, observed {label!r}.")
    pixels = Capture(image, appearance)
    scale, _ = grid_pixels(state, pixels)
    spinner = state.get("cursorSpinner") or state.get("spinnerFrame")
    if not spinner or not state.get("cursorCellFrame") or not state.get("firstCellFrame"):
        raise ValueError("Missing native spinner, cursor cell or first-cell geometry.")
    (fx, fy), (cw, ch) = state["firstCellFrame"]
    (cx, cy), (w, h) = state["cursorCellFrame"]
    (sx, sy), (sw, sh) = spinner
    # Integer pixel boundaries may differ by a pixel as fractional cell advances accumulate.
    # firstCellFrame may already have rounded edges; use the aggregate grid's exact advances.
    if state.get("lastCellFrame"):
        _, _, right, bottom = edges(state["lastCellFrame"])
        cw, ch = (right - fx) / state["columns"], (bottom - fy) / state["rows"]
    elif state.get("cellGridPixels"):
        (_, _), (total_w, total_h) = state["cellGridPixels"]
        cw, ch = total_w / scale / state["columns"], total_h / scale / state["rows"]
    expected = (fx + (column + 0.5) * cw, fy + (row + 0.5) * ch)
    observed = (cx + w / 2, cy + h / 2)
    if max(abs(a-b) for a,b in zip(expected, observed)) > 1.5 / scale:
        raise ValueError(f"Native cursor {observed} differs from peer cell ({row}, {column}) at {expected}.")
    if (not 0 < sw <= min(w, h, 16) + 1 / scale or abs(sh-sw) > 1 / scale
            or max(abs(sx+sw/2-observed[0]), abs(sy+sh/2-observed[1])) > 1 / scale):
        raise ValueError(f"Spinner {spinner} is not centered inside one cursor cell {state['cursorCellFrame']}.")
    region = [math.floor(sx*scale)-1, math.floor(sy*scale)-1,
              math.ceil((sx+sw)*scale)-math.floor(sx*scale)+2, math.ceil((sy+sh)*scale)-math.floor(sy*scale)+2]
    # The native spinner replaces the block cursor on an empty cell in these tests.
    # Its visible spokes must differ from the nearby canvas, even in an inactive window.
    ratio, point, ink, background = measure_pixels(pixels, region)
    if ratio < 3:
        raise ValueError(f"Leading spoke contrast {ratio:.3f}:1 is below 3:1 at {point}.")
    return dict(accessibilityLabel=label, expectedCursorCell=[row, column], spinnerPoints=spinner, cellPoints=state["cursorCellFrame"],
                imagePixels=[pixels.width, pixels.height], region=region, spokePixel=point, contrast=ratio, ink=ink, background=background)


# Measures a spinner's region in top-left physical pixels: its native frame plus 2 pt of padding on
# each side. The outermost pixel ring supplies the local background. Within the spoke ring, use the
# strongest adjacent pair's lower WCAG contrast to avoid counting a single antialiased outlier.
def measure_pixels(capture, region):
    x, y, width, height = region
    if min(x, y) < 0 or min(width, height) < 5 or x + width > capture.width or y + height > capture.height:
        raise ValueError(f"Spinner region {region} falls outside the {capture.width}×{capture.height} frame or is too small.")
    pixels = capture.crop((x, y, x + width - 1, y + height - 1))
    background_pixels = [pixel for index, pixel in enumerate(pixels)
                         if index % width in (0, width - 1) or index // width in (0, height - 1)]
    background, _ = Counter(background_pixels).most_common(1)[0]
    if any(max(abs(a - b) for a, b in zip(pixel, background)) > 2 for pixel in background_pixels):
        raise ValueError("The spinner needs uniform local background pixels for its contrast measurement.")
    center_x, center_y = (width - 1) / 2, (height - 1) / 2
    bg_luminance = luminance(background)
    ratios = {}
    for index, pixel in enumerate(pixels):
        col, row = index % width, index // width
        radius = ((col - center_x) ** 2 + (row - center_y) ** 2) ** 0.5 / min(width, height)
        if 0.15 <= radius <= 0.48:
            low, high = sorted((bg_luminance, luminance(pixel)))
            ratios[col, row] = (high + 0.05) / (low + 0.05)
    best = 0
    for (col, row), ratio in ratios.items():
        for neighbor in ((col + 1, row), (col, row + 1)):
            if neighbor in ratios and min(ratio, ratios[neighbor]) > best:
                sample = (col, row) if ratio <= ratios[neighbor] else neighbor
                best = ratios[sample]
    if best == 0:
        raise ValueError("No adjacent spinner spoke pixels were found.")
    col, row = sample
    return best, (x + col, y + row), pixels[row * width + col], background


def compare(wait_image, waiting, live_image, live, appearance):
    if any(waiting.get(k) != live.get(k) for k in ("pid", "gridFrame", "rows", "columns", "firstCellFrame",
                                                    "cursorCellFrame", "keyboardHeight", "accessoryHeight")):
        raise ValueError("The cursor, terminal grid or keyboard layout changed during the handshake.")
    if live.get("cursorSpinner") or live.get("spinnerFrame") or live.get("cursorSpinnerLabel") is not None:
        raise ValueError("The reference frame still has a mounted cursor spinner.")
    a, b = Capture(wait_image, appearance), Capture(live_image, appearance)
    scale, (left, top, right, bottom) = grid_pixels(waiting, a)
    # On iPhone the keyboard covers the grid's lower rows with glass the system draws, and the key row's
    # shadow reaches a few points above it, so compare only the rows clear of both.
    if "keyboardHeight" in waiting:
        (_, _), (_, height) = waiting.get("windowPoints", waiting.get("windowFrame"))
        bottom = min(bottom, math.floor((height - waiting["keyboardHeight"] - 4) * scale))
    if (a.width, a.height) != (b.width, b.height):
        raise ValueError("The paired captures have different framebuffer sizes.")
    cx, cy, cr, cb = edges(waiting["cursorCellFrame"])
    cl, ct, cr, cb = math.floor(cx*scale)-1, math.floor(cy*scale)-1, math.ceil(cr*scale)+1, math.ceil(cb*scale)+1
    outside = inside = 0
    for y in range(top, bottom):
        start = y * a.width
        parts = [(left,right)] if not ct <= y < cb else [(left,max(left,cl)), (min(right,cr),right)]
        for x0,x1 in parts:
            aa, bb = a.pixels[start+x0:start+x1], b.pixels[start+x0:start+x1]
            if aa != bb:
                outside += sum((x & 0xffffff) != (z & 0xffffff) for x,z in zip(aa,bb))
        if ct <= y < cb:
            inside += sum((x & 0xffffff) != (z & 0xffffff) for x,z in zip(
                a.pixels[start+max(cl,left):start+min(cr,right)], b.pixels[start+max(cl,left):start+min(cr,right)]))
    if outside or inside < 2:
        raise ValueError(f"Grid difference outside/inside the cursor cell: {outside}/{inside} pixels.")
    return dict(gridPixels=[left,top,right,bottom], changedPixelsOutsideCursor=outside, changedPixelsAtCursor=inside)
