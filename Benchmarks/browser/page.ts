// Times a terminal's frames in the page. Every WebGL2 draw and animation frame callback passes through here, so the
// page sees when either terminal draws without a hook of its own. thrush.ts and xterm.ts each make their terminal and
// hand it to `start`, which run.ts then drives.

/** What the benchmark asks of a terminal. */
export interface Terminal {
    /** Writes the program's output, and calls `parsed` once the terminal has taken it in, so its next frame shows it. */
    write(bytes: Uint8Array, parsed?: () => void): void;
    reset(): void;
    focus(): void;
}

/** A frame the terminal drew: when its drawing started and ended, how long it drew, and its animation time. */
interface Frame {
    start: number;
    end: number;
    work: number;
    time: number;
}

export interface FirstFrame {
    /** When the terminal's module and the page's had loaded, since the page started to load. */
    loaded: number;
    /** When the first frame that shows the written screen finished drawing. */
    drawn: number;
    /** When the GPU finished that frame. */
    finished: number;
}

export interface Keystroke {
    /** From the key's event to the end of the frame that shows its echo. */
    latency: number;
    /** How long that frame took to draw. */
    drawing: number;
}

export interface Output {
    /** From the first write to the end of the frame that shows the last. */
    duration: number;
    /** From the last message's write to the end of the frame that shows it. */
    behind: number;
    /** How long each frame took to draw, and the time from each frame to the next. */
    drawings: number[];
    gaps: number[];
}

declare global {
    interface Window {
        benchmark: {
            first: Promise<FirstFrame>;
            startTyping(): void;
            typed(): Keystroke[];
            /** Writes a workload in messages of about `chunk` bytes as fast as the page takes them, or at `rate` bytes a second. */
            output(name: string, chunk: number, rate?: number): Promise<Output>;
        };
    }
}

const frames: Frame[] = [];
const waiting: { after: number; resolve(frame: Frame): void }[] = [];
let drew = false;
let inFrame = false;
let context: WebGL2RenderingContext | undefined;
let finishNext: ((time: number) => void) | undefined;

for (const name of ["drawArrays", "drawElements", "drawArraysInstanced", "drawElementsInstanced"] as const) {
    const prototype = WebGL2RenderingContext.prototype as unknown as Record<string, (...args: unknown[]) => void>;
    const draw = prototype[name]!;
    prototype[name] = function (this: WebGL2RenderingContext, ...args: unknown[]) {
        draw.apply(this, args);
        drawn(this);
    };
}

function drawn(gl: WebGL2RenderingContext) {
    context = gl;
    if (drew || inFrame) {
        drew = true;
        return;
    }
    // A terminal can draw outside an animation frame, as Thrush does once its element is laid out. The frame ends
    // when the callback that drew returns.
    drew = true;
    const start = performance.now();
    queueMicrotask(() => {
        drew = false;
        const end = performance.now();
        record({ start, end, work: end - start, time: Number.NaN });
    });
}

const request = window.requestAnimationFrame.bind(window);
window.requestAnimationFrame = (callback) =>
    request((time) => {
        const start = performance.now();
        inFrame = true;
        drew = false;
        try {
            callback(time);
        } finally {
            inFrame = false;
            if (drew) {
                drew = false;
                const end = performance.now(),
                    last = frames.at(-1);
                // Two callbacks that draw in one frame make one frame.
                if (last?.time === time) {
                    last.work += end - start;
                    last.end = end;
                } else {
                    record({ start, end, work: end - start, time });
                }
            }
        }
    });

function record(frame: Frame) {
    if (finishNext && context) {
        context.readPixels(0, 0, 1, 1, context.RGBA, context.UNSIGNED_BYTE, new Uint8Array(4));
        finishNext(performance.now());
        finishNext = undefined;
    }
    frames.push(frame);
    for (let index = waiting.length - 1; index >= 0; index--) {
        const wait = waiting[index]!;
        if (frame.start >= wait.after) {
            waiting.splice(index, 1);
            wait.resolve(frame);
        }
    }
}

/** The first frame that starts drawing at or after `after`. */
const frameAfter = (after: number) => new Promise<Frame>((resolve) => waiting.push({ after, resolve }));

/**
 * Where each message of a workload ends: after `chunk` bytes, or where the synchronized update open there ends, as a
 * program writes each update whole. A terminal holds an update until it ends, so a message that stops inside one
 * would measure the hold rather than the drawing.
 */
function messages(bytes: Uint8Array, chunk: number): number[] {
    const text = new TextDecoder("latin1").decode(bytes),
        marks: { at: number; opens: boolean }[] = [],
        ends: number[] = [];
    for (let at = text.indexOf("\x1b[?2026"); at >= 0; at = text.indexOf("\x1b[?2026", at + 1)) {
        if (text[at + 7] === "h" || text[at + 7] === "l") marks.push({ at, opens: text[at + 7] === "h" });
    }
    let mark = 0,
        open = false;
    for (let end = chunk; end < bytes.length; end += chunk) {
        // Whether an update is open after the last whole sequence before the end.
        for (; mark < marks.length && marks[mark]!.at + 8 <= end; mark++) open = marks[mark]!.opens;
        if (open) {
            while (marks[mark]?.opens) mark++;
            end = mark < marks.length ? marks[mark++]!.at + 8 : bytes.length;
            open = false;
        }
        if (end < bytes.length) ends.push(end);
    }
    ends.push(bytes.length);
    return ends;
}

const animationFrame = () => new Promise<number>((resolve) => request(resolve));

const workload = async (name: string) => new Uint8Array(await (await fetch(`/workloads/${name}`)).arrayBuffer());

/** Shows the terminal `make` returns, which sends what a key types to `echo`, and starts what run.ts measures. */
export function start(make: (echo: (bytes: Uint8Array) => void) => Terminal) {
    const loaded = performance.now();
    const screen = workload("screen");
    let pressed = Number.NaN;
    const keystrokes: Keystroke[] = [];
    // Writes what a key typed back to the terminal, as a shell does, and times the frame that shows it. The replies
    // to the queries in a program's output aren't echoed.
    const terminal = make((bytes) => {
        const at = pressed;
        if (Number.isNaN(at)) return;
        pressed = Number.NaN;
        terminal.write(bytes, () =>
            frameAfter(performance.now()).then((frame) =>
                keystrokes.push({ latency: frame.end - at, drawing: frame.work }),
            ),
        );
    });
    const first = screen.then(async (bytes) => {
        let finished: Promise<number> | undefined;
        const frame = await new Promise<Frame>((resolve) =>
            terminal.write(bytes, () => {
                const parsed = performance.now();
                finished = new Promise((resolve) => (finishNext = resolve));
                frameAfter(parsed).then(resolve);
            }),
        );
        return { loaded, drawn: frame.end, finished: await finished! };
    });

    window.benchmark = {
        first,
        startTyping() {
            window.addEventListener("keydown", (event) => (pressed = event.timeStamp), { capture: true });
            terminal.focus();
        },
        typed: () => keystrokes,
        async output(name, chunk, rate) {
            const bytes = await workload(name);
            const ends = messages(bytes, chunk);
            terminal.reset();
            await animationFrame();
            await animationFrame();
            const from = frames.length;
            const start = performance.now();
            let wrote = 0;
            const parsed = await new Promise<number>((resolve) => {
                let next = 0;
                const write = () => {
                    const end = ends[next]!,
                        last = ++next === ends.length;
                    wrote = performance.now();
                    terminal.write(
                        bytes.subarray(next > 1 ? ends[next - 2] : 0, end),
                        last ? () => resolve(performance.now()) : undefined,
                    );
                    return last;
                };
                if (rate) {
                    // Each tick writes the messages that have arrived by then.
                    const tick = () => {
                        const due = ((performance.now() - start) / 1000) * rate;
                        while (ends[next]! <= due) if (write()) return;
                        setTimeout(tick, 1);
                    };
                    tick();
                    return;
                }
                // Each message arrives in its own task, as a socket's do, so the page can draw between them.
                const channel = new MessageChannel();
                channel.port1.onmessage = () => {
                    if (!write()) channel.port2.postMessage(0);
                };
                channel.port2.postMessage(0);
            });
            const final = await frameAfter(parsed);
            const run = frames.slice(from, frames.indexOf(final) + 1);
            return {
                duration: final.end - start,
                behind: final.end - wrote,
                drawings: run.map((frame) => frame.work),
                gaps: run.slice(1).map((frame, index) => frame.end - run[index]!.end),
            };
        },
    };
}
