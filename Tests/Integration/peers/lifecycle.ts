// Serves the integration client ten attachments through fresh shells, detach and return, takeover, reclaim,
// orphan expiry, in-band replay, recovery, explicit close and exit.
import assert from "node:assert/strict";
import type { ServerWebSocket } from "bun";

if (process.argv.length !== 3) {
    throw new Error("Usage: bun Tests/Integration/peers/lifecycle.ts PATH_TO_CLIENT");
}

type Control = { type: "resize"; cols: number; rows: number } | { type: "exit" };
type Exchange = { input: string | Control; output?: string[] };
type Attachment = {
    name: string;
    resumed: boolean;
    output: string[];
    exchanges: Exchange[];
    end: "detach" | "takeover" | "requested exit" | "exit" | "lost";
};

// While detached the shell clears its normal screen, prints four lines on a three-row grid,
// enters 1049 alternate screen, homes, and prints "alt". Its application cursor mode is set.
// The serializer restores that mode after both buffers. Each later replay includes prior echoes.
function replay(altLine: string) {
    return "history\r\none\r\ntwo\r\nshell$\x1b[?1049h\x1b[H" + altLine + "\x1b[?1h";
}

const attachments: Attachment[] = [
    {
        name: "fresh", resumed: false, output: ["old-only\r\nold", "\x1b[?1h"],
        exchanges: [{ input: { type: "resize", cols: 18, rows: 3 }, output: ["."] }], end: "detach",
    },
    {
        name: "foreground", resumed: true, output: [replay("alt"), "!"],
        exchanges: [{ input: "\x1bOA", output: ["A"] }], end: "takeover",
    },
    {
        name: "second owner", resumed: true, output: [replay("alt!A"), "!"],
        exchanges: [{ input: "\x1bOA", output: ["B"] }], end: "takeover",
    },
    {
        name: "reclaimed", resumed: true, output: [replay("alt!A!B")],
        exchanges: [
            { input: { type: "resize", cols: 17, rows: 3 } },
            { input: "r", output: ["R", "\x1b[?1049l"] },
        ],
        end: "detach",
    },
    {
        name: "after expiry", resumed: false, output: ["new$ "],
        exchanges: [
            { input: "\x1b[A", output: ["N"] },
            { input: { type: "exit" } },
        ], end: "requested exit",
    },
    {
        name: "after explicit close", resumed: false, output: ["last ", "bytes"], exchanges: [], end: "exit",
    },
    {
        name: "before outage", resumed: false, output: [],
        exchanges: [{ input: "once", output: ["seen"] }], end: "lost",
    },
    {
        name: "automatic resume", resumed: true, output: ["\x1b]2;Original shell\x07\x1b[?1h\x1b[?2004h\x1b[?1049h\x1b[H"],
        exchanges: [
            { input: "\x1bOA" },
            { input: "\x1b[200~a\rb\x1b[201~" },
            { input: "\x1bOD", output: ["ok"] },
        ], end: "exit",
    },
    {
        name: "user restart", resumed: false, output: [],
        exchanges: [{ input: "pause" }], end: "lost",
    },
    {
        name: "visible again", resumed: true, output: ["$ "],
        exchanges: [{ input: "back" }], end: "exit",
    },
];

type State = { script: Attachment; received: number; acceptsInput: boolean };
type Socket = ServerWebSocket<State>;
type Shell = { owner?: Socket; orphanedAt?: number };
const encoder = new TextEncoder();
const id = "thrush lifecycle";
const orphanLifetime = 30_000;
let now = 0;
let shell: Shell | undefined;
let attachmentCount = 0;
let takeovers = 0;
let freshShells = 0;
const detached = Promise.withResolvers<void>();
const foreground = Promise.withResolvers<void>();
const leftAfterReclaim = Promise.withResolvers<void>();
const explicitlyClosed = Promise.withResolvers<void>();
const allowFreshReady = Promise.withResolvers<void>();
const originalLifecycleEnded = Promise.withResolvers<void>();
const interruptedSocketClosed = Promise.withResolvers<void>();
const finished = Promise.withResolvers<void>();
const checkpoints = new Set<string>();
const closedSockets = new Set<string>();

function advanceClock(milliseconds: number) {
    now += milliseconds;
    if (shell?.orphanedAt !== undefined && now - shell.orphanedAt >= orphanLifetime) shell = undefined;
}

// Test-driver barriers use HTTP so synchronization adds no terminal frames. The first socket's
// FIN and its successor's handshake may arrive in either order, including while a read is pending.
async function checkpoint(path: string) {
    assert(!checkpoints.has(path), "Repeated checkpoint " + path);
    checkpoints.add(path);
    switch (path) {
    case "/checkpoint/detached":
        await detached.promise;
        advanceClock(1_000);
        assert(shell && !shell.owner, "Brief detach should retain the shell");
        foreground.resolve();
        break;
    case "/checkpoint/owner-b":
        assert.equal(shell?.owner?.data.script.name, "second owner");
        assert.equal(shell.owner.data.received, 1, "Second owner must still receive its input echo");
        break;
    case "/checkpoint/replay": {
        const socket = shell?.owner;
        assert.equal(socket?.data.script.name, "reclaimed");
        output(socket, socket.data.script.output);
        socket.data.acceptsInput = true;
        break;
    }
    case "/checkpoint/expire":
        await leftAfterReclaim.promise;
        advanceClock(orphanLifetime - 1);
        assert(shell && !shell.owner, "Orphan should still exist before its deadline");
        advanceClock(1);
        assert.equal(shell, undefined, "Orphan should expire at its deadline");
        break;
    case "/checkpoint/ready":
        assert(checkpoints.has("/checkpoint/expire"), "Expiry must precede the fresh handshake");
        allowFreshReady.resolve();
        break;
    case "/checkpoint/replacement-replay": {
        const socket = shell?.owner;
        assert.equal(socket?.data.script.name, "after expiry");
        assert.equal(socket.data.received, 1, "Only the fresh Up may reach the replacement");
        assert(socket.sendText(JSON.stringify({ type: "ready", resumed: true })) > 0);
        output(socket, ["new$ N"]);
        break;
    }
    case "/checkpoint/closed":
        await explicitlyClosed.promise;
        assert.equal(shell, undefined, "Explicit close must release the shell");
        break;
    case "/checkpoint/interrupted":
        await interruptedSocketClosed.promise;
        break;
    default:
        assert.fail("Unknown checkpoint " + path);
    }
}

function output(socket: Socket, frames: string[]) {
    for (const text of frames) assert(socket.sendBinary(encoder.encode(text)) > 0, "Failed to send binary output");
}

function shellExited(socket: Socket) {
    shell = undefined;
    assert(socket.sendText(JSON.stringify({ type: "exit" })) > 0);
}

function ready(socket: Socket) {
    const { script } = socket.data;
    assert.equal(shell?.owner, socket);
    assert(socket.sendText(JSON.stringify({ type: "ready", resumed: script.resumed })) > 0);
    if (script.name === "reclaimed") return; // The host resizes while awaiting this replay.
    output(socket, script.output);
    socket.data.acceptsInput = true;
    if (script.end === "exit" && script.exchanges.length === 0) shellExited(socket);
}

const server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request, server) {
        try {
            const { pathname, searchParams } = new URL(request.url);
            assert.equal(request.method, "GET");
            if (pathname.startsWith("/checkpoint/")) {
                await checkpoint(pathname);
                return new Response(null, { status: 204 });
            }
            assert.equal(pathname, "/socket");
            assert.deepEqual([...searchParams.keys()].sort(), ["cols", "id", "rows", "service"]);
            assert.equal(searchParams.get("service"), "terminal");
            assert.equal(searchParams.get("id"), id);
            assert.equal(searchParams.get("cols"), "16");
            assert.equal(searchParams.get("rows"), "3");
            const script = attachments[attachmentCount++];
            assert(script, "Unexpected additional attachment");
            if (script.name === "foreground") await foreground.promise;
            if (script.name === "reclaimed") assert(checkpoints.has("/checkpoint/owner-b"), "Displaced owner reconnected before user input");
            if (script.name === "after explicit close") assert(checkpoints.has("/checkpoint/closed"));
            if (script.name === "before outage") await originalLifecycleEnded.promise;
            if (script.name === "automatic resume") await interruptedSocketClosed.promise;
            assert(server.upgrade(request, { data: { script, received: 0, acceptsInput: false } }), "Expected a WebSocket upgrade");
        } catch (error) {
            finished.reject(error);
            return new Response("Unexpected lifecycle request", { status: 400 });
        }
    },
    websocket: {
        data: {} as State,
        open(socket) {
            try {
                const { script } = socket.data;
                assert.equal(shell !== undefined, script.resumed, script.name + " shell lifetime");
                if (!shell) freshShells++;
                const displaced = shell?.owner;
                shell = { owner: socket };
                if (displaced) {
                    assert.equal(displaced.data.script.end, "takeover");
                    assert.equal(displaced.data.received, displaced.data.script.exchanges.length);
                    takeovers++;
                    displaced.close(4000, "replaced");
                }
                if (script.name === "after expiry") {
                    void allowFreshReady.promise.then(() => ready(socket)).catch(finished.reject);
                } else {
                    ready(socket);
                }
            } catch (error) {
                finished.reject(error);
            }
        },
        message(socket, message) {
            try {
                const state = socket.data;
                assert.equal(shell?.owner, socket, "Received a write from a displaced socket");
                assert(state.acceptsInput, "Received a write before ready and replay");
                const exchange = state.script.exchanges[state.received++];
                assert(exchange, "Unexpected frame on " + state.script.name);
                if (typeof exchange.input === "string") {
                    assert(typeof message !== "string", "Expected binary stdin");
                    assert.deepEqual([...message], [...encoder.encode(exchange.input)], state.script.name + " stdin");
                } else {
                    assert(typeof message === "string", "Expected a JSON control");
                    assert.deepEqual(JSON.parse(message), exchange.input);
                }
                // A peer that keeps no terminal answers a resize with the grid the client asked for.
                if (typeof exchange.input !== "string" && exchange.input.type === "resize") {
                    assert(socket.sendText(JSON.stringify(exchange.input)) > 0, "Failed to answer the resize");
                }
                if (exchange.output) output(socket, exchange.output);
                if (typeof exchange.input !== "string" && exchange.input.type === "exit") {
                    shell = undefined;
                    socket.close(1000);
                    explicitlyClosed.resolve();
                }
                if (state.received === state.script.exchanges.length) {
                    if (state.script.end === "exit") shellExited(socket);
                    if (state.script.name === "user restart") {
                        shell = { orphanedAt: now };
                        socket.close(1011, "connection lost");
                    }
                }
            } catch (error) {
                finished.reject(error);
            }
        },
        close(socket) {
            try {
                const { script, received } = socket.data;
                assert.equal(received, script.exchanges.length, script.name + " disconnected before its last expected frame");
                closedSockets.add(script.name);
                if (script.name === "before outage") {
                    assert.equal(shell?.owner, socket);
                    shell = { orphanedAt: now };
                    interruptedSocketClosed.resolve();
                } else if (shell?.owner === socket) {
                    assert.equal(script.end, "detach", script.name + " unexpectedly lost ownership");
                    shell = { orphanedAt: now };
                    if (script.name === "fresh") {
                        detached.resolve();
                    } else {
                        assert.equal(script.name, "reclaimed");
                        leftAfterReclaim.resolve();
                    }
                }
                if (script.name === "after explicit close") originalLifecycleEnded.resolve();
                if (closedSockets.size === attachments.length) finished.resolve();
            } catch (error) {
                finished.reject(error);
            }
        },
    },
});

const client = Bun.spawn([process.argv[2], "--lifecycle", server.url.origin], { stdout: "inherit", stderr: "inherit" });
const deadline = Promise.withResolvers<never>();
const timeout = setTimeout(() => deadline.reject(new Error("Timed out at attachment " + attachmentCount)), 15_000);
try {
    await Promise.race([
        Promise.all([finished.promise, client.exited.then(code => assert.equal(code, 0, "Swift client failed"))]),
        deadline.promise,
    ]);
    assert.equal(attachmentCount, attachments.length);
    assert.equal(freshShells, 5);
    assert.equal(takeovers, 2);
    assert.equal(checkpoints.size, 8);
    console.log("Lifecycle peer verified ten attachments, two takeovers, ordered writes and resizes, in-band replay, automatic recovery, buffered input, in-place shell replacement after expiry, explicit close and natural exit.");
} finally {
    clearTimeout(timeout);
    client.kill();
    await server.stop(true);
}
