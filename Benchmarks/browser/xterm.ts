// The page that shows xterm.js with its WebGL and Unicode 11 addons, as Toy Box's web client loads them, at 200 × 60
// in Menlo.

import { Unicode11Addon } from "@xterm/addon-unicode11";
import { WebglAddon } from "@xterm/addon-webgl";
import { Terminal } from "@xterm/xterm";
import { start } from "./page.ts";

start((echo) => {
    const terminal = new Terminal({
        cols: 200,
        rows: 60,
        fontFamily: "Menlo",
        fontSize: 13,
        scrollback: 1000,
        allowProposedApi: true,
    });
    terminal.loadAddon(new Unicode11Addon());
    terminal.unicode.activeVersion = "11";
    terminal.open(document.getElementById("terminal")!);
    terminal.loadAddon(new WebglAddon());
    const encoder = new TextEncoder();
    terminal.onData((data) => echo(encoder.encode(data)));
    return {
        write: (bytes, parsed) => terminal.write(bytes, parsed),
        reset: () => terminal.reset(),
        focus: () => terminal.focus(),
    };
});
