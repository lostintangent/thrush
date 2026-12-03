// The browser's terminal view. It draws a terminal with WebGL2 and turns what a person does into input for the
// terminal's program. Every view is a handle into one instance of ThrushCore's WebAssembly module, which the page
// compiles from thrush.wasm while it downloads.

import { checkSize, input, output, start, words } from "./core.ts";
import { css, type Font, macFont } from "./web/font.ts";
import { Renderer } from "./web/renderer.ts";

const core = start(await WebAssembly.compileStreaming(fetch(new URL("./thrush.wasm", import.meta.url))));
const encoder = new TextEncoder();
const dark = matchMedia("(prefers-color-scheme: dark)");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
// Option types characters on Apple's platforms, where Alt sends Escape elsewhere.
const apple = /Mac|iPhone|iPad/.test(navigator.platform);
/** The keys that type no character, in the order thrush_key counts them. */
const keys = [
    ...["ArrowUp", "ArrowDown", "ArrowRight", "ArrowLeft", "Home", "End", "PageUp", "PageDown", "Delete", "Enter"],
    ...["Escape", "Backspace", "Tab", "Insert"],
    ...Array.from({ length: 12 }, (_, index) => `F${index + 1}`),
];
const painter = new OffscreenCanvas(1, 1).getContext("2d", { willReadFrequently: true })!;

/** The colors a view draws with, each a CSS color. */
export interface Theme {
    foreground: string;
    background: string;
    /** The 16 ANSI colors, from black to bright white. */
    ansi: string[];
    cursor: string;
    /** The color of the text a block cursor covers. */
    cursorInk: string;
    selection: string;
    /** The color of selected text. */
    selectionInk: string;
}

export interface TerminalViewOptions {
    /**
     * Receives the bytes for the program, in order: what a person types and pastes, the replies to its queries,
     * and the reports it asks for when the view gains or loses focus and when the theme turns dark or light.
     */
    onInput(bytes: Uint8Array): void;
    /**
     * Receives the grid that fits the view's element, once it's mounted and whenever that grid changes. Resize the
     * program's PTY to it, then the view with `resize` where the program's output takes the new grid. Without it,
     * the view resizes itself at once.
     */
    onFit?(columns: number, rows: number): void;
    /** The view's colors. Without them, it follows the system's dark or light appearance with Thrush's own. */
    theme?: Theme;
    /** A CSS font family of monospaced fonts. The system's monospaced font is the default. */
    fontFamily?: string;
    /** The font's size in CSS pixels, 13 by default. */
    fontSize?: number;
    /** Whether the cursor blinks while the view has focus, unless the program asks for a steady one. It does by default. */
    blinksCursor?: boolean;
}

/**
 * A terminal and the view that shows it, which fills the element it's mounted in. Write the program's output to it,
 * and send its input to the program.
 */
export class TerminalView {
    #handle = core.thrush_new(80, 24);
    readonly #options: TerminalViewOptions;
    readonly #font: Font;
    readonly #element = document.createElement("div");
    readonly #canvas = document.createElement("canvas");
    readonly #textarea = document.createElement("textarea");
    readonly #observer = new ResizeObserver((entries) => this.#resized(entries.at(-1)!));
    readonly #listening = new AbortController();
    #renderer: Renderer;
    #theme: Theme | undefined;
    /** The canvas's size in device pixels, and the device pixels in a CSS pixel. */
    #pixels = { width: 0, height: 0, scale: 1 };
    #fits = { columns: 0, rows: 0 };
    #focused = false;
    #moving = false;
    #composing = false;
    #frame = 0;
    #timer: ReturnType<typeof setTimeout> | undefined;

    constructor(options: TerminalViewOptions) {
        this.#options = options;
        this.#font = {
            ...macFont,
            family: options.fontFamily ?? macFont.family,
            size: options.fontSize ?? macFont.size,
        };
        const signal = this.#listening.signal;
        const [element, canvas, textarea] = [this.#element, this.#canvas, this.#textarea];
        element.style.cssText = "position: relative; width: 100%; height: 100%; overflow: hidden; cursor: text";
        canvas.style.cssText = "position: absolute; left: 0; top: 0; width: 100%; height: 100%";
        textarea.style.cssText =
            "position: absolute; left: 0; top: 0; width: 1px; height: 1px; margin: 0; padding: 0; border: 0; " +
            "opacity: 0; resize: none; overflow: hidden; caret-color: transparent; outline: none";
        for (const name of ["autocapitalize", "autocomplete", "autocorrect"]) textarea.setAttribute(name, "off");
        textarea.spellcheck = false;
        element.append(canvas, textarea);
        this.#renderer = new Renderer(core, this.#handle, canvas, this.#font);
        this.#applyTheme(options.theme);

        element.addEventListener(
            "mousedown",
            (event) => {
                event.preventDefault();
                textarea.focus({ preventScroll: true });
            },
            { signal },
        );
        textarea.addEventListener("keydown", (event) => this.#key(event), { signal });
        textarea.addEventListener("compositionstart", () => (this.#composing = true), { signal });
        textarea.addEventListener("compositionend", () => this.#takeText(), { signal });
        textarea.addEventListener("input", () => this.#composing || this.#takeText(), { signal });
        textarea.addEventListener(
            "paste",
            (event) => {
                event.preventDefault();
                this.#text(event.clipboardData?.getData("text/plain") ?? "", true);
            },
            { signal },
        );
        textarea.addEventListener("focus", () => this.#focus(true), { signal });
        textarea.addEventListener("blur", () => this.#focus(false), { signal });
        dark.addEventListener("change", () => this.#theme ?? this.#applyTheme(undefined), { signal });
        // A lost context starts over with a new renderer once the browser restores it.
        canvas.addEventListener("webglcontextlost", (event) => event.preventDefault(), { signal });
        canvas.addEventListener(
            "webglcontextrestored",
            () => {
                this.#renderer.dispose();
                this.#renderer = new Renderer(core, this.#handle, canvas, this.#font);
                this.#layout();
            },
            { signal },
        );
        this.#observe();
        this.#watchScale();
        // The font was measured as it is now. A web font that loads later changes its numbers.
        const loads = [0, 1, 2, 3].map((style) => document.fonts.load(css(this.#font, 1, (style & 1) > 0, style > 1)));
        Promise.all(loads).then((faces) => {
            if (this.#handle < 0 || !faces.some((loaded) => loaded.length)) return;
            this.#renderer.remeasure();
            this.#layout();
        });
    }

    /** Shows the view in `element`, which it fills, or moves it there from the element it was in. */
    mount(element: HTMLElement) {
        this.#live();
        // Chrome blurs the textarea as it leaves its old element, and the view keeps its focus instead.
        const focused = document.activeElement === this.#textarea;
        this.#moving = true;
        element.append(this.#element);
        if (focused) this.#textarea.focus({ preventScroll: true });
        this.#moving = false;
    }

    /** Writes the program's output, and sends the replies to any queries in it as input. */
    write(bytes: Uint8Array) {
        this.#live();
        if (!(bytes instanceof Uint8Array)) throw new TypeError("Write a program's output as a Uint8Array.");
        input(core, bytes);
        this.#send(core.thrush_write(this.#handle, bytes.length));
        this.#requestFrame();
    }

    /** Resizes the terminal's grid, reflowing history at soft wraps. */
    resize(columns: number, rows: number) {
        this.#live();
        checkSize(columns, rows);
        core.thrush_resize(this.#handle, columns, rows);
        this.#requestFrame();
    }

    /** Clears the terminal for a program's replay or a new program. The view keeps its theme, focus and fit. */
    reset() {
        this.#live();
        core.thrush_reset(this.#handle);
        this.#requestFrame();
    }

    /** Gives the view keyboard focus. */
    focus() {
        this.#live();
        this.#textarea.focus({ preventScroll: true });
    }

    get theme(): Theme | undefined {
        return this.#theme;
    }

    set theme(theme: Theme | undefined) {
        this.#live();
        this.#applyTheme(theme);
    }

    /** Removes the view and frees its terminal. Its other methods throw afterward. */
    dispose() {
        if (this.#handle < 0) return;
        this.#listening.abort();
        this.#observer.disconnect();
        cancelAnimationFrame(this.#frame);
        clearTimeout(this.#timer);
        this.#element.remove();
        this.#renderer.dispose();
        this.#canvas.getContext("webgl2")?.getExtension("WEBGL_lose_context")?.loseContext();
        core.thrush_dispose(this.#handle);
        this.#handle = -1;
    }

    #live() {
        if (this.#handle < 0) throw new Error("This terminal view was disposed.");
    }

    #observe() {
        // Safari measures only CSS pixels, which the view rounds to device pixels.
        this.#observer.unobserve(this.#canvas);
        try {
            this.#observer.observe(this.#canvas, { box: "device-pixel-content-box" });
        } catch {
            this.#observer.observe(this.#canvas);
        }
    }

    /** Measures the canvas again when the page's scale changes, such as on another display or as it zooms. */
    #watchScale() {
        matchMedia(`(resolution: ${devicePixelRatio}dppx)`).addEventListener(
            "change",
            () => {
                this.#watchScale();
                this.#observe();
            },
            { once: true, signal: this.#listening.signal },
        );
    }

    #resized(entry: ResizeObserverEntry) {
        const scale = devicePixelRatio,
            device = entry.devicePixelContentBoxSize?.[0];
        this.#pixels = {
            width: device?.inlineSize ?? Math.round(entry.contentRect.width * scale),
            height: device?.blockSize ?? Math.round(entry.contentRect.height * scale),
            scale,
        };
        this.#layout();
    }

    /** Lays the view out on its canvas and draws it at once, since sizing the canvas cleared it. */
    #layout() {
        const { width, height, scale } = this.#pixels;
        if (!width || !height) return;
        if (this.#canvas.width !== width) this.#canvas.width = width;
        if (this.#canvas.height !== height) this.#canvas.height = height;
        const { columns, rows } = this.#renderer.layout(width, height, scale);
        if (columns !== this.#fits.columns || rows !== this.#fits.rows) {
            this.#fits = { columns, rows };
            if (this.#options.onFit) this.#options.onFit(columns, rows);
            else core.thrush_resize(this.#handle, columns, rows);
        }
        this.#draw();
    }

    #requestFrame() {
        this.#frame ||= requestAnimationFrame(() => this.#draw());
    }

    #draw() {
        cancelAnimationFrame(this.#frame);
        this.#frame = 0;
        const time = performance.now() / 1000;
        this.#renderer.draw(this.#focused, time, this.#options.blinksCursor ?? true, reducedMotion.matches);
        this.#schedule(time);
    }

    /** Draws again when blinking or held synchronized output next changes the view. */
    #schedule(time: number) {
        clearTimeout(this.#timer);
        const delay = core.thrush_next_draw(this.#handle, time);
        if (!Number.isNaN(delay)) this.#timer = setTimeout(() => this.#requestFrame(), delay * 1000);
    }

    /** Draws with `theme`, or the system's appearance without one, once its colors are all valid. */
    #applyTheme(theme: Theme | undefined) {
        let colors: Uint32Array;
        if (theme) {
            const { foreground, background, ansi, cursor, cursorInk, selection, selectionInk } = theme;
            if (ansi.length !== 16) throw new RangeError(`A theme has 16 ANSI colors, not ${ansi.length}.`);
            colors = Uint32Array.from(
                [foreground, background, ...ansi, cursor, cursorInk, selection, selectionInk],
                rgb,
            );
        } else {
            colors = words(core, core.thrush_default_theme(dark.matches ? 1 : 0)).slice();
        }
        this.#theme = theme;
        input(core, new Uint8Array(colors.buffer));
        this.#send(core.thrush_theme(this.#handle));
        this.#requestFrame();
    }

    #key(event: KeyboardEvent) {
        if (event.isComposing || this.#composing || event.keyCode === 229 || event.metaKey) return;
        const { key, shiftKey, altKey, ctrlKey } = event;
        const modifiers = (shiftKey ? 1 : 0) | (altKey ? 2 : 0) | (ctrlKey ? 4 : 0);
        const named = keys.indexOf(key);
        let count: number;
        if (named >= 0) {
            count = core.thrush_key(this.#handle, named, modifiers);
        } else {
            // A character arrives as text, unless Control, or Alt where it doesn't type characters, makes its key a
            // chord. Some keyboards type characters with AltGr, which holds both.
            const chord = (ctrlKey || (altKey && !apple)) && !event.getModifierState("AltGraph");
            if (!chord || [...key].length !== 1) return;
            count = core.thrush_character_key(this.#handle, key.codePointAt(0)!, modifiers);
        }
        if (!count) return;
        event.preventDefault();
        this.#typed(count);
    }

    /** Sends the text the textarea took, which waits for a composition to end. */
    #takeText() {
        this.#composing = false;
        this.#text(this.#textarea.value, false);
        this.#textarea.value = "";
    }

    #text(text: string, paste: boolean) {
        if (!text) return;
        const bytes = encoder.encode(text);
        input(core, bytes);
        this.#typed(core.thrush_text(this.#handle, bytes.length, paste ? 1 : 0));
    }

    /** Sends a person's input, and shows a blinking cursor again, as typing does. */
    #typed(count: number) {
        this.#send(count);
        const time = performance.now() / 1000;
        if (core.thrush_restart_cursor_blink(this.#handle, time)) this.#requestFrame();
        else this.#schedule(time);
    }

    #focus(focused: boolean) {
        if (this.#moving) return;
        this.#focused = focused;
        this.#send(core.thrush_focus(this.#handle, focused ? 1 : 0));
        if (focused) core.thrush_restart_cursor_blink(this.#handle, performance.now() / 1000);
        this.#requestFrame();
    }

    /** Sends the `count` bytes of input the core left in its output buffer. */
    #send(count: number) {
        if (count) this.#options.onInput(output(core, count));
    }
}

/** A CSS color as `0xrrggbb`. */
function rgb(color: string): number {
    if (!CSS.supports("color", color)) throw new TypeError(`${color} isn't a CSS color.`);
    // A canvas resolves every kind of CSS color to sRGB.
    painter.clearRect(0, 0, 1, 1);
    painter.fillStyle = color;
    painter.fillRect(0, 0, 1, 1);
    const [red, green, blue] = painter.getImageData(0, 0, 1, 1).data;
    return (red! << 16) | (green! << 8) | blue!;
}
