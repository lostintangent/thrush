// Plays each recording to the integration client in order, at its recorded grid and pace, and checks every input,
// reply and resize the client sends. Vim's recording detaches and resumes, so its second socket replaces the first.
import assert from "node:assert/strict";
import type { ServerWebSocket } from "bun";

type Grid = { columns: number; rows: number };
type Event = {
    name: string; offsetMicroseconds: number; resize?: Grid; bytes?: string; input?: string; reply?: string;
    replyOffsetMicroseconds?: number; lifecycle?: { type: "detach" | "ready" }; checkpoint?: unknown;
};
type Socket = ServerWebSocket<{ id: string; grid: Grid }>;
type Frame = { kind: "open" | "close"; socket: Socket } | { kind: "message"; data: string | Buffer };
const size = (data: string | Buffer) => typeof data === "string" ? Buffer.byteLength(data) : data.length;

async function workflow(name: string, client: string) {
    const fixture: Grid & { events: Event[] } = await Bun.file(
        new URL(`../../Fixtures/recordings/${name}.json`, import.meta.url)).json();
    let sink!: ReadableStreamDefaultController<Frame>;
    const frames = new ReadableStream<Frame>({ start(controller) { sink = controller; } }).getReader();
    let owner: Socket | undefined;
    let at = "fresh attachment", canResume = false, canExit = false, queuedBytes = 0, queuedFrames = 0;
    const failure = Promise.withResolvers<never>();
    function receive(frame: Frame) {
        if (frame.kind === "message") queuedBytes += size(frame.data);
        if (++queuedFrames > 1024 || queuedBytes > 64 * 1024) return failure.reject(Error(`${at}: too much input queued`));
        sink.enqueue(frame);
    }
    const server = Bun.serve({
        hostname: "127.0.0.1", port: 0,
        fetch(request, server) {
            const q = new URL(request.url).searchParams;
            const id = q.get("id"), grid = { columns: Number(q.get("cols")), rows: Number(q.get("rows")) };
            if (!id || !server.upgrade(request, { data: { id, grid } })) return new Response(null, { status: 400 });
        },
        websocket: {
            data: {} as Socket["data"], idleTimeout: 0, maxPayloadLength: 64 * 1024,
            open(socket) {
                if (owner && !canResume) return failure.reject(Error(`${at}: unexpected attachment`));
                const previous = owner;
                owner = socket;
                canResume = false;
                previous?.close(4000, "replaced");
                receive({ kind: "open", socket });
            },
            close(socket) {
                if (owner !== socket || canExit) return;
                if (!canResume) return failure.reject(Error(`${at}: unexpected detach`));
                receive({ kind: "close", socket });
            },
            message(socket, data) {
                if (owner !== socket) return;
                if (typeof data === "string" && !canExit && JSON.parse(data).type === "exit")
                    return failure.reject(Error(`${at}: exit before the final checkpoint`));
                receive({ kind: "message", data: typeof data === "string" ? data : Buffer.from(data) });
            },
        },
    });
    let remainder = Buffer.alloc(0);
    const show = (bytes: Buffer) => JSON.stringify(bytes.toString("latin1"));
    const next = async () => {
        const timer = setTimeout(() => failure.reject(Error(`${at}: no frame for 15 seconds`)), 15000);
        const { value } = await frames.read();
        clearTimeout(timer);
        assert(value, `${at}: no frame`);
        queuedFrames--;
        if (value.kind === "message") queuedBytes -= size(value.data);
        return value;
    };
    const control = async (expected: { type: string; cols?: number; rows?: number }) => {
        assert.equal(remainder.length, 0, `${at}: extra stdin before control`);
        const frame = await next();
        if (frame.kind !== "message" || typeof frame.data !== "string") {
            throw Error(`${at}: expected ${expected.type}, got ${frame.kind === "message" ? show(frame.data as Buffer) : frame.kind}`);
        }
        assert.deepEqual(JSON.parse(frame.data), expected, at);
    };
    const bytes = async (kind: string, encoded: string) => {
        const expected = Buffer.from(encoded, "base64");
        for (let i = 0; i < expected.length;) {
            if (!remainder.length) {
                const frame = await next();
                assert(frame.kind === "message" && Buffer.isBuffer(frame.data), `${at}: expected binary ${kind}`);
                remainder = Buffer.from(frame.data);
            }
            const count = Math.min(remainder.length, expected.length - i);
            if (!remainder.subarray(0, count).equals(expected.subarray(i, i + count)))
                throw Error(`${at}: expected ${kind} ${show(expected)}, got ${show(remainder.subarray(0, expected.length - i))} at byte ${i}`);
            i += count;
            remainder = remainder.subarray(count);
        }
    };
    let grid: Grid = { columns: fixture.columns, rows: fixture.rows }, id: string | undefined;
    const attach = async (resumed: boolean) => {
        let frame = await next();
        if (resumed && frame.kind === "close") frame = await next();
        assert(frame.kind === "open", `${at}: expected attachment`);
        const { socket } = frame;
        assert.deepEqual(socket.data.grid, grid, at);
        if (resumed) assert.equal(socket.data.id, id, at);
        id = socket.data.id;
        assert(socket.sendText(JSON.stringify({ type: "ready", resumed })) > 0, at);
        return socket;
    };
    const play = async () => {
        let socket = await attach(false);
        let origin = performance.now() - fixture.events[0]!.offsetMicroseconds / 1000;
        for (const event of fixture.events) {
            at = event.name;
            const sync = (offset = event.offsetMicroseconds) => { origin = performance.now() - offset / 1000; };
            if (event.lifecycle?.type === "detach") { assert.equal(remainder.length, 0, at); canResume = true; }
            if (event.lifecycle?.type === "ready") {
                socket = await attach(true);
                sync();
            }
            if (event.resize) {
                grid = event.resize;
                const resize = { type: "resize", cols: grid.columns, rows: grid.rows };
                await control(resize);
                assert(socket.sendText(JSON.stringify(resize)) > 0, at);
                sync();
            }
            if (event.bytes) {
                const wait = origin + event.offsetMicroseconds / 1000 - performance.now();
                if (wait >= 1) await Bun.sleep(wait);
                assert(socket.sendBinary(Buffer.from(event.bytes, "base64")) > 0, at);
            }
            if (event.reply) { await bytes("reply", event.reply); sync(event.replyOffsetMicroseconds); }
            if (event.input) { await bytes("input", event.input); sync(); }
            if (event.checkpoint && !event.bytes && !event.input) sync();
        }
        canExit = true;
        await control({ type: "exit" });
        socket.close(1000);
    };
    const child = Bun.spawn([client, "--workflow", name, server.url.origin], { stdout: "inherit", stderr: "inherit" });
    const timer = setTimeout(() => failure.reject(Error(`${name}: timed out at ${at}`)), 90_000);
    try {
        await Promise.race([Promise.all([play(), child.exited.then(code => assert.equal(code, 0, name))]), failure.promise]);
    } finally {
        clearTimeout(timer);
        child.kill();
        owner = undefined;
        await server.stop(true);
        await frames.cancel();
    }
}

if (!process.argv[2]) throw Error("Pass the ThrushIntegration executable");
for (const name of ["shell-workflow", "vim-resume", "codex-session"]) await workflow(name, process.argv[2]);
