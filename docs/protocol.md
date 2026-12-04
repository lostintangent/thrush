# Terminal protocol

A shell occupies a pseudoterminal on the server. The WebSocket transport carries bytes between the session and the shell. The app chooses the server, configures WebSocket authentication and gives each session a stable ID. Every control below is a complete UTF-8 JSON text message. Each binary message carries raw terminal bytes.

## Attach

Open a WebSocket at the URL the app gives, with `id=ID&cols=C&rows=R` added to its query. The path and anything already in the query are the app's, so a server takes the socket wherever it routes it and reads its own parameters, such as a token. The bundled server takes it at any path. Percent-encode every character of the ID except letters, digits, `-`, `.`, `_` and `~`, so a server reads it the same way whether it decodes `+` as a plus or as a space. The size is in character cells. In a hosted service, scope IDs to the authenticated user. A UUID works well for a new session.

`TerminalSession(url:id:urlSession:)` on Mac and iPhone and `new TerminalSession({ url, id })` in a browser open this socket from the app's URL. An http or https URL is reached over ws or wss, a URL with no path opens `/`, and the URL's own query comes before the attach query.

| Sender | Message | Receiver action |
| --- | --- | --- |
| Server | `{"type":"ready","resumed":false}` | The server started a fresh shell. On a first attachment, start with a blank terminal at the requested size. On reattach, keep the previous shell's normal screen in history, discard held input and adopt the new shell. |
| Server | `{"type":"ready","resumed":true}` | The **next binary message** is the replay. Apply it to a fresh terminal at the negotiated size, then apply subsequent output. An empty screen still gets a replay message. |
| Server | Binary | Feed bytes to the terminal. A UTF-8 character or VT sequence can span messages. |
| Client | Binary | Write to the PTY in order. This includes typed input, paste and replies to terminal queries. |
| Client | `{"type":"resize","cols":80,"rows":24}` | Resize the PTY and its retained terminal to the same grid so the program can redraw, then answer. |
| Server | `{"type":"resize","cols":80,"rows":24}` | The answer. Resize the terminal to the grid, between the output before it and the output after it. |
| Client | `{"type":"exit"}` | End the shell and its PTY, then close the socket (1000) without sending `exit`. A later attachment with this ID gets a fresh shell. |
| Server | `{"type":"exit"}` | The shell ended on its own. Keep the final screen, mark the session closed, then accept the normal WebSocket close (1000). Send all final binary bytes before exit. |

If the WebSocket closes without an `exit` message, its attachment to the shell ends. The server retains the live shell for an orphan window of its choosing. The bundled server ends it once a whole 30-second window passes with no output, so a shell that keeps writing, such as a running build, outlives a short absence. A client shouldn't depend on the length. Reattaching with the same ID inside that window cancels expiry and returns a resumed ready and replay. If the shell has exited or the deadline has passed, the server starts a new one and returns fresh ready. A concurrent attachment with the same ID takes ownership and closes the previous socket with code 4000. The displaced client stops retrying. A deliberate tap or keystroke in its terminal requests another attachment. Merely showing or focusing the terminal view leaves the other client in control. Only the owning socket can write to, resize or end the shell.

A server that has every shell it allows open, each with a socket, closes a new socket with code 4001. The client keeps trying with its usual backoff, tells its app the server is full, and connects once a shell lets go. Both closes carry a reason a person can read in a browser's developer tools, "Another client took the shell" for 4000 and "The server is full" for 4001. A client acts on the code alone.

To end a shell without starting one, as when an app closes a session that has no socket, add `exit=1` to the query. A server that has the shell ends it, and a socket attached to it gets `exit` and closes with 1000. Either way the server closes the asking socket with 1000 and never starts a shell for it. A server that predates `exit=1` attaches as usual, so the client also sends the exit control once the socket opens.

On a resumed attachment, wait for the binary replay before sending a resize held during the handshake. Send held keystrokes once, using the input modes restored by the replay. This includes the first keystroke used to reclaim a displaced shell. A tap to reclaim sends no terminal input. If the replay leaves mode 2031 set, send the current dark or light appearance report once, since another client may have reported a different one while this one was away.

A fresh ready on reattach starts a different shell on the same session. Keep the previous shell’s normal screen in history, discard its alternate screen and any held input, and reset the modes and title. The new shell starts at row one and accepts input immediately. The session stays connected. A later replay describes the current shell and keeps the history that previous shells left.

## Resize

Output already in flight when a client resizes was written for the old grid. To keep the live screen matching a replay, both sides resize their terminals at the same point in the stream. A server answers every resize with the grid its terminal took, which differs from the request when a server clamps it. It places the answer among its binary messages where its retained terminal took that grid. The client keeps applying output at the old grid until the answer arrives, then resizes its terminal to the answer's grid, so a server that doesn't answer leaves the client at the old grid. Answers keep their place while a slow reader misses live output, so a replay is at the grid of the last answer before it. A replay after each resize would also converge, but it costs up to 64 MiB a step, loses the resize effects below and visibly corrects the screen. The bundled server clamps a grid rather than refusing it.

## Replay

A replay is one binary WebSocket message containing VT output. It describes both buffers, retained history, soft wraps, cells and their styles, window title, the colors the program set, cursor and input modes. The server tracks output even while the shell has no attachment. If a socket or PTY read ended partway through a UTF-8 character or control, the replay ends with the corresponding unfinished prefix, including the payload so far of an unfinished title or color command. The next live bytes complete it once. A client’s local theme supplies every color the program hasn't set. The replay restores the theme's colors before setting the program's, because a client that resets with RIS keeps the colors it had. A replay carries no OSC 52 copy, so reconnecting never replaces what a person has copied since. A copy the program makes while the client is away or behind doesn't reach the pasteboard.

The modes a replay restores are insert (IRM), new line (LNM), the application keypad, the cursor style, private modes 1, 7, 12, 25, 1000, 1002, 1003, 1004, 1006, 2004, 2026 and 2031, and each screen's keyboard flags. Each changes what the client sends or shows, so a replay that drops one changes what the program hears. Restoring mode 1004 makes the client's terminal report its focus, and the client sends that reply, so the program learns whether the resumed client has focus. Mode 2031 needs care, because emulators that don't know it, such as @xterm/headless, leave it out of what they serialize. A server built on one must follow `CSI ? 2031 h` and `l` in the shell's output itself, clearing it on RIS and keeping it through DECSTR, and add `CSI ? 2031 h` to the replay. Otherwise a program like Neovim stops hearing dark and light changes after the first reconnect. Keyboard flags need the same care. Such a server must follow `CSI > u`, `CSI < u` and `CSI = u` for each screen, empty both stacks on RIS and DECSTR, and replay each screen's pushes with `CSI > u` while that screen is active. Otherwise Shift-Enter in Claude Code or Codex sends a plain Enter after the first reconnect.

A resize can leave the cursor where printing couldn't have, such as on the second half of a wide glyph, after a blank or after a character in another style or character set. A replay can continue a run of text only by printing the character before the cursor again, so Thrush ends the run at such a resize. A combining mark or `REP` that follows then starts fresh in both the live and the resumed terminal. A terminal that keeps the run through the resize joins the mark to the character it printed last, which is beyond a replay.

A link without an id is a new link each time a program opens it. A replay draws text row by row and opens a link again wherever other text, an erased cell or the other screen comes between its text. So it gives each link without an id one of its own, `thrush-replay-` and the link's number, and text that one opening spread out comes back as one link.

Thrush keeps the open link through DECRC. Some clients keep it only if a link, an underline style or an underline color was set when the cursor was saved, so a replay saves the cursor with the program's link open. Such a client takes the link from the pen at the restore, not from the save, so a link the program closes in between stays closed. A saved plain underline is saved without the link, since such a client would redraw it in the underline style set last.

A slow reader can miss individual live writes. The bundled server stops sending live output once **1 MiB of live output** is outstanding. The server continues parsing PTY output. Once the outstanding writes drain, it sends a resumed ready and one replay on the **same socket**, even if the program has gone quiet. If the reader has fallen behind when the shell exits, the server sends the final replay before the exit control. The terminal view keeps its previous screen on display until the replay arrives. A replay recovers the current screen and up to 1,000 history rows. Anyone needing a log of every output byte must record the PTY stream at the server.

## Run a server

From a Thrush checkout on macOS, run the following command. It uses the Swift toolchain and system frameworks, binds to `127.0.0.1:9138` and prints its URL.

```sh
swift run ThrushServer
```

The default shell is `/bin/zsh`. It starts in a new working directory with a private home, temporary directory and a system `PATH`. Stop the server with Control-C to release its shells and remove its temporary workspace. To keep the workspace for inspection, supply a new or empty directory. Port zero asks the OS to choose a free port, and `--limit` sets how many shells the server keeps, 16 by default.

```sh
swift run ThrushServer --port 0 --shell /bin/bash --data-dir ./shell-run --limit 4
```

The bundled server clamps grids to 2–2,048 columns and 1–2,048 rows and accepts IDs up to 128 UTF-8 bytes. It keeps up to 16 shells unless `--limit` says otherwise. A new ID at that limit ends the detached shell that has gone longest without a socket or output, or closes the new socket with 4001 when every shell has one. Each incoming input message is bounded to 1 MiB. A serialized replay can be up to 64 MiB. Thrush raises each socket's `maximumMessageSize` to that limit unless the app's task already allows more. A replay exceeding the transfer limit ends the attachment with WebSocket code 1009.

A JavaScript server can serve the protocol with `TerminalHost` from the `thrush` package. It runs the bundled server's state machine with the same defaults, a 30-second window and 16 shells, closes sockets with the same codes and reasons, clamps grids the same way and ends a replay over 64 MiB with 1009. It closes a request without an ID or a grid with 1008, and the app's WebSocket server bounds IDs and message sizes. [Keep terminals on a JavaScript server](../README.md#keep-terminals-on-a-javascript-server)

See [running the sample app](../README.md#try-the-sample-app), [the real shell tests](testing.md#real-shells) and [the live workflows](testing.md#live-workflows).
