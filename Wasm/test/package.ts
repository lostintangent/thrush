import type { TerminalClient, TerminalView } from "thrush";
import { Terminal, TerminalServer, type TerminalServerOptions } from "thrush/core";

// Checks the installed package as Bun, Node and a Bun-compiled binary run it, and as TypeScript
// reads its declarations.

const text = (value: string) => new TextEncoder().encode(value);

function same(actual: Uint8Array | undefined, expected: Uint8Array | undefined, what: string) {
    // A byte array's string lists its bytes.
    if (String(actual) === String(expected)) return;
    throw new Error(`${what}: ${actual ? JSON.stringify(new TextDecoder().decode(actual)) : "undefined"}`);
}

function fails(action: () => unknown, kind: typeof Error, what: string) {
    try {
        action();
    } catch (error) {
        if (error instanceof Error && error.constructor === kind) return;
        throw error;
    }
    throw new Error(`${what} didn't throw a ${kind.name}`);
}

const terminal = new Terminal(80, 24);
same(terminal.write(text("\x1b[1;31mhello\r\nworld")), undefined, "Text gets no reply");
same(terminal.write(text("\x1b[6n")), text("\x1b[2;6R"), "A cursor position request");

// A replay redraws a terminal on a blank one of the same size, which then replays the same bytes.
const redraw = (source: Terminal, columns: number, rows: number) => {
    const client = new Terminal(columns, rows);
    same(client.write(source.replay()), undefined, "A replay gets no reply");
    same(client.replay(), source.replay(), `A replay at ${columns} by ${rows}`);
    return client;
};
redraw(terminal, 80, 24);
terminal.resize(3, 24);
redraw(terminal, 3, 24);

// A disposed terminal stays inert, even after another takes its place in the module.
terminal.dispose();
terminal.dispose();
const next = redraw(new Terminal(40, 10), 40, 10);
fails(() => terminal.write(text("x")), Error, "Writing to a disposed terminal");
fails(() => terminal.resize(80, 24), Error, "Resizing a disposed terminal");
fails(() => terminal.replay(), Error, "Replaying a disposed terminal");
redraw(next, 40, 10);

for (const [columns, rows] of [
    [0, 24],
    [80, 1.5],
    [2049, 24],
    [80, NaN],
]) {
    fails(() => new Terminal(columns, rows), RangeError, `A ${columns} by ${rows} terminal`);
    fails(() => next.resize(columns, rows), RangeError, `Resizing to ${columns} by ${rows}`);
}
for (const limit of [-1, 1.5, 10_001, NaN]) {
    fails(() => new Terminal(40, 10, limit), RangeError, `A terminal keeping ${limit} rows of history`);
}

// A terminal keeps the history its limit allows, and its replay redraws only that.
const limited = new Terminal(40, 10, 5);
limited.write(text(Array.from({ length: 30 }, (_, line) => `line ${line + 1}`).join("\r\n")));
const kept = new TextDecoder().decode(limited.replay());
if (!kept.includes("line 16") || kept.includes("line 15")) throw new Error(`A five-row history: ${kept}`);
fails(() => next.write("text" as unknown as Uint8Array), TypeError, "Writing a string");

// A server starts a shell for a socket, sends its output, and catches a socket that comes back up with a replay.
const decode = (data: string | Uint8Array | undefined) =>
    typeof data === "string" ? data : new TextDecoder().decode(data);
const ready = (resumed: boolean) => `{"type":"ready","resumed":${resumed},"history":1000}`;
const settle = (milliseconds = 0) => new Promise((resolve) => setTimeout(resolve, milliseconds));
const socket = () => ({
    sent: [] as (string | Uint8Array)[],
    closed: 0,
    reason: undefined as string | undefined,
    bufferedAmount: 0,
    send(data: string | Uint8Array) {
        this.sent.push(data);
    },
    close(code: number, reason?: string) {
        this.closed = code;
        this.reason = reason;
    },
});
const programs: {
    terminal: Parameters<TerminalServerOptions["pty"]>[0];
    written: string[];
    sizes: string[];
    closed: boolean;
}[] = [];
const options: TerminalServerOptions = {
    pty(terminal) {
        const size = `${terminal.columns}x${terminal.rows}`;
        const program = { terminal, written: [] as string[], sizes: [size], closed: false };
        programs.push(program);
        return {
            write: (bytes) => program.written.push(decode(bytes)),
            resize: (columns, rows) => program.sizes.push(`${columns}x${rows}`),
            close: async () => void (program.closed = true),
        };
    },
};
const server = new TerminalServer(options.pty);
const url = (id: string) => `/terminal?id=${id}&cols=40&rows=10`;
const check = (what: string, actual: unknown, expected: unknown) => {
    if (JSON.stringify(actual) !== JSON.stringify(expected)) throw new Error(`${what}: ${JSON.stringify(actual)}`);
};

const first = socket();
const attachment = server.attach(first, url("one"));
const [shell] = programs;
shell!.terminal.write(text("hi"));
// A socket may reuse its buffer once the call returns, as some do.
const typed = text("ls\r");
attachment.message(typed);
typed.fill(0);
await settle();
check(
    "A new shell",
    [shell!.sizes, first.sent.map(decode), shell!.written],
    [["40x10"], [ready(false), "hi"], ["ls\r"]],
);
// Output no socket hears gets the terminal's reply.
attachment.close();
shell!.terminal.write(text("\x1b[6n"));
await settle();
check("A detached shell's reply", shell!.written, ["ls\r", "\x1b[1;3R"]);
const second = socket();
const resumed = server.attach(second, url("one"));
// ws hands over a text message as bytes, here at an offset in a larger buffer, and says it isn't binary.
const pooled = text('..{"type":"resize","cols":50,"rows":12}..');
resumed.message(pooled.subarray(2, pooled.length - 2), false);
// The shell already has the attach's grid, so it takes this one at once.
await settle();
const [readied, replay, answer] = second.sent;
same(new Terminal(40, 10).write(replay as Uint8Array), undefined, "A replay gets no reply");
check(
    "A resumed shell",
    [readied, decode(replay).includes("hi"), answer, shell!.sizes, shell!.terminal.columns, shell!.terminal.rows],
    [ready(true), true, '{"type":"resize","cols":50,"rows":12}', ["40x10", "50x12"], 50, 12],
);
const third = socket();
server.attach(third, url("one")).message("{");
check(
    "A takeover and a malformed message",
    [second.closed, second.reason, third.closed],
    [4000, "Another client took the shell", 1002],
);
// A message that is neither text nor bytes, such as the fragments ws can hand over, is malformed.
const fragments = socket();
server.attach(fragments, url("one")).message([text("ls\r")]);
check("A message of fragments", fragments.closed, 1002);
// A socket with no ID gets a shell of its own, which ends when the socket closes.
const fourth = socket();
server.attach(fourth, "/terminal?cols=40&rows=10").close();
await settle();
const own = programs[1]!;
check(
    "A shell with no ID",
    [own.terminal.id === undefined, fourth.sent.map(decode), own.closed],
    [true, [ready(false)], true],
);
const empty = socket();
server.attach(empty, url(""));
check("A request with an empty ID", empty.closed, 1008);
const fifth = socket();
server.attach(fifth, url("one")).message('{"type":"exit"}');
await settle();
check("Ending a shell", [shell!.closed, fifth.closed], [true, 1000]);

// A socket that queues too much misses output, and catches up with a replay once it sends what it queued.
const slow = socket();
server.attach(slow, url("two"));
slow.bufferedAmount = 2 ** 21;
programs[2]!.terminal.write(text("x".repeat(2 ** 20)));
programs[2]!.terminal.write(text("missed"));
check("A socket that falls behind", slow.sent.length, 2);
slow.bufferedAmount = 0;
await settle(150);
check("A socket that catches up", [slow.sent[2], decode(slow.sent[3]).includes("missed")], [ready(true), true]);
programs[2]!.terminal.close();
check("A shell that exits", [slow.sent[4], slow.closed], ['{"type":"exit"}', 1000]);
// A socket that asks for no columns or rows gets the smallest grid, as the native server gives it, which the shell
// already has.
const least = socket();
server.attach(least, "/terminal?id=least&cols=0&rows=-5").message('{"type":"resize","cols":0,"rows":0}');
await settle();
check("The smallest grid", [programs[3]!.sizes, least.sent[1]], [["2x1"], '{"type":"resize","cols":2,"rows":1}']);
// The PTY takes a drag's first grid at once, and the newest once it rests and its program draws, even when the
// socket closes meanwhile.
const drag = server.attach(socket(), url("drag"));
for (const cols of [50, 60, 70]) drag.message(`{"type":"resize","cols":${cols},"rows":10}`);
drag.close();
await settle();
check("A drag's first grid", programs[4]!.sizes, ["40x10", "50x10"]);
programs[4]!.terminal.write(text("drawn"));
await settle(60);
check("A drag's last grid", programs[4]!.sizes, ["40x10", "50x10", "70x10"]);

const last = socket();
server.attach(last, url("three"));
await server.dispose();
check("Disposing the server", [last.closed, programs[5]!.closed], [1001, true]);

// A server with every shell it allows in use turns a new socket away, and the client that opened it keeps trying.
const full = new TerminalServer({ ...options, limit: 1 });
full.attach(socket(), url("one"));
const turnedAway = socket();
full.attach(turnedAway, url("two"));
check("A full server", [turnedAway.closed, turnedAway.reason, programs.length], [4001, "The server is full", 7]);
await full.dispose();
// A detached shell that writes nothing for the idle timeout ends, here at once.
const brief = new TerminalServer({ ...options, idleTimeout: 0 });
brief.attach(socket(), url("one")).close();
await settle(10);
check("A detached shell's idle timeout", programs[7]!.closed, true);
await brief.dispose();
// Each new shell starts the server's shell at the time, with TERM, COLORTERM and what sets zsh and bash up to report
// their folder and mark their commands, as fish does on its own. zsh reads its script from a folder only the user can
// reach.
const shells = new TerminalServer({ ...options, shell: "/bin/zsh" });
shells.attach(socket(), url("zsh"));
shells.shell = "/usr/local/bin/bash";
shells.attach(socket(), url("bash"));
shells.shell = "/opt/homebrew/bin/fish";
shells.attach(socket(), url("fish"));
await shells.dispose();
const [zsh, bash, fish] = programs.slice(8).map(({ terminal }) => terminal);
type Files = { readFileSync(path: string, encoding: "utf8"): string; statSync(path: string): { mode: number } };
const node = globalThis as unknown as { process: { getBuiltinModule(id: "node:fs"): Files } };
const files = node.process.getBuiltinModule("node:fs");
const zdotdir = zsh!.environment.ZDOTDIR ?? "";
check(
    "Each shell",
    [zsh!.shell, bash!.shell, fish!.shell, fish!.environment],
    ["/bin/zsh", "/usr/local/bin/bash", "/opt/homebrew/bin/fish", { TERM: "xterm-256color", COLORTERM: "truecolor" }],
);
check(
    "zsh's and bash's scripts",
    [
        /\/thrush-zsh-[0-9a-f]{16}$/.test(zdotdir),
        files.statSync(zdotdir).mode & 0o777,
        files.readFileSync(`${zdotdir}/.zshenv`, "utf8").startsWith("# zsh reads this"),
        bash!.environment.PROMPT_COMMAND?.startsWith("# bash runs this"),
        bash!.environment.PROMPT_COMMAND?.endsWith(")"),
        bash!.environment.PS0,
    ],
    [true, 0o700, true, true, true, String.raw`\e]133;C\a`],
);
console.log(`thrush works in ${navigator.userAgent}`);

/**
 * What a page does with thrush, whose module needs a page, so this only type-checks it. It shows a program the page
 * reaches over its own socket, which says the grid the program took in order with its output.
 */
export function show(Client: typeof TerminalClient, View: typeof TerminalView, element: HTMLElement): TerminalView {
    const client = new Client({
        pty: (terminal) => {
            const socket = new WebSocket(`/program?cols=${terminal.columns}&rows=${terminal.rows}`);
            socket.binaryType = "arraybuffer";
            socket.onmessage = ({ data }) => {
                if (typeof data !== "string") return terminal.write(new Uint8Array(data));
                const { columns, rows } = JSON.parse(data) as { columns: number; rows: number };
                terminal.resize(columns, rows);
            };
            socket.onclose = () => terminal.close();
            return {
                write: (bytes) => socket.send(bytes),
                resize: (columns, rows) => socket.send(JSON.stringify({ columns, rows })),
                close: () => socket.close(),
            };
        },
    });
    return new View({ element, autoFocus: true, client });
}
