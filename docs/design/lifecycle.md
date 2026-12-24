# Client lifecycle

A `TerminalClient` owns a terminal and its history. The app keeps it when a tab moves out of view and observes `status` to decide what to do once the client closes. The terminal view keeps the screen and history readable and copyable through interruptions and after exit.

## Staying attached

A view keeps its client attached from its first layout until SwiftUI removes it, hidden or not. A tab the app hides with `isActive: false`, a destination SwiftUI hides and a Mac window that's covered, minimized, hidden or closed all keep the WebSocket, including a closed window the app keeps to show again, as a SwiftUI `Window` scene does.

A hidden view keeps its terminal current and answers the program's queries, but draws nothing, takes no input and holds a new grid until it shows. On Mac it also keeps its size, so a window's live resize lays out and reflows only the terminals a person sees. The client's `hasUnseenOutput` says the program wrote meanwhile, so an app can mark the tab, and the app can clear it, as when a person mutes the tab, and the view shows the newest screen in the frame it shows. Once the program writes, a hidden view lets go of its copy of the terminal, so a shell streaming in a hidden tab doesn't keep old rows alive, unless the person's place, a selection or find is in the copy.

On iPhone the attachment survives an inactive foreground scene, such as Control Center, Notification Center, the app switcher and system alerts, and the WebSocket detaches when the scene enters the background.

Release a client the app won't show again, so nothing reads output nobody will see. How long the server keeps a detached shell is [the protocol's](../protocol.md#attach) to say.

A tab that moves to another window, dropped on its strip or torn off into a window of its own, keeps its WebSocket. The view that takes the client draws the newest screen the old view had, at its own grid, in the Core Animation transaction that shows it, so the move never shows a blank canvas or reconnects. Each view that attaches a client begins a lifetime, and only the newest view's attach and detach count, so it doesn't matter whether SwiftUI removes the old view or inserts the new one first. A Mac window counts as showing once AppKit reports it uncovered, a few frames after it shows, and never for one ordered in under another window. So until then a new window follows one rule: one frame for a key window whose layer shows nothing. The view draws its screen as the window shows, and nothing more until AppKit reports the window uncovered.

An app's own PTY stays open through all of it, the iPhone background included, and the client keeps reading it while the app can run. When the view returns, it shows the current screen and applies its measured size.

## Opening and reconnecting

A spinner at the terminal cursor is the only visual indication of opening or reconnecting. It is the font's size, centered on the cursor's cell. Before the first prompt it occupies the initial cursor cell. On a lost WebSocket it uses the last confirmed cursor position. Show the spinner after 200 ms. It is the cursor while the client loads, so its spokes take the cursor's color, the theme's or the program's, in active and inactive windows and on any cell, as the cursor does. It stays still with Reduce Motion and is labeled “Connecting” or “Reconnecting” for VoiceOver, and in the browser as a status for screen readers. Announce “Reconnecting” once when an interruption reaches that delay. Keep the grid, selection, keyboard focus and VoiceOver reading position in place.

A client on a server opens and releases a WebSocket for each attachment. While a view holds the client, an ordinary WebSocket failure retries after 250 ms, doubling to a maximum of 4 s. Ready resets the delay, and so does attaching again. A keystroke while the client waits tries again at once, and so does a browser page that comes back into view, which attaches it again. A server with every shell it allows open turns the socket away with 4001. The client reports `full` instead of disconnected while it keeps trying this way, and the view keeps its spinner.

While a shell opens and during an ordinary reconnect, hold committed text, paste and keys in order, and encode each only once it can be sent. Text an app types with `send` waits with them, typed as keys are and never as a paste, and a socket client holds it while no view shows it too. Holding starts as the view shows, before its client asks for a shell, so a key typed the moment a new terminal takes the keyboard arrives. IME preedit stays local. Send held input once the shell is ready, after the replay when the shell resumes, as [the protocol](../protocol.md#attach) orders it. The restored shell controls what appears as echo.

A client given a `command` types it, followed by Return, at the first prompt of the shell it starts, as a person would, so it lands in the shell's history and the shell stays when it ends. It waits for the shell's line editor, since a shell echoes what arrives before then on a stray line above the prompt. The line editor is ready once it turns on bracketed paste, as zsh and bash 5.1 do at every prompt, or once it has drawn a prompt the shell marked with OSC 133 A, whichever comes first. A shell that does neither gets the command after 2 s. Keys a person types before then wait, like keys typed while a shell opens, and follow the command and its Return, while the terminal's replies go out as they come. A drop before then comes back to the same shell, which still waits for it. The client never types its command into a shell it resumes without having started it, or into a replacement shell.

Recovery holds at most 256 typed inputs and 64 KiB of UTF-8, charging character keys their source bytes and other keys one byte. An input that exceeds either limit is rejected as a whole. Pointer events refer to the old grid and are dropped during recovery. Displacement, background detach, explicit close or a replacement shell discards held input. A write with uncertain delivery is never sent again.

## Another window takes the shell

When another WebSocket attachment takes ownership, keep the last screen and stop automatic retries. Discard callbacks from the displaced socket. A deliberate tap in the terminal requests ownership without sending terminal bytes. A click does once the double-click interval passes, so a double click only selects a word. The program hears no pointer until the shell is back. A keystroke also requests ownership, starts a new queue for that attempt and is held until the same shell resumes. Further input follows it in order. Scrolling, selection, copying, focus changes and foreground return leave the other window in control.

## The server starts a replacement shell

A fresh ready on reattach means the server no longer has the old shell. It ended or timed out while no client showed it, the server restarted or made room for another, or it was the shell of a client with no ID, which ended with its socket. Move its normal screen into history after the rows already there, and leave the alternate screen behind. Start the replacement at row one with fresh modes, title, working directory and progress. Discard held input intended for the old shell. The same client immediately accepts input and stays connected. Announce “New shell” once.

## The client closes

Apply the last output before reporting the close. When the shell exits or the app closes the client, its `status` becomes closed and the view stays available for reading. The app owns any dismissal or action to start another shell. Starting one requires a new `TerminalClient`. The view announces “Shell closed” once when the client closes. Reopening a closed tab leaves VoiceOver’s reading position alone.

`close()` ends the shell from any status, including one another window took, never throws, and leaves `status` closed once it returns. It returns once the server has ended the shell and closed the socket, or the app’s PTY has closed, so an app that quits right after leaves no shell behind. When the server or PTY doesn’t answer, it returns after 3 seconds, so an app never waits on the network to dismiss a terminal. The request keeps trying after that.

Closing with no live socket stops retrying, attaches as usual and sends the exit control once the socket opens. A client with no ID has no shell left once its socket closes, so closing it then ends at once without attaching. A client another client took asks for the shell back to end it, which is the protocol's ordinary takeover, so the other client shows the takeover it would show for any other. If the server can’t be reached, a server with an idle timeout releases the remote PTY in time.

## In-band replay

When a WebSocket reader falls behind, the server can send `ready(resumed: true)` on the same socket. Keep accepting input and displaying the current screen until the client applies the next binary message as a replay. Input sent while waiting uses the current input modes. Apply the replay to a clean terminal at the negotiated size, then apply the latest requested size. Replace the drawing cache and the screen together and present the restored screen in one frame. The cursor spinner stays off during an in-band replay.

- At the latest, follow the restored cursor. In history, preserve the top logical line and its offset through soft wraps. Match text and neighboring lines across the reset, since row numbers can change. If the line has expired, use its nearest identifiable surviving neighbor, falling back to the oldest retained line.
- Keep an active selection and its handles only when both endpoints and the intervening text identify the same logical range. Reposition the handles for the new cell geometry. If the range is absent or ambiguous, clear the selection and its edit menu. Copy always reads the displayed generation.
- Keep the native marked string, its internal selection and the same input responder. Move the composition to the restored cursor when the frame swaps. Replay sends no composition bytes. The person’s eventual commit goes to the still-active shell exactly once.
