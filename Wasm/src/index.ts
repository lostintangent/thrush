// The browser's terminal view. It draws a terminal with WebGL2 and turns what a person does into input for the
// terminal's program. Every view is a handle into one instance of ThrushCore's WebAssembly module, which the page
// compiles from thrush.wasm while it downloads. Its sessions run in the same instance.

import { checkSize, defaultHistoryLimit, input, output, words } from "./wasm.ts";
import { core, type Driver, drivers, Status, type TerminalSession } from "./session.ts";
import { checkFont, css, type Font, macFont, scratch } from "./view/font.ts";
import { type Padding, type Place, Renderer } from "./view/renderer.ts";

export { TerminalSession, type TerminalSessionOptions, type TerminalSessionStatus } from "./session.ts";

const encoder = new TextEncoder();
const decoder = new TextDecoder();
/** The states of OSC 9;4 from 1, as the core numbers them. */
const progressStates = ["normal", "error", "indeterminate", "paused"] as const;
const dark = matchMedia("(prefers-color-scheme: dark)");
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
const opaque = matchMedia("(prefers-reduced-transparency: reduce), (prefers-contrast: more)");
const hovers = matchMedia("(hover: hover)");
// Option types characters on Apple's platforms, where Alt sends Escape elsewhere.
const apple = /Mac|iPhone|iPad/.test(navigator.platform);
// Holding it over a link engages the link, and a click on it opens the link.
const linkKey = apple ? "Meta" : "Control";
/** The keys that type no character, in the order thrush_key counts them. */
const keys = [
    ...["ArrowUp", "ArrowDown", "ArrowRight", "ArrowLeft", "Home", "End", "PageUp", "PageDown", "Delete", "Enter"],
    ...["Escape", "Backspace", "Tab", "Insert"],
    ...Array.from({ length: 12 }, (_, index) => `F${index + 1}`),
];
/** Whether a key or text is one character, a single code point. */
const isCharacter = (text: string) => /^.$/su.test(text);
/** A fill that isn't a color, so `rgb` sees when the canvas keeps it. */
const unset = scratch.createLinearGradient(0, 0, 0, 0);
/** How brightly each of the spinner's spokes draws, from the one it turns toward back around the trail. */
const trail = [1, 0.92, 0.82, 0.7, 0.57, 0.45, 0.34, 0.24];

/** A key's symbol, drawn in its label's ink, and turned `turn` degrees. */
const icon = (path: string, turn = 0) =>
    `<svg width="24" height="24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" ` +
    `stroke-linejoin="round"><path d="${path}" transform="rotate(${turn} 12 12)"/></svg>`;
const arrow = "M19 12H5m6-6-6 6 6 6";
const key = (attributes: string, label: string) => `<button ${attributes}>${label}</button>`;
/**
 * The key row floats 12 pixels above the keyboard in a 48-pixel glass capsule, and its modifier key raises the
 * chooser 8 pixels above that, its Ctrl over the key. Landscape, where every row counts, floats a 36-pixel capsule
 * 8 pixels above it. A pressed key fills the inside of its padding. A constructed style sheet, unlike a style element
 * or attribute, needs nothing from a page's Content Security Policy.
 */
const keyRowStyle = new CSSStyleSheet();
keyRowStyle.replaceSync(`
:host { position: fixed; inset: 0; margin: 0; padding: 0; border: 0; background: none; pointer-events: none;
  direction: ltr; font: 500 15px system-ui; -webkit-user-select: none; -webkit-touch-callout: none;
  -webkit-tap-highlight-color: transparent; touch-action: manipulation; --width: min(100% - 32px, 380px) }
div { position: absolute; bottom: 12px; box-sizing: border-box; display: flex; height: 48px; padding: 0 6px;
  border-radius: 99px; pointer-events: auto; background: color-mix(in srgb, currentColor 5%, var(--background) 70%);
  -webkit-backdrop-filter: blur(16px) saturate(1.8); backdrop-filter: blur(16px) saturate(1.8);
  box-shadow: 0 0 0 0.5px #8884, 0 4px 16px #0002 }
div:first-of-type { left: calc(50% - var(--width) / 2); width: var(--width) }
div + div { bottom: 68px; left: calc(50% - var(--width) / 2 + (var(--width) - 12px) * 3 / 16 - 30px); width: 200px;
  transform-origin: 36px calc(100% + 32px); transition: opacity 0.2s, scale 0.3s cubic-bezier(0.3, 1.4, 0.6, 1) }
[inert] { opacity: 0; scale: 0.4; pointer-events: none }
button { all: unset; display: flex; flex: 1; align-items: center; justify-content: center; min-width: 44px;
  padding: 8px 2px; box-sizing: border-box; border-radius: 99px; background-clip: content-box }
div + div button { flex: auto }
[aria-pressed=true] { background-color: var(--selection); color: var(--selection-foreground) }
button:active { opacity: 0.3 }
i { align-self: center; width: 1px; height: 42%; margin: 0 -0.5px; background: currentColor; opacity: 0.3 }
@media (max-height: 500px) { div { bottom: 8px; height: 36px } div + div { bottom: 52px } button { padding: 4px 2px } }
@media (prefers-reduced-motion: reduce) { [inert] { scale: none } }
`);
const keyRowHTML =
    "<div>" +
    key(`data-key="Escape"`, "Esc") +
    key(`aria-label="Control" aria-pressed="false"`, "Ctrl") +
    key(`data-key="Tab"`, "Tab") +
    "<i></i>" +
    key(`aria-label="Left arrow" data-key="ArrowLeft"`, icon(arrow)) +
    key(`aria-label="Up arrow" data-key="ArrowUp"`, icon(arrow, 90)) +
    key(`aria-label="Down arrow" data-key="ArrowDown"`, icon(arrow, 270)) +
    key(`aria-label="Right arrow" data-key="ArrowRight"`, icon(arrow, 180)) +
    "<i></i>" +
    key(
        `aria-label="Hide Keyboard"`,
        icon(
            "M5 3.5h14a2.5 2.5 0 0 1 2.5 2.5v7a2.5 2.5 0 0 1-2.5 2.5H5A2.5 2.5 0 0 1 2.5 13V6A2.5 2.5 0 0 1 5 3.5Zm1.5 4h0m3 " +
                "0h0m3 0h0m3 0h0m3 0h0m-12 3h0m3 0h0m3 0h0m3 0h0m3 0h0M8.5 13h7m-6 6 2.5 2 2.5-2",
        ),
    ) +
    `</div><div inert>` +
    key(`data-flag="4" aria-pressed="false"`, "Ctrl") +
    key(`data-flag="2" aria-pressed="false"`, "Option") +
    key(`data-flag="1" aria-pressed="false"`, "Shift") +
    "</div>";

/**
 * The colors a view draws with, each a resolved CSS color, such as `#ff8800`. The view draws outside the page's
 * styles, so it throws on a `var()`. Pass the color it stands for, as `getComputedStyle` gives it.
 */
export interface TerminalTheme {
    foreground: string;
    background: string;
    /** The 16 ANSI colors, from black to bright white. */
    ansi: readonly string[];
    cursor: string;
    /**
     * The color of the text a block cursor covers. Without one, the text takes black or white, whichever contrasts
     * more with the cursor.
     */
    cursorForeground?: string;
    selection: string;
    /**
     * The color of selected text. Without one, the text takes black or white, whichever contrasts more with the
     * selection.
     */
    selectionForeground?: string;
    /** The background of find's matches. Without one, matches draw on `ansi[3]` mixed 35% over the background. */
    match?: string;
    /** The background of find's current match. Without one, it draws on `ansi[3]`. */
    currentMatch?: string;
    /**
     * How opaque the background draws, from 0 to 1, with 1 when it's left out. Below 1, what's behind the view shows
     * through the background, while text, cell backgrounds, the selection, find's matches and the cursor stay opaque.
     * A background the program sets draws opaque, and so does any while the system asks for reduced transparency or
     * more contrast.
     */
    backgroundOpacity?: number;
}

/**
 * Thrush's own colors, which a view without a theme takes from the system's dark or light appearance. Both are
 * frozen, so for your own colors, give the view an edited copy, such as `{ ...TerminalTheme.dark, cursor: accent }`.
 */
export const TerminalTheme: { readonly dark: Readonly<TerminalTheme>; readonly light: Readonly<TerminalTheme> } =
    Object.freeze({ dark: builtIn(1), light: builtIn(0) });

/** How far a program says a long task has come, such as a build, which it reports with OSC 9;4. */
export interface TerminalProgress {
    /** An indeterminate task has no measure of how far it has come, and its percent is 0. */
    state: "normal" | "error" | "indeterminate" | "paused";
    /** From 0 to 100. */
    percent: number;
}

/** A notification a program posts, such as an agent saying it's done, with OSC 9 or OSC 777. */
export interface TerminalNotification {
    /** Empty for OSC 9, which has none. */
    title: string;
    body: string;
}

export interface TerminalViewOptions {
    /**
     * The element the view fills, padding included, which it shows in as it's made. The grid lies inside the element's
     * padding, or the Mac's where it has none. `mount` moves it to another.
     */
    element: HTMLElement;
    /** Whether the view takes keyboard focus as it's made, as a page's `autofocus` does. It doesn't by default. */
    autoFocus?: boolean;
    /**
     * The shell the view shows, on a protocol server. The session writes the shell's output to the view, sends its
     * input to the shell and keeps the two the same size, so the view takes no `onInput` or `onFit`, and its `write`,
     * `resize` and `reset` throw. A session shows in one view at a time.
     */
    session?: TerminalSession;
    /**
     * Without a session, receives the bytes for the program, in order: what a person types and pastes, the replies
     * to its queries, and the reports it asks for when the view gains or loses focus and when the theme turns dark
     * or light.
     */
    onInput?(bytes: Uint8Array<ArrayBuffer>): void;
    /**
     * Without a session, receives the grid that fits the view's element, once it's laid out and whenever that grid
     * changes. The first comes after the view is made, when the element is laid out, so start the program then to
     * open it at that grid. Resize the program's PTY to it, then the view with `resize` where the program's output
     * takes the new grid. Without it, the view resizes itself at once.
     */
    onFit?(columns: number, rows: number): void;
    /**
     * Receives the title the program sets, such as the directory a shell shows or the file Vim edits, whenever it
     * changes. An empty title asks for the app's own.
     */
    onTitle?(title: string): void;
    /**
     * Receives the directory the shell reports it's in whenever it changes, as the file URL the shell sent, such as
     * `file://host/Users/me/a%20b`. The host names the shell's computer. An empty URL means the shell doesn't say.
     * fish reports it on its own, and other shells once they're set up to.
     */
    onWorkingDirectory?(url: string): void;
    /**
     * Receives how far a program says a long task has come whenever it changes, such as cargo's build, or undefined
     * once the program removes it or resets the terminal. A program that exits can leave it in place.
     */
    onProgress?(progress: TerminalProgress | undefined): void;
    /**
     * Called once for each write of output in which the program rang the bell, however many times it rang, so an app
     * can play a sound, flash or badge the tab. Thrush never sounds or flashes on its own, so an app without it shows
     * nothing. A replay never rings, so a bell rung while no client was attached isn't heard.
     */
    onBell?(): void;
    /**
     * Receives each notification a program posts, in order. A replay never posts one, so a notification posted while
     * no client was attached is missed.
     */
    onNotification?(notification: TerminalNotification): void;
    /**
     * Opens a link a person clicks or taps, in place of the browser opening it in a new tab. Receives the link and the
     * click, whose button and modifiers say how it was clicked. A tap's click holds none. The browser's own menu over
     * a link still opens it itself.
     */
    onLink?(url: string, event: MouseEvent): void;
    /**
     * Receives how many matches find has and the current match's number, counting from the newest at 1, or 0 when
     * none is current. It hears them as the view draws after each find, and whenever output changes them, so an app's
     * bar can read, say, "3 of 12" while the program writes. Ending find gives 0 and 0.
     */
    onMatches?(count: number, current: number): void;
    /** The view's colors. Without them, it follows the system's dark or light appearance with `TerminalTheme`'s. */
    theme?: TerminalTheme;
    /** A CSS font family of monospaced fonts. The system's monospaced font is the default. */
    fontFamily?: string;
    /** The font's size in CSS pixels, from 6 to 96, and 13 by default. */
    fontSize?: number;
    /**
     * Each row's height as a multiple of the font's size, from 1 to 3, and 18/14 by default. A row is never shorter
     * than the font's own height, so 1 sets rows as close as the font allows.
     */
    lineHeight?: number;
    /** Whether the cursor blinks while the view has focus, unless the program asks for a steady one. It does by default. */
    blinksCursor?: boolean;
    /**
     * Whether a touch screen floats iPhone's key row of Esc, Ctrl, Tab and the arrows above the soft keyboard while
     * the view has focus. It does by default. Without it, the grid fits above the keyboard itself.
     */
    showsKeyRow?: boolean;
}

/**
 * A terminal and the view that shows it, which fills the element it's given. Show a session in it, or write the
 * program's output to it and send its input to the program.
 */
export class TerminalView {
    #handle: number;
    /** The title, working directory and progress the app last heard, with the progress as its state × 256 + percent. */
    #heard: [string, string, number] = ["", "", 0];
    /** What the app has yet to hear, in the order the writes made it. */
    #untold: (() => void)[] = [];
    readonly #options: TerminalViewOptions;
    readonly #driver: Driver | undefined;
    readonly #font: Font;
    readonly #element = document.createElement("div");
    readonly #scroller = document.createElement("div");
    /** Below the canvas, as tall as the history above the latest, so the scroller travels as far as the view does. */
    readonly #extent = document.createElement("div");
    readonly #textarea = document.createElement("textarea");
    readonly #anchor = document.createElement("a");
    /**
     * On a touch screen, the keys a soft keyboard lacks, in a glass capsule that floats above it while the view has
     * focus. Its modifier key arms Control for the next key and raises a chooser that offers Option or Shift instead.
     * It lives in the page's body, outside the view, so the view never takes its taps, and in the top layer, so nothing
     * that clips or covers the view hides it. Without its keys, it only marks the part of the page the keyboard leaves.
     */
    readonly #keyRow = document.createElement("div");
    readonly #row: Element;
    readonly #chooser: Element;
    /** The modifier armed for the next key, Shift 1, Alt 2 or Control 4, or none. */
    #armed = 0;
    /**
     * The CSS pixels of the view a person can't see while the key row shows: at its top, above a visual viewport the
     * browser panned, and at its bottom, under the key row and the keyboard below it.
     */
    #inset = { top: 0, bottom: 0 };
    readonly #observer = new ResizeObserver((entries) =>
        this.#resized(entries.find((entry) => entry.target === this.#canvas)),
    );
    /**
     * Hears whether the view is within a screen's length of what a person sees in each scroller it lies in, the page
     * included, so it draws before a scroll brings it into sight. A root margin as well would compound with it, and
     * keep a view near though it's screens away.
     */
    readonly #near = new IntersectionObserver((entries) => this.#show(entries.at(-1)!.isIntersecting), {
        scrollMargin: "100%",
    });
    /** Whether the view is hidden, as in a tab that isn't chosen or far from the screen, where it draws nothing. */
    #hidden = false;
    readonly #listening = new AbortController();
    readonly #canvas = document.createElement("canvas");
    readonly #renderer: Renderer;
    #theme: TerminalTheme | undefined;
    /** The canvas's size in device pixels, and the device pixels in a CSS pixel. */
    #pixels = { width: 0, height: 0, scale: 1 };
    #fits = { columns: 0, rows: 0 };
    /** Where the last frame sat. */
    #place: Place = {
        position: 0,
        latest: 0,
        cursor: { x: NaN, y: NaN },
        spinner: { x: 0, y: 0, ink: 0 },
        matches: [0, 0],
    };
    /** Whether a find waits for the next frame to tell the app its matches. */
    #finding = false;
    #rowHeight = 0;
    #advance = 0;
    /** The scroller's offset as the view last left it or took it, so a scroll event that reports it moved nothing. */
    #top = 0;
    /** Whether the scroller is carrying a scroll that stopped near the latest the rest of the way. */
    #resting = false;
    #focused = false;
    #moving = false;
    #composing = false;
    /** The last mouse event over the view, where the pointer rests. */
    #over: MouseEvent | undefined;
    /** The last event the pointer took, which says whether the link key is held. */
    #held: MouseEvent | KeyboardEvent = new KeyboardEvent("keyup");
    /** Whether a press in the view holds a button, and whether it was a Control-click, the secondary click on Apple's platforms. */
    #pressing = false;
    #controlClick = false;
    /** Whether the program took the last press, and with it the menu. */
    #reported = false;
    /** Whether the last release opens the link under it. */
    #opens = false;
    #frame = 0;
    #timer: ReturnType<typeof setTimeout> | undefined;
    #rising: ReturnType<typeof setTimeout> | undefined;
    #ending: ReturnType<typeof setTimeout> | undefined;
    /** The spinner over the cursor while a session waits for its shell, and the moment it waits before it shows. */
    #spinner: SVGSVGElement | undefined;
    #waiting: ReturnType<typeof setTimeout> | undefined;
    /** Whether the session reached its shell in this view, so a later wait reconnects. */
    #reached = false;
    /** Whether another client took the session's shell, which a click takes back once no second click follows. */
    #displaced = false;
    #reclaiming: ReturnType<typeof setTimeout> | undefined;
    /** When the last press began. */
    #pressed = 0;
    /**
     * The touch in progress: where it began, whether it goes to the program once its first move across rows picks,
     * and the times and page offsets its first finger moved through.
     */
    #swipe: { x: number; y: number; passes?: boolean; moves: [number, number][] } = {
        x: 0,
        y: 0,
        passes: false,
        moves: [],
    };
    #gliding = 0;

    constructor(options: TerminalViewOptions) {
        if (!(options.element instanceof HTMLElement)) throw new TypeError("A view takes the element it fills.");
        const driver = options.session && drivers.get(options.session);
        if (driver && (options.onInput || options.onFit)) {
            throw new TypeError("A view that shows a session takes no onInput or onFit.");
        }
        if (driver?.view) throw new Error("A session shows in one view at a time.");
        this.#handle = core.thrush_new(80, 24, defaultHistoryLimit);
        this.#options = options;
        this.#driver = driver;
        this.#font = {
            family: options.fontFamily ?? macFont.family,
            size: options.fontSize ?? macFont.size,
            lineHeight: options.lineHeight ?? macFont.lineHeight,
        };
        checkFont(this.#font);
        this.#renderer = new Renderer(core, this.#handle, this.#canvas, this.#font, () => this.#requestFrame());
        const signal = this.#listening.signal;
        const [element, scroller, canvas, textarea, anchor] = [
            this.#element,
            this.#scroller,
            this.#canvas,
            this.#textarea,
            this.#anchor,
        ];
        // The view takes its element's padding, and margins as wide lay it over that padding, so the padding shows the
        // terminal and takes its clicks and scrolls. A flex container would shrink it until the margins are set.
        element.style.cssText =
            "position: relative; box-sizing: content-box; flex-shrink: 0; width: 100%; height: 100%; " +
            "padding: inherit; overflow: hidden; cursor: text";
        // The page's own scroller moves the view through history, and the canvas stays at its top. Its scroll bar
        // keeps its room while there's no history, so the grid doesn't change as history starts.
        scroller.style.cssText =
            "position: absolute; left: 0; top: 0; width: 100%; height: 100%; overflow: hidden auto; " +
            "overscroll-behavior: none; scrollbar-gutter: stable";
        scroller.tabIndex = -1;
        canvas.style.cssText = "position: sticky; top: 0; display: block; width: 100%; height: 100%";
        this.#extent.style.cssText = "width: 1px; height: 0";
        // The textarea sits on the cursor's cell, where the system shows a composition's candidates, and shows the
        // composition there over the grid.
        textarea.style.cssText =
            "position: absolute; left: 0; top: 0; width: 1px; height: 1px; margin: 0; padding: 0; border: 0; " +
            "opacity: 0; resize: none; overflow: hidden; white-space: pre; caret-color: transparent; outline: none; " +
            `font: ${css(this.#font, 1)}`;
        for (const name of ["autocapitalize", "autocomplete", "autocorrect"]) textarea.setAttribute(name, "off");
        textarea.spellcheck = false;
        // A web or app link under a mouse is a link of the page's too, so the browser shows where it goes and offers
        // its menu. It lies in the scroller, which a wheel over it scrolls, and shows the view's pointer.
        anchor.target = "_blank";
        anchor.rel = "noreferrer";
        anchor.tabIndex = -1;
        anchor.hidden = true;
        anchor.style.cssText = "position: absolute; cursor: inherit";
        scroller.append(canvas, this.#extent, anchor);
        const keyRow = this.#keyRow,
            keys = keyRow.attachShadow({ mode: "open" });
        keys.adoptedStyleSheets = [keyRowStyle];
        keys.innerHTML = keyRowHTML;
        this.#row = keys.children[0]!;
        this.#chooser = keys.children[1]!;
        if (options.showsKeyRow === false) this.#row.remove();
        keyRow.popover = "manual";
        keyRow.hidden = true;
        element.append(scroller, textarea);
        document.body.append(keyRow);
        this.#applyTheme(options.theme);
        if (driver) {
            // The session's actions change the terminal through these, as the view's public methods would for an app.
            const handle = this.#handle;
            driver.view = {
                write: (bytes) => this.#write(bytes),
                resize: (columns, rows) => {
                    core.thrush_resize(handle, columns, rows);
                    this.#requestFrame();
                },
                reset: (columns, rows, newShell, historyLimit) => {
                    core.thrush_reset(handle, columns, rows, +newShell, historyLimit ?? -1);
                    this.#requestFrame();
                    if (newShell) this.#tell();
                },
                report: () => this.#output(core.thrush_report(handle)),
                status: (status) => this.#status(status),
            };
        }

        element.addEventListener("mousedown", (event) => this.#press(event), { signal });
        element.addEventListener(
            "mousemove",
            (event) => {
                this.#over = event;
                if (!event.buttons) this.#pointer(3, event);
            },
            { signal },
        );
        element.addEventListener(
            "mouseleave",
            (event) => {
                this.#pointer(4, event);
                this.#over = undefined;
            },
            { signal },
        );
        // A drag goes on outside the view, until its buttons come up.
        window.addEventListener(
            "mousemove",
            (event) => {
                const { buttons } = event;
                if (this.#pressing && buttons) this.#pointer(1, event, buttons & 1 ? 0 : buttons & 4 ? 1 : 2);
            },
            { signal },
        );
        window.addEventListener(
            "mouseup",
            (event) => {
                if (!this.#pressing) return;
                const result = this.#pointer(2, event, event.button);
                this.#pressing = event.buttons !== 0;
                // A double click selects a word instead, as a press while it waits says.
                if (this.#displaced && (result & 7) === 5 && event.timeStamp - this.#pressed < 500) {
                    this.#reclaiming = setTimeout(() => this.#driver!.reclaim(), 500);
                }
                // No mouse rests over a link on a touch screen, so a tap opens its link through the anchor itself.
                if (this.#opens && !hovers.matches && !this.#anchor.hidden) this.#anchor.click();
            },
            { signal },
        );
        // The link modifier engages the link under a resting pointer, even while another view has focus.
        for (const type of ["keydown", "keyup"] as const) {
            window.addEventListener(type, (event) => event.key === linkKey && this.#over && this.#pointer(4, event), {
                signal,
            });
        }
        window.addEventListener("blur", () => this.#over && this.#pointer(4, new KeyboardEvent("keyup")), { signal });
        element.addEventListener("contextmenu", (event) => this.#menu(event), { signal });
        // A click opens the link only where the core's rule does, and a middle click unless the program takes it.
        anchor.addEventListener("click", (event) => this.#openLink(event, this.#opens), { signal });
        anchor.addEventListener("auxclick", (event) => event.button === 1 && this.#openLink(event, !this.#reported), {
            signal,
        });
        element.addEventListener("wheel", (event) => this.#wheel(event), { signal });
        // A swipe goes to the program as a wheel does, and glides on once the finger lifts. A touch during the glide
        // stops it and joins its scroll. A swipe follows its first finger until a finger lifts.
        element.addEventListener(
            "touchstart",
            (event) => {
                const [touch, another] = event.touches;
                if (another) return;
                this.#swipe = {
                    ...this.#point(touch!),
                    passes: this.#stopGlide() || undefined,
                    moves: [[event.timeStamp, touch!.clientY]],
                };
            },
            { passive: true, signal },
        );
        element.addEventListener("touchmove", (event) => this.#swiped(event), { passive: false, signal });
        for (const type of ["touchend", "touchcancel"] as const) {
            element.addEventListener(type, (event) => this.#lifted(event), { signal });
        }
        // The scroller takes focus from a press on its scroll bar, and passes it on, so keys still reach the program.
        scroller.addEventListener("focus", () => textarea.focus({ preventScroll: true }), { signal });
        scroller.addEventListener("scroll", () => this.#scrolled(), { signal });
        scroller.addEventListener("scrollend", () => this.#scrollEnded(), { signal });
        // A person who scrolls while the scroller carries a scroll to the latest takes it over, as a wheel does.
        scroller.addEventListener("pointerdown", () => (this.#resting = false), { passive: true, signal });
        textarea.addEventListener("keydown", (event) => this.#key(event), { signal });
        textarea.addEventListener(
            "compositionstart",
            () => {
                // A composition goes to the latest, as typing does, and shows at the cursor there at once.
                this.#composing = true;
                this.#stopGlide();
                core.thrush_scroll_to_latest(this.#handle);
                this.#draw();
                this.#placeTextarea();
            },
            { signal },
        );
        textarea.addEventListener(
            "compositionend",
            () => {
                this.#takeText();
                this.#placeTextarea();
            },
            { signal },
        );
        textarea.addEventListener("input", () => (this.#composing ? this.#placeTextarea() : this.#takeText()), {
            signal,
        });
        // Safari and Chrome offer Copy with nothing selected in the textarea only when its beforecopy is cancelled.
        for (const type of ["beforecopy", "copy"]) {
            textarea.addEventListener(
                type,
                (event) => {
                    const text = this.#selectedText();
                    if (!text) return;
                    event.preventDefault();
                    (event as ClipboardEvent).clipboardData?.setData("text/plain", text);
                    if (type === "copy") {
                        core.thrush_glow_copy(this.#handle);
                        this.#requestFrame();
                    }
                },
                { signal },
            );
        }
        textarea.addEventListener(
            "paste",
            (event) => {
                event.preventDefault();
                this.#text(event.clipboardData?.getData("text/plain") ?? "", true);
            },
            { signal },
        );
        textarea.addEventListener("focus", () => this.#focus(true), { signal });
        textarea.addEventListener("blur", (event) => event.relatedTarget === scroller || this.#focus(false), {
            signal,
        });
        // A tap on the key row keeps the textarea's focus, and with it the keyboard.
        keyRow.addEventListener("mousedown", (event) => event.preventDefault(), { signal });
        keys.addEventListener(
            "click",
            (event) => {
                const button = (event.target as Element).closest("button"),
                    { key, flag } = button?.dataset ?? {},
                    flags = this.#armed;
                if (key) this.sendKey({ key });
                else if (flag) this.#arm(flags === +flag ? 0 : +flag);
                else if (button === this.#row.children[1]) this.#arm(flags ? 0 : 4);
                else if (button) textarea.blur();
            },
            { signal },
        );
        visualViewport!.addEventListener("resize", () => this.#showKeys(), { signal });
        visualViewport!.addEventListener("scroll", () => this.#placeKeys(), { signal });
        dark.addEventListener("change", () => this.#theme ?? this.#applyTheme(undefined), { signal });
        opaque.addEventListener("change", () => this.#theme && this.#applyTheme(this.#theme), { signal });
        reducedMotion.addEventListener("change", () => this.#placeSpinner(), { signal });
        hovers.addEventListener("change", () => this.#requestFrame(), { signal });
        this.#observe();
        this.#watchScale();
        this.#loadFont();
        options.element.append(element);
        if (options.autoFocus) this.focus();
    }

    /** Moves the view to `element`, which it fills, keeping its terminal and focus. */
    mount(element: HTMLElement) {
        this.#live();
        // Chrome blurs the textarea as it leaves its old element, and the view keeps its focus instead.
        const focused = document.activeElement === this.#textarea;
        this.#moving = true;
        element.append(this.#element);
        if (focused) this.#textarea.focus({ preventScroll: true });
        this.#moving = false;
        // A scroller that leaves the document forgets its offset.
        this.#follow(this.#place.position);
    }

    /** Writes the program's output, and sends the replies to any queries in it as input. */
    write(bytes: Uint8Array) {
        this.#own();
        if (!(bytes instanceof Uint8Array)) throw new TypeError("Write a program's output as a Uint8Array.");
        const replies = this.#write(bytes);
        if (replies) this.#options.onInput?.(replies);
    }

    /** Resizes the terminal's grid, reflowing history at soft wraps. */
    resize(columns: number, rows: number) {
        this.#own();
        checkSize(columns, rows);
        core.thrush_resize(this.#handle, columns, rows);
        this.#requestFrame();
    }

    /**
     * Clears the terminal for a program's replay or a new program. The view keeps its theme, focus and fit. Write
     * the whole replay before the view next draws, in the same task, and the view keeps the reader's place in it.
     * The app hears what the reset cleared of the title, working directory and progress once the task ends, so a
     * replay in the same task tells it only what changed.
     */
    reset() {
        this.#own();
        core.thrush_reset(this.#handle, 0, 0, 0, -1);
        this.#requestFrame();
        queueMicrotask(() => {
            if (this.#handle >= 0) this.#tell();
        });
    }

    /** Gives the view keyboard focus. */
    focus() {
        this.#live();
        this.#textarea.focus({ preventScroll: true });
    }

    /**
     * Sends the program a key as a keyboard event names it, such as `ArrowUp`, `Escape` or `c`, with any of Control,
     * Alt and Shift, just as typing it would under the program's modes. A character types it, and Control or Alt
     * makes it a chord on every system. A named key the view doesn't send throws a TypeError. It takes the view to the
     * latest and leaves focus where it is, so a button outside the view sends keys without raising a soft keyboard.
     */
    sendKey(event: { key: string; ctrlKey?: boolean; altKey?: boolean; shiftKey?: boolean }) {
        this.#live();
        const { key, ctrlKey, altKey } = event,
            character = isCharacter(key);
        if (!character && !keys.includes(key)) throw new TypeError(`${key} isn't a key the view sends.`);
        if (!this.#sendKey(key, modifiers(event), !!(ctrlKey || altKey)) && character) this.#text(key, false);
    }

    /**
     * The last `lines` lines of history and the screen, as a copy of them reads, where a line the program wrapped
     * counts once and blank rows below the last text don't count. `Infinity` reads them all. It reads what the latest
     * write left, whether or not the view has drawn it.
     */
    text(lines: number): string {
        this.#live();
        return decoder.decode(output(core, core.thrush_last_lines(this.#handle, Math.min(lines, 2 ** 31 - 1))));
    }

    /** The selected text, as a copy reads it, or "" with nothing selected. */
    get selection(): string {
        this.#live();
        return this.#selectedText();
    }

    /**
     * Finds `query` in history and the screen, highlights every match, and makes the next one current, one older and
     * up the screen, then scrolls to it unless it shows. With a new query, or Match Case changed, the current match is
     * instead the newest the view shows, or the nearest above it. Call it as a person types in the app's bar and
     * presses Return. Case doesn't count unless `matchCase`, so "error" finds "Error" and "ERROR" too. `onMatches`
     * hears the count.
     */
    findNext(query: string, options?: { matchCase?: boolean }) {
        this.#find(query, options, 0);
    }

    /** Finds `query` as `findNext` does, but makes the previous match current, one newer and down the screen. */
    findPrevious(query: string, options?: { matchCase?: boolean }) {
        this.#find(query, options, 2);
    }

    /** Ends find as the app's bar closes. The highlights go, and the current match becomes the selection. */
    endFind() {
        this.#live();
        core.thrush_end_find(this.#handle);
        this.#finding = true;
        this.#requestFrame();
    }

    /** The session the view shows, or undefined for a view an app writes to. It stays after the view is disposed. */
    get session(): TerminalSession | undefined {
        return this.#options.session;
    }

    get theme(): TerminalTheme | undefined {
        return this.#theme;
    }

    set theme(theme: TerminalTheme | undefined) {
        this.#live();
        this.#applyTheme(theme);
    }

    get fontFamily(): string {
        return this.#font.family;
    }

    set fontFamily(family: string) {
        this.#setFont({ family });
    }

    get fontSize(): number {
        return this.#font.size;
    }

    set fontSize(size: number) {
        this.#setFont({ size });
    }

    get lineHeight(): number {
        return this.#font.lineHeight;
    }

    set lineHeight(lineHeight: number) {
        this.#setFont({ lineHeight });
    }

    /**
     * Removes the view and frees its terminal. Its other methods throw afterward. A session it showed lets go of its
     * socket, and the server keeps the shell for a while.
     */
    dispose() {
        if (this.#handle < 0) return;
        this.#driver?.hide();
        this.#listening.abort();
        this.#observer.disconnect();
        this.#near.disconnect();
        cancelAnimationFrame(this.#frame);
        this.#stopGlide();
        for (const timer of [this.#timer, this.#ending, this.#waiting, this.#reclaiming, this.#rising])
            clearTimeout(timer);
        this.#element.remove();
        this.#keyRow.remove();
        this.#renderer.dispose();
        core.thrush_dispose(this.#handle);
        this.#handle = -1;
    }

    #live() {
        if (this.#handle < 0) throw new Error("This terminal view was disposed.");
    }

    /** Checks that the app changes the terminal, rather than a session. */
    #own() {
        this.#live();
        if (this.#driver) throw new Error("A view that shows a session takes its output and grid from the session.");
    }

    /**
     * Writes output to the terminal, tells the app what it changed of the title, working directory and progress and
     * whether it rang the bell or posted notifications, and returns the replies to any queries in it.
     */
    #write(bytes: Uint8Array): Uint8Array<ArrayBuffer> | undefined {
        input(core, bytes);
        const replies = this.#output(core.thrush_write(this.#handle, bytes.length));
        this.#requestFrame();
        this.#tell();
        const { onBell, onNotification } = this.#options;
        if (core.thrush_bells(this.#handle)) this.#tellLater(onBell);
        const count = onNotification ? core.thrush_notifications(this.#handle) : 0;
        if (count) {
            const fields = decoder.decode(output(core, count)).split("\0");
            for (let index = 0; index + 1 < fields.length; index += 2) {
                this.#tellLater(onNotification, { title: fields[index]!, body: fields[index + 1]! });
            }
        }
        return replies;
    }

    /**
     * Tells the app what changed of the title, working directory and progress since it last heard. A view that doesn't
     * draw, such as one in a hidden tab, tells it too.
     */
    #tell() {
        const { onTitle, onWorkingDirectory, onProgress } = this.#options;
        const count = onTitle || onWorkingDirectory || onProgress ? core.thrush_changes(this.#handle) : 0;
        if (count) {
            const report = output(core, count),
                state = report[0]!,
                percent = report[1]!,
                [title, url] = decoder.decode(report.subarray(2)).split("\0") as [string, string],
                progress = state * 256 + percent,
                [lastTitle, lastURL, lastProgress] = this.#heard;
            this.#heard = [title, url, progress];
            if (title !== lastTitle) this.#tellLater(onTitle, title);
            if (url !== lastURL) this.#tellLater(onWorkingDirectory, url);
            if (progress !== lastProgress) {
                this.#tellLater(onProgress, state ? { state: progressStates[state - 1]!, percent } : undefined);
            }
        }
    }

    /**
     * Calls back once the task ends, after what the app has yet to hear, as a session tells its app. So a write's
     * replies go first, and what a callback writes is heard after the rest of the write that called it.
     */
    #tellLater<T extends unknown[]>(callback: ((...args: T) => void) | undefined, ...args: T) {
        if (!callback || this.#untold.push(() => callback(...args)) > 1) return;
        queueMicrotask(() => {
            const untold = this.#untold;
            try {
                for (const call of untold) call();
            } finally {
                this.#untold = [];
            }
        });
    }

    #observe() {
        // Safari measures only CSS pixels, which the view rounds to device pixels. A change to the element's padding
        // that keeps its size resizes the view's content.
        this.#observer.disconnect();
        this.#observer.observe(this.#element);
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

    #resized(entry?: ResizeObserverEntry) {
        if (!entry) return this.#layout();
        const { width, height } = entry.contentRect,
            device = entry.devicePixelContentBoxSize?.[0];
        // The device pixels can be at another scale than the page's ratio, as where a browser emulates a device.
        // Within the device box's rounding, the two agree.
        let scale = devicePixelRatio;
        if (device && width && Math.abs(device.inlineSize - width * scale) > 1) scale = device.inlineSize / width;
        const sized = this.#pixels.width * this.#pixels.height;
        this.#pixels = {
            width: device?.inlineSize ?? Math.round(width * scale),
            height: device?.blockSize ?? Math.round(height * scale),
            scale,
        };
        // A view hides as its size drops to none, as in a tab that isn't chosen, before the page paints. It shows as
        // it takes a size again, and hides again if the page then finds it far from the screen.
        if (sized && !(this.#pixels.width * this.#pixels.height)) this.#show(false);
        else if (!sized && this.#pixels.width * this.#pixels.height) {
            this.#hidden = false;
            this.#near.unobserve(this.#element);
            this.#near.observe(this.#element);
        }
        this.#layout();
    }

    /** Measures the font again and lays the view out in it, as a resize would. */
    #setFont(font: Partial<Font>) {
        this.#live();
        checkFont({ ...this.#font, ...font });
        Object.assign(this.#font, font);
        this.#textarea.style.font = css(this.#font, 1);
        this.#renderer.remeasure();
        this.#layout();
        this.#loadFont();
    }

    /**
     * The font was measured as it is now. A web font's faces that load later change its numbers and its glyphs, unless
     * the view has moved to another font.
     */
    #loadFont() {
        const font = css(this.#font, 1);
        const loads = [0, 1, 2, 3]
            .map((style) => css(this.#font, 1, (style & 1) > 0, style > 1))
            .filter((face) => !document.fonts.check(face))
            .map((face) => document.fonts.load(face));
        if (!loads.length) return;
        Promise.all(loads).then((faces) => {
            if (this.#handle < 0 || css(this.#font, 1) !== font || !faces.some((loaded) => loaded.length)) return;
            this.#renderer.remeasure(true);
            this.#layout();
        });
    }

    /** Draws the view as it comes near the screen, and as it leaves, gives up what it draws with. */
    #show(near: boolean) {
        if (near !== this.#hidden) return;
        this.#hidden = !near;
        if (near) return this.#layout();
        core.thrush_stop_blinking(this.#handle);
        this.#renderer.release();
    }

    /** Lays the view out on its canvas and draws it at once, since sizing the canvas cleared it. */
    #layout() {
        const { width, height, scale } = this.#pixels;
        if (!width || !height) return;
        // A hidden view keeps its canvas empty until it shows.
        if (!this.#hidden) {
            if (this.#canvas.width !== width) this.#canvas.width = width;
            if (this.#canvas.height !== height) this.#canvas.height = height;
        }
        // The grid lies in the element's padding, or the Mac's where it has none.
        const style = getComputedStyle(this.#element),
            padding = [style.paddingTop, style.paddingRight, style.paddingBottom, style.paddingLeft].map(parseFloat);
        this.#element.style.margin = padding.map((side) => `${-side}px`).join(" ");
        // The grid fits the part of the view a person sees, and starts at its top.
        const { top, bottom } = (this.#inset = this.#covered());
        this.#scroller.style.top = this.#textarea.style.top = `${top}px`;
        if (this.#spinner) this.#spinner.style.top = `${top}px`;
        const { columns, rows, rowHeight, advance } = this.#renderer.layout(
            width,
            height,
            scale,
            Math.round((top + bottom) * scale),
            padding.some(Boolean) ? (padding as Padding) : undefined,
        );
        this.#rowHeight = rowHeight;
        this.#advance = advance;
        this.#textarea.style.height = this.#textarea.style.lineHeight = `${rowHeight / scale}px`;
        if (columns !== this.#fits.columns || rows !== this.#fits.rows) {
            // A session opens at the first grid that fits.
            const first = !this.#fits.columns;
            this.#fits = { columns, rows };
            if (this.#driver) this.#driver[first ? "show" : "fit"](columns, rows);
            else if (this.#options.onFit) this.#options.onFit(columns, rows);
            else core.thrush_resize(this.#handle, columns, rows);
        }
        this.#draw();
    }

    #requestFrame() {
        if (!this.#hidden) this.#frame ||= requestAnimationFrame(() => this.#draw());
    }

    #find(query: string, options: { matchCase?: boolean } | undefined, flags: number) {
        this.#live();
        const bytes = encoder.encode(query);
        input(core, bytes);
        // A find can scroll, which a touch's glide would carry away from the match.
        this.#resting = false;
        this.#stopGlide();
        core.thrush_find(this.#handle, bytes.length, flags | (options?.matchCase ? 1 : 0));
        this.#finding = true;
        this.#requestFrame();
    }

    #draw() {
        cancelAnimationFrame(this.#frame);
        this.#frame = 0;
        if (this.#hidden) return;
        const time = performance.now() / 1000;
        const place = this.#renderer.draw(
            this.#focused,
            time,
            this.#options.blinksCursor ?? true,
            reducedMotion.matches,
            !this.#spinner,
            !hovers.matches,
        );
        if (place) {
            const [count, current] = place.matches,
                [lastCount, lastCurrent] = this.#place.matches;
            this.#place = place;
            if (this.#finding || count !== lastCount || current !== lastCurrent) {
                this.#finding = false;
                this.#options.onMatches?.(count, current);
            }
            const height = `${place.latest / this.#pixels.scale}px`;
            if (this.#extent.style.height !== height) this.#extent.style.height = height;
            this.#follow(place.position);
            this.#placeTextarea();
            this.#placeSpinner();
            // Output or a scroll moves the rows under a resting pointer, which engages the link under it now instead.
            if (this.#over) this.#pointer(4, this.#held);
        }
        this.#schedule(time);
    }

    /**
     * Shows where the session is. The program hears the pointer only while the session reaches its shell, and once
     * the session has waited a moment for it, a spinner covers the cursor.
     */
    #status(status: Status) {
        core.thrush_program_listens(this.#handle, status === Status.connected ? 1 : 0);
        clearTimeout(this.#reclaiming);
        this.#displaced = status === Status.displaced;
        this.#reached ||= status === Status.connected;
        if (status === Status.connecting || status === Status.resuming || status === Status.waiting) {
            // Most attachments finish before a spinner would help.
            this.#waiting ??= setTimeout(() => this.#spin(), 200);
            return;
        }
        clearTimeout(this.#waiting);
        this.#waiting = undefined;
        this.#spinner?.remove();
        this.#spinner = undefined;
        this.#requestFrame();
    }

    /** Shows the spinner, with the label a screen reader reads. Its spokes turn one at a time. */
    #spin() {
        const spinner = (this.#spinner = document.createElementNS("http://www.w3.org/2000/svg", "svg"));
        spinner.setAttribute("viewBox", "-50 -50 100 100");
        spinner.setAttribute("role", "status");
        spinner.setAttribute("aria-label", this.#reached ? "Reconnecting" : "Connecting");
        spinner.style.cssText =
            `position: absolute; left: 0; top: ${this.#inset.top}px; pointer-events: none; ` +
            "stroke: currentColor; stroke-width: 18; stroke-linecap: round";
        spinner.innerHTML = trail
            .map(
                (opacity, spoke) => `<line y1="-23" y2="-39" transform="rotate(${-45 * spoke})" opacity="${opacity}"/>`,
            )
            .join("");
        spinner.animate({ rotate: ["0deg", "360deg"] }, { duration: 800, iterations: Infinity, easing: "steps(8)" });
        this.#element.append(spinner);
        this.#placeSpinner();
        this.#requestFrame();
    }

    /**
     * Keeps the spinner on the cell the frame gives it, at the font's size, in the cursor's color, and still while
     * the page reduces motion.
     */
    #placeSpinner() {
        const spinner = this.#spinner;
        if (!spinner) return;
        const { x, y, ink } = this.#place.spinner,
            scale = this.#pixels.scale,
            [width, height] = [this.#advance / scale, this.#rowHeight / scale],
            side = this.#font.size;
        spinner.style.width = spinner.style.height = `${side}px`;
        spinner.style.translate = `${x / scale + (width - side) / 2}px ${y / scale + (height - side) / 2}px`;
        spinner.style.color = hex(ink);
        for (const turn of spinner.getAnimations()) reducedMotion.matches ? turn.pause() : turn.play();
    }

    /**
     * Draws again when an animation, blinking or held synchronized output next changes the view. While one plays or
     * a fade runs, that's the next refresh, which a timer would miss or land between.
     */
    #schedule(time: number) {
        clearTimeout(this.#timer);
        const delay = core.thrush_next_frame(this.#handle, time);
        if (delay <= 0) this.#requestFrame();
        else if (delay > 0) this.#timer = setTimeout(() => this.#requestFrame(), delay * 1000);
    }

    /**
     * Puts the scroller at `position`, in device pixels, unless it's within a CSS pixel already, as close as some
     * browsers place it.
     */
    #follow(position: number) {
        const scroller = this.#scroller,
            top = position / this.#pixels.scale;
        if (Math.abs(scroller.scrollTop - top) >= 1) scroller.scrollTop = top;
        this.#top = scroller.scrollTop;
    }

    /** A person's scroll moves the view. A scroller that isn't laid out, as under `display: none`, drops to its top. */
    #scrolled() {
        const top = this.#scroller.scrollTop;
        if (top === this.#top || !this.#scroller.clientHeight) return;
        this.#top = top;
        core.thrush_scroll_to(this.#handle, Math.round(top * this.#pixels.scale));
        this.#requestFrame();
    }

    /** Ends a scroll once it rests a moment, as a wheel that goes to the program scrolls nothing to end. */
    #endSoon() {
        clearTimeout(this.#ending);
        this.#ending = setTimeout(() => this.#scrollEnded(), 150);
    }

    /** A wheel that begins on the screen while the program takes scrolling turns into input until the scroll ends. */
    #wheel(event: WheelEvent) {
        this.#resting = false;
        // A trackpad's pinch comes as a wheel with Control, and zooms the page.
        if (event.ctrlKey) return;
        const { deltaY, deltaMode } = event,
            { x, y } = this.#point(event);
        const distance = Math.round(deltaY * (deltaMode ? this.#rowHeight : this.#pixels.scale));
        if (!this.#pass(distance, x, y, modifiers(event))) return;
        event.preventDefault();
        this.#endSoon();
    }

    /**
     * Passes `distance` device pixels of travel toward newer lines to the program, at a point on the canvas, when the
     * scroll it begins or joins goes there. Returns whether it did.
     */
    #pass(distance: number, x: number, y: number, flags = 0): boolean {
        const count = core.thrush_wheel(this.#handle, distance, flags, x, y);
        if (count >= 0) this.#send(count);
        return count >= 0;
    }

    /**
     * A swipe's first move across rows picks history or the program, and a swipe to the program keeps the scroller
     * still.
     */
    #swiped(event: TouchEvent) {
        const swipe = this.#swipe,
            y = event.touches[0]!.clientY;
        const distance = Math.round((swipe.moves.at(-1)![1] - y) * this.#pixels.scale);
        if (swipe.passes === false || (swipe.passes === undefined && !distance)) return;
        swipe.moves.push([event.timeStamp, y]);
        swipe.passes = this.#pass(distance, swipe.x, swipe.y);
        if (swipe.passes) event.preventDefault();
    }

    /**
     * A lift ends a swipe to the program, or glides it on at the speed of its last 100 ms unless the finger rested. A
     * touch that went to the program, or only stopped a glide, doesn't click.
     */
    #lifted(event: TouchEvent) {
        const { passes, moves } = this.#swipe;
        this.#swipe.passes = false;
        if (!passes) return;
        event.preventDefault();
        const [time, y] = moves.at(-1)!,
            [start, from] = moves.find(([at]) => at >= time - 100)!;
        if (time > start && event.timeStamp - time < 50) this.#glide((from - y) / (time - start));
        else this.#scrollEnded();
    }

    /**
     * Carries a lifted swipe on from `velocity`, in CSS pixels a millisecond toward newer lines, slowing at the rate a
     * scroll view does on Apple's platforms. Ends its scroll once it nearly stops, or once the scroll no longer goes to
     * the program.
     */
    #glide(velocity: number) {
        const start = performance.now();
        let passed = 0;
        const step = (now: number) => {
            // The speed falls 0.2% each millisecond, and the travel so far is its integral.
            const speed = velocity * 0.998 ** Math.max(0, now - start);
            const travel = Math.round(((speed - velocity) / Math.log(0.998)) * this.#pixels.scale);
            const passes = this.#pass(travel - passed, this.#swipe.x, this.#swipe.y);
            passed = travel;
            if (passes && Math.abs(speed) >= 0.05) {
                this.#gliding = requestAnimationFrame(step);
            } else {
                this.#gliding = 0;
                this.#scrollEnded();
            }
        };
        this.#gliding = requestAnimationFrame(step);
    }

    /** Stops a glide, and returns whether one was going. Its scroll goes on for a touch to join, or typing to end. */
    #stopGlide(): boolean {
        cancelAnimationFrame(this.#gliding);
        const gliding = this.#gliding > 0;
        this.#gliding = 0;
        return gliding;
    }

    /**
     * A scroll that stops within half a row of the latest carries on there, and then ends at the latest, so output
     * that arrived meanwhile is in view.
     */
    #scrollEnded() {
        const distance = this.#resting ? 0 : core.thrush_resting(this.#handle) / this.#pixels.scale;
        if (Math.abs(distance) >= 1 && !reducedMotion.matches) {
            this.#resting = true;
            return this.#scroller.scrollBy({ top: distance, behavior: "smooth" });
        }
        if (this.#resting) core.thrush_scroll_to_latest(this.#handle);
        else core.thrush_end_scroll(this.#handle);
        this.#resting = false;
        this.#requestFrame();
    }

    /** Draws with `theme`, or the system's appearance without one, once its colors are all valid. */
    #applyTheme(theme: TerminalTheme | undefined) {
        let colors: Uint32Array;
        if (theme) {
            if (theme.ansi.length !== 16) throw new RangeError(`A theme has 16 ANSI colors, not ${theme.ansi.length}.`);
            // The core derives a foreground or match color the theme leaves out.
            const derived = (color?: string) => (color === undefined ? -1 : rgb(color));
            colors = Uint32Array.from([
                ...[theme.foreground, theme.background, ...theme.ansi, theme.cursor].map(rgb),
                derived(theme.cursorForeground),
                rgb(theme.selection),
                ...[theme.selectionForeground, theme.match, theme.currentMatch].map(derived),
                0,
            ]);
        } else {
            colors = words(core, core.thrush_default_theme(dark.matches ? 1 : 0)).slice();
        }
        this.#theme = theme;
        const opacity = opaque.matches ? 1 : Math.min(Math.max(theme?.backgroundOpacity ?? 1, 0), 1);
        // The colors are followed by the background's opacity, as a float.
        new Float32Array(colors.buffer)[24] = opacity;
        input(core, new Uint8Array(colors.buffer));
        const result = core.thrush_theme(this.#handle);
        // The background fills the room a scroll bar keeps beside the canvas too, and below the grid's cells when
        // it's translucent.
        this.#element.style.background = translucent(colors[1]!, opacity);
        this.#textarea.style.background = hex(colors[1]!);
        this.#textarea.style.color = hex(colors[0]!);
        for (const [name, color] of [
            ["color", colors[0]!],
            ["--background", colors[1]!],
            ["--selection", colors[20]!],
            ["--selection-foreground", core.thrush_selection_foreground(this.#handle)],
        ] as const) {
            this.#keyRow.style.setProperty(name, hex(color));
        }
        this.#scroller.style.colorScheme = result & 1 ? "dark" : "light";
        this.#send(result >> 1);
        this.#requestFrame();
    }

    #key(event: KeyboardEvent) {
        if (event.isComposing || this.#composing) return;
        if (event.keyCode === 229 || event.metaKey) return;
        const { key, keyCode, altKey, ctrlKey, shiftKey } = event;
        // Off Apple, Control-Shift-C and Control-Insert copy, and Control-Shift-V and Shift-Insert paste, as in other
        // terminals there. Only the browser reads the clipboard, so it pastes. A key code names the letter on any layout.
        if (!apple && !altKey) {
            if (ctrlKey && keyCode === (shiftKey ? 67 : 45)) {
                event.preventDefault();
                document.execCommand("copy");
                return;
            }
            if (shiftKey && keyCode === (ctrlKey ? 86 : 45)) return;
        }
        // A character arrives as text, unless Control, or Alt where it doesn't type characters, makes its key a
        // chord. Some keyboards type characters with AltGr, which holds both.
        const chord = (ctrlKey || (altKey && !apple)) && !event.getModifierState("AltGraph");
        // A hardware keyboard's plain character types from its keydown, so its echo needn't wait for the frame a
        // change to the textarea takes. Dead keys, Option's characters and a touch screen's keyboard, which corrects
        // and predicts, type through the textarea.
        if (hovers.matches && !chord && !altKey && isCharacter(key)) {
            event.preventDefault();
            return this.#text(key, false);
        }
        if (this.#sendKey(key, modifiers(event), chord)) event.preventDefault();
    }

    /**
     * Sends a key as a keyboard event names it, with its modifiers and any armed one, and returns whether the core
     * took it. A character goes only in a chord, and otherwise is left to arrive as the text it types.
     */
    #sendKey(key: string, flags: number, chord: boolean): boolean {
        const named = keys.indexOf(key);
        flags |= this.#armed;
        if (named >= 0) return this.#keyed(() => core.thrush_key(this.#handle, named, flags));
        if (!chord || !isCharacter(key)) return false;
        const scalar = key.codePointAt(0)!;
        return this.#keyed(() => core.thrush_character_key(this.#handle, scalar, flags));
    }

    /**
     * Sends a key that `encode` encodes, which uses up an armed modifier, and returns whether the core took it.
     * Shift-Page Up and Shift-Page Down page through history.
     */
    #keyed(encode: () => number): boolean {
        const count = encode();
        if (!count) return false;
        this.#arm(0);
        if (count < 0) {
            this.#resting = false;
            this.#requestFrame();
        } else {
            this.#typed(count, encode);
        }
        return true;
    }

    /** Arms one modifier for the next key, or none, and raises the chooser while one is armed. */
    #arm(flags: number) {
        if (flags === this.#armed) return;
        this.#armed = flags;
        const chosen = [4, 2, 1].indexOf(flags),
            modifier = this.#row.children[1]!;
        modifier.setAttribute("aria-label", ["Option", "Shift"][chosen - 1] ?? "Control");
        modifier.setAttribute("aria-pressed", `${flags > 0}`);
        modifier.textContent = ["Opt", "Shift"][chosen - 1] ?? "Ctrl";
        [...this.#chooser.children].forEach((chip, index) => chip.setAttribute("aria-pressed", `${index === chosen}`));
        this.#chooser.toggleAttribute("inert", !flags);
    }

    /** Sends the text the textarea took, which waits for a composition to end. */
    #takeText() {
        this.#composing = false;
        this.#text(this.#textarea.value, false);
        this.#textarea.value = "";
    }

    #text(text: string, paste: boolean) {
        if (!text) return;
        const flags = this.#armed;
        if (flags && !paste && isCharacter(text)) {
            // An armed Shift types what the keyboard's own Shift would, when that's still one character.
            const shifted = flags === 1 ? text.toUpperCase() : text,
                scalar = (isCharacter(shifted) ? shifted : text).codePointAt(0)!;
            this.#keyed(() => core.thrush_character_key(this.#handle, scalar, flags));
            return;
        }
        this.#arm(0);
        const bytes = encoder.encode(text);
        const encode = () => {
            input(core, bytes);
            return core.thrush_text(this.#handle, bytes.length, paste ? 1 : 0);
        };
        this.#typed(encode(), encode);
    }

    /**
     * Sends a person's input, which took the view to the latest and let go of the selection, and shows a blinking
     * cursor again. A session that waits for its shell holds it, and encodes it again for the shell's modes. The view
     * draws only when that changed the picture, so the echo's frame is the next one.
     */
    #typed(count: number, encode: () => number) {
        this.#send(count, encode);
        this.#resting = false;
        this.#stopGlide();
        this.#follow(this.#place.latest);
        if (core.thrush_restart_cursor_blink(this.#handle, performance.now() / 1000)) this.#requestFrame();
    }

    /**
     * A press in the view focuses it, unless it holds a link down, as a tap on a link does on a touch screen. A press
     * on the scroll bar drags it.
     */
    #press(event: MouseEvent) {
        clearTimeout(this.#reclaiming);
        if (event.target === this.#scroller || event.button > 2) return;
        event.preventDefault();
        this.#pressing = true;
        this.#pressed = event.timeStamp;
        this.#controlClick = apple && event.button === 0 && event.ctrlKey;
        const result = this.#pointer(hovers.matches ? 0 : 5, event, event.button);
        this.#reported = (result & 7) === 1;
        if ((result & 7) === 0 && result & 16) return;
        this.#textarea.focus({ preventScroll: true });
    }

    /**
     * Hands the core what the mouse does, as thrush_pointer takes it, with the point and modifiers of `event`, or of
     * the resting pointer for a key's. Draws what it changed, shows the pointing hand while a link is engaged, sends
     * any report to the program and covers the link under the pointer.
     */
    #pointer(type: number, event: MouseEvent | KeyboardEvent, button = 0): number {
        const at = event instanceof MouseEvent ? event : this.#over;
        if (!at) return 0;
        this.#held = event;
        const { x, y } = this.#point(at);
        // A Control-click's button is the secondary one until it comes up, and the Control that made it isn't held.
        const secondary = button === 0 && this.#pressing && this.#controlClick;
        const result = core.thrush_pointer(
            this.#handle,
            type,
            secondary ? 2 : button,
            event.detail,
            (modifiers(event) & (secondary ? ~4 : ~0)) | (event.getModifierState(linkKey) ? 8 : 0),
            x,
            y,
        );
        if (result & 8) this.#requestFrame();
        const cursor = result & 16 ? "pointer" : "text";
        if (this.#element.style.cursor !== cursor) this.#element.style.cursor = cursor;
        this.#opens = (result & 7) === 4;
        this.#send(result >> 5);
        this.#cover(x, y);
        return result;
    }

    /**
     * Covers the web or app link under a mouse at `x`, `y` with the anchor, or hides the anchor off one. On a touch
     * screen it covers only a link a tap opens.
     */
    #cover(x: number, y: number) {
        const anchor = this.#anchor,
            count = hovers.matches || this.#opens ? core.thrush_link(this.#handle, x, y) : 0;
        anchor.hidden = !count;
        if (!count) return;
        const box = words(core, 4),
            [left = 0, top = 0, width = 0, height = 0] = new Float32Array(box.buffer, box.byteOffset, 4),
            href = decoder.decode(output(core, 16 + count).subarray(16)),
            scale = this.#pixels.scale;
        if (anchor.getAttribute("href") !== href) anchor.href = href;
        Object.assign(anchor.style, {
            left: `${left / scale}px`,
            top: `${this.#top + top / scale}px`,
            width: `${width / scale}px`,
            height: `${height / scale}px`,
        });
    }

    /** Lets a click on the anchor open its link, through the app's onLink when it has one, or cancels it. */
    #openLink(event: MouseEvent, opens: boolean) {
        const onLink = this.#options.onLink;
        if (opens && !onLink) return;
        event.preventDefault();
        if (opens) onLink!(this.#anchor.getAttribute("href")!, event);
    }

    /** Where a mouse event is on the canvas, in device pixels. */
    #point(event: MouseEvent | Touch) {
        const box = this.#canvas.getBoundingClientRect(),
            scale = this.#pixels.scale;
        return { x: (event.clientX - box.left) * scale, y: (event.clientY - box.top) * scale };
    }

    /**
     * The browser's menu, unless the program took the press. The textarea holds the selected text while the browser
     * builds the menu, which also takes back the page's selection from where a right-click moved it. Over a link the
     * menu is the link's, and elsewhere the textarea moves under the pointer so the menu edits it. Its Copy copies the
     * selection as ⌘C does, so the text goes once the menu's event is done, before anything could send it as input.
     */
    #menu(event: MouseEvent) {
        if (this.#reported) return event.preventDefault();
        const textarea = this.#textarea,
            box = this.#canvas.getBoundingClientRect();
        textarea.value = this.#selectedText();
        textarea.select();
        setTimeout(() => (textarea.value = ""));
        if (event.target === this.#anchor) return;
        textarea.style.transform = `translate(${event.clientX - box.left - 0.5}px, ${event.clientY - box.top - 0.5}px)`;
    }

    #selectedText(): string {
        const count = core.thrush_selected_text(this.#handle);
        return count ? decoder.decode(output(core, count)) : "";
    }

    /**
     * Keeps the textarea on the cursor's cell, where the system shows a composition's candidates. A composition
     * shows there over the grid, as wide as its text, within the view.
     */
    #placeTextarea() {
        const { x, y } = this.#place.cursor,
            scale = this.#pixels.scale,
            textarea = this.#textarea;
        if (Number.isNaN(x)) return;
        const viewWidth = this.#pixels.width / scale;
        let width = 1;
        if (this.#composing) {
            scratch.font = css(this.#font, 1);
            width = Math.min(viewWidth, Math.ceil(scratch.measureText(textarea.value).width) + 1);
        }
        textarea.style.width = `${width}px`;
        textarea.style.opacity = this.#composing ? "1" : "0";
        textarea.style.transform = `translate(${Math.max(0, Math.min(x / scale, viewWidth - width))}px, ${y / scale}px)`;
    }

    #focus(focused: boolean) {
        if (this.#moving) return;
        this.#focused = focused;
        if (!focused) this.#arm(0);
        this.#showKeys();
        this.#send(core.thrush_focus(this.#handle, focused ? 1 : 0));
        if (focused) core.thrush_restart_cursor_blink(this.#handle, performance.now() / 1000);
        this.#requestFrame();
    }

    /**
     * Shows the key row while the view has focus on a touch screen. A keyboard that rises resizes the visual viewport
     * once it lands, and the row waits to show there, or a moment for a hardware keyboard, which doesn't.
     */
    #showKeys(landed = false) {
        const keyRow = this.#keyRow,
            shows = this.#focused && !hovers.matches;
        clearTimeout(this.#rising);
        if (shows && keyRow.hidden && !landed && visualViewport!.height > innerHeight * 0.8) {
            this.#rising = setTimeout(() => this.#showKeys(true), 1000);
            return;
        }
        keyRow.hidden = !shows;
        keyRow.togglePopover(shows);
        this.#placeKeys();
    }

    /**
     * Floats the key row over the part of the page the keyboard leaves, and fits the grid between its top and the row,
     * even where the browser pans the page up to reveal the cursor. Where that leaves the grid no line, as in landscape
     * under a browser's bars, the row stays away and the keyboard covers the grid.
     */
    #placeKeys() {
        const keyRow = this.#keyRow,
            { width, height, offsetLeft, offsetTop } = visualViewport!;
        if (!keyRow.hidden) {
            Object.assign(keyRow.style, {
                width: `${width}px`,
                height: `${height}px`,
                transform: `translate(${offsetLeft}px, ${offsetTop}px)`,
            });
            const { top, bottom } = this.#covered();
            if (top + bottom > this.#canvas.clientHeight - this.#rowHeight / this.#pixels.scale) {
                this.#arm(0);
                keyRow.hidden = true;
                keyRow.togglePopover(false);
            }
        }
        const { top, bottom } = this.#covered();
        if (top !== this.#inset.top || bottom !== this.#inset.bottom) this.#layout();
    }

    /**
     * The CSS pixels of the view a person can't see while the key row shows. The row spans the part of the page the
     * keyboard leaves, so the view's top is hidden above the row's top, and its bottom under the row's keys, or under
     * the keyboard alone where the row has no keys.
     */
    #covered(): { top: number; bottom: number } {
        const keyRow = this.#keyRow,
            row = this.#row;
        if (keyRow.hidden) return { top: 0, bottom: 0 };
        const view = this.#element.getBoundingClientRect(),
            seen = keyRow.getBoundingClientRect(),
            keys = row.isConnected ? row.getBoundingClientRect().top : seen.bottom;
        return { top: Math.max(0, seen.top - view.top), bottom: Math.max(0, view.bottom - keys) };
    }

    /** Sends the `count` bytes of input the core left in its output buffer, and how to encode typed input again. */
    #send(count: number, encode?: () => number) {
        if (!count) return;
        const bytes = output(core, count);
        if (this.#driver) this.#driver.input(bytes, encode && (() => this.#output(encode())));
        else this.#options.onInput?.(bytes);
    }

    /** A copy of the `count` bytes the core left in its output buffer, or nothing for none. */
    #output(count: number): Uint8Array<ArrayBuffer> | undefined {
        return count > 0 ? output(core, count) : undefined;
    }
}

/** The modifiers of an event as the core takes them: Shift 1, Alt 2 and Control 4. */
function modifiers(event: { shiftKey?: boolean; altKey?: boolean; ctrlKey?: boolean }): number {
    return (event.shiftKey ? 1 : 0) | (event.altKey ? 2 : 0) | (event.ctrlKey ? 4 : 0);
}

/** A color, `0xrrggbb`, in CSS. */
function hex(color: number): string {
    return `#${color.toString(16).padStart(6, "0")}`;
}

/** A color, `0xrrggbb`, in CSS at `opacity`. */
function translucent(color: number, opacity: number): string {
    return `rgb(${color >>> 16} ${(color >>> 8) & 255} ${color & 255} / ${opacity})`;
}

/** Thrush's own dark or light theme, as the core keeps it. */
function builtIn(dark: number): Readonly<TerminalTheme> {
    const colors = words(core, core.thrush_default_theme(dark));
    const color = (index: number) => hex(colors[index]!);
    return Object.freeze({
        foreground: color(0),
        background: color(1),
        ansi: Object.freeze(Array.from(colors.subarray(2, 18), hex)),
        cursor: color(18),
        selection: color(20),
    });
}

/** A CSS color as `0xrrggbb`. */
function rgb(color: string): number {
    // A canvas resolves every kind of CSS color to sRGB, and ignores anything else, even a var() CSS.supports passes,
    // since it has no styles to resolve it. Its fill then stays `unset`.
    scratch.fillStyle = unset;
    scratch.fillStyle = color;
    if (typeof scratch.fillStyle !== "string") throw new TypeError(`${color} isn't a resolved CSS color.`);
    scratch.clearRect(0, 0, 1, 1);
    scratch.fillRect(0, 0, 1, 1);
    const [red, green, blue] = scratch.getImageData(0, 0, 1, 1).data;
    return (red! << 16) | (green! << 8) | blue!;
}
