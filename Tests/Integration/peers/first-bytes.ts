// Plays the first-bytes recording to the integration client and verifies the complete wire exchange.
import assert from "node:assert/strict";
import type { ServerWebSocket } from "bun";
import fixture from "../../Fixtures/recordings/first-bytes.json";

type Attachment = {
    minimumGrid: boolean;
    received: number;
    complete: boolean;
};

if (process.argv.length !== 3) throw new Error("Usage: bun Tests/Integration/peers/first-bytes.ts PATH_TO_CLIENT");
const command = process.argv[2];
const backgroundQuery = "\x1b]11;?\x07";
const bytes = (base64: string) => [...Buffer.from(base64, "base64")];
const output = fixture.events.filter(event => event.bytes);
const expectedInput = fixture.events.flatMap(event => [event.reply, event.input].filter(Boolean).map(bytes));
const finished = Promise.withResolvers<void>();
let attachmentCount = 0;
let fixturesAccepted = 0;
let exitsAccepted = 0;

async function replay(socket: ServerWebSocket<Attachment>) {
    const start = performance.now();
    for (const event of output) {
        const remaining = start + event.offsetMicroseconds / 1_000 - performance.now();
        if (remaining >= 1) await Bun.sleep(remaining);
        assert(socket.sendBinary(Buffer.from(event.bytes, "base64")) > 0, "Fixture frame failed to send");
    }
}

const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    fetch(request, server) {
        try {
            const url = new URL(request.url);
            // The client opens the app's own path and query as given, and adds only the shell and its grid.
            assert.equal(url.pathname, "/apps/terminal");
            const items = url.searchParams;
            assert.deepEqual([...items.keys()], ["token", "id", "cols", "rows"]);
            assert.equal(items.get("token"), "first+bytes");
            const minimumGrid = attachmentCount === 1;
            assert.equal(items.get("cols"), String(minimumGrid ? 2 : fixture.columns));
            assert.equal(items.get("rows"), String(minimumGrid ? 2 : fixture.rows));
            assert.equal(items.get("id"), "thrush + session/1 & 100%");
            assert(attachmentCount < 2, "Unexpected extra attachment");
            if (minimumGrid) assert.equal(fixturesAccepted, 1);
            if (!server.upgrade(request, { data: { minimumGrid, received: 0, complete: false } })) {
                throw new Error("Expected a WebSocket upgrade");
            }
            attachmentCount++;
        } catch (error) {
            finished.reject(error);
            return new Response("Unexpected terminal attachment", { status: 400 });
        }
    },
    websocket: {
        data: {} as Attachment,
        open(socket) {
            socket.sendText(JSON.stringify({ type: "ready", resumed: false }));
            if (socket.data.minimumGrid) socket.sendBinary(new TextEncoder().encode("AB" + backgroundQuery));
            else void replay(socket).catch(finished.reject);
        },
        message(socket, message) {
            try {
                const state = socket.data;
                assert(!state.complete, "Unexpected frame after the exchange completed");
                if (state.minimumGrid) {
                    // This shell queries its background before and after the host switches its palette.
                    if (state.received === 0 || state.received === 3) {
                        assert(typeof message !== "string", "Expected a binary background-color reply");
                        const rgb = state.received === 0 ? "ffff/ffff/ffff" : "0000/0000/0000";
                        assert.equal(new TextDecoder().decode(message), "\x1b]11;rgb:" + rgb + "\x1b\\");
                        state.received++;
                        return;
                    }
                    assert.equal(typeof message, "string", "Expected a resize or exit control");
                    const control = JSON.parse(message as string);
                    const controls = [{ type: "resize", cols: 5, rows: 3 }, { type: "resize", cols: 2, rows: 2 }];
                    if (state.received <= controls.length) {
                        assert.deepEqual(control, controls[state.received - 1]);
                        socket.sendText(JSON.stringify(control));
                        state.received++;
                        if (state.received === 3) socket.sendBinary(new TextEncoder().encode("\x1b[HXYZ" + backgroundQuery));
                        return;
                    }
                    assert.deepEqual(control, { type: "exit" });
                    state.complete = true;
                    exitsAccepted++;
                    socket.close(1000);
                    finished.resolve();
                } else if (state.received < expectedInput.length) {
                    assert(typeof message !== "string", "Expected binary stdin");
                    assert.deepEqual([...message], expectedInput[state.received], "Wrong bytes at outbound frame " + state.received);
                    state.received++;
                } else {
                    assert.equal(typeof message, "string", "Expected text resize control");
                    assert.deepEqual(JSON.parse(message as string), {
                        type: "resize", cols: fixture.columns + 1, rows: fixture.rows + 1,
                    });
                    state.complete = true;
                    fixturesAccepted++;
                    socket.sendText(message as string);
                    socket.sendText(JSON.stringify({ type: "exit" }));
                }
            } catch (error) {
                finished.reject(error);
                socket.close(1002, "unexpected frame");
            }
        },
        close(socket) {
            if (!socket.data.complete) finished.reject(new Error("Client disconnected before its last expected frame"));
        },
    },
});

const socketURL = new URL("/apps/terminal?token=first%2Bbytes", server.url).href;
const client = Bun.spawn([command, socketURL], { stdout: "inherit", stderr: "inherit" });
const timeout = setTimeout(() => finished.reject(new Error("Timed out waiting for the first-bytes exchange")), 15_000);
try {
    // Both sides must finish: client exit alone does not prove its last write reached the peer.
    await Promise.all([finished.promise, client.exited.then(code => assert.equal(code, 0, "Swift client failed"))]);
    assert.equal(fixturesAccepted, 1);
    assert.equal(exitsAccepted, 1);
    console.log("First-bytes peer verified " + output.length + " output chunks, " + expectedInput.length
        + " ordered binary writes, fresh ready, resize, exit, minimum-width reattach, live palette replies, deduplicated resize and explicit close.");
} finally {
    clearTimeout(timeout);
    client.kill();
    await server.stop(true);
}
