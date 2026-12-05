# Session lifecycle

A `TerminalSession` owns a terminal and its history. The app keeps it when a tab moves out of view and observes `status` to decide what to do once the session closes. The terminal view keeps the screen and history readable and copyable through interruptions and after exit.

## Staying attached

On Mac the WebSocket keeps its attachment while the view belongs to an open window, including a covered, minimized or hidden one. A window that closes counts as gone even when the app keeps it to show again, as a SwiftUI `Window` scene does. Closing detaches the WebSocket, and showing the window again attaches it, whether or not it takes the keyboard. Drawing stops while nothing is visible and the session keeps parsing. Mac app activation and window occlusion never detach. On iPhone the attachment survives an inactive foreground scene, such as Control Center, Notification Center, the app switcher and system alerts. The WebSocket detaches when the app hides the view with `isActive: false`, SwiftUI removes or hides its destination, or the iPhone scene enters the background. The server keeps a detached shell until it has written nothing for the server's idle timeout. A session with no ID has nothing to come back to, so the server ends its shell when it detaches, and attaching again starts a new one.

An app-supplied transport keeps reading the same shell while the view is hidden and the app can run. The session keeps applying output and answering terminal queries. When the view returns, it shows the current screen and applies its measured size. The same transport stays open throughout.

## Opening and reconnecting

A spinner at the terminal cursor is the only visual indication of opening or reconnecting. It is the font's size, centered on the cursor's cell. Before the first prompt it occupies the initial cursor cell. On a lost WebSocket it uses the last confirmed cursor position. Show the spinner after 200 ms. It is the cursor while the session loads, so its spokes take the cursor's color, the theme's or the program's, in active and inactive windows and on any cell, as the cursor does. It stays still with Reduce Motion and is labeled “Connecting” or “Reconnecting” for VoiceOver, and in the browser as a status for screen readers. Announce “Reconnecting” once when an interruption reaches that delay. Keep the grid, selection, keyboard focus and VoiceOver reading position in place.

The WebSocket transport opens and releases a socket for each attachment. While the view is active, an ordinary WebSocket failure retries after 250 ms, doubling to a maximum of 4 s. Ready resets the delay, and so does showing the view again. A keystroke while the session waits tries again at once. A server with every shell it allows open turns the socket away with 4001. The session reports `full` instead of disconnected while it keeps trying this way, and the view keeps its spinner.

While a shell opens and during an ordinary reconnect, hold committed text, paste and keys in order, and encode each only once it can be sent. IME preedit stays local. After a fresh ready, send held input once. After `ready(resumed: true)`, wait for the binary replay to restore the shell’s input modes, then send held input once. The restored shell controls what appears as echo.

Recovery holds at most 256 typed inputs and 64 KiB of UTF-8, charging character keys their source bytes and other keys one byte. An input that exceeds either limit is rejected as a whole. Pointer events refer to the old grid and are dropped during recovery. Displacement, background detach, explicit close or a replacement shell discards held input. A write with uncertain delivery is never sent again.

## Another window takes the shell

When another WebSocket attachment takes ownership, keep the last screen and stop automatic retries. Discard callbacks from the displaced socket. A deliberate tap in the terminal requests ownership without sending terminal bytes. A click does once the double-click interval passes, so a double click only selects a word. The program hears no pointer until the shell is back. A keystroke also requests ownership, starts a new queue for that attempt and is held until the same shell resumes. Further input follows it in order. Scrolling, selection, copying, focus changes and foreground return leave the other window in control.

## The server starts a replacement shell

A fresh ready on reattach means the old shell expired, or ended with the socket of a session with no ID. Move its normal screen into history after the rows already there, and leave the alternate screen behind. Start the replacement at row one with fresh modes, title, working directory and progress. Discard held input intended for the old shell. The same session immediately accepts input and stays connected. Announce “New shell” once.

## The session closes

Apply the last output before reporting the close. When the shell exits or the app closes the session, its `status` becomes closed and the view stays available for reading. The app owns any dismissal or action to start another shell. Starting one requires a new `TerminalSession`. `close()` ends the shell from any status, including one another window took, never throws, and leaves `status` closed once it returns. It returns once the shell has been told, or after 3 seconds when the server or transport doesn’t answer, so an app never waits on the network to dismiss a terminal. The request keeps trying after that. Closing with no live socket stops retrying, attaches as usual and sends the exit control once the socket opens. A session with no ID has no shell left once its socket closes, so closing it then ends at once without attaching. A session another client took asks for the shell back to end it, which is the protocol's ordinary takeover, so the other client shows the takeover it would show for any other. If the server can’t be reached, the server’s idle timeout then releases the remote PTY. The view announces “Shell closed” once when the session closes. Reopening a closed tab leaves VoiceOver’s reading position alone.

## In-band replay

When a WebSocket reader falls behind, the server can send `ready(resumed: true)` on the same socket. Keep accepting input and displaying the current screen until the session applies the next binary message as a replay. Input sent while waiting uses the current input modes. Apply the replay to a clean terminal at the negotiated size, then apply the latest requested size. Replace the drawing cache and the screen together and present the restored screen in one frame. The cursor spinner stays off during an in-band replay.

- At the latest, follow the restored cursor. In history, preserve the top logical line and its offset through soft wraps. Match text and neighboring lines across the reset, since row numbers can change. If the line has expired, use its nearest identifiable surviving neighbor, falling back to the oldest retained line.
- Keep an active selection and its handles only when both endpoints and the intervening text identify the same logical range. Reposition the handles for the new cell geometry. If the range is absent or ambiguous, clear the selection and its edit menu. Copy always reads the displayed generation.
- Keep the native marked string, its internal selection and the same input responder. Move the composition to the restored cursor when the frame swaps. Replay sends no composition bytes. The user’s eventual commit goes to the still-active shell exactly once.

## Check on Mac and iPhone

Open a shell, interrupt a WebSocket while typing and check the spinner at the cursor. Verify that the grid holds its size and a resumed Vim receives the held key in its restored mode. Displace the shell from another window and confirm that reading or foregrounding either view leaves ownership alone. Reclaim once by tapping and once by typing. The tap sends no terminal bytes and the triggering key reaches the same shell exactly once.

Let a detached shell reach its idle timeout with input held. Verify that the replacement prompt starts at row one, the previous shell's normal screen is readable in history and the replacement receives only new input. On natural exit, copy the final line and check that the app can dismiss the tab or present a new session in the same view. A new session starts with a fresh screen and history. With VoiceOver enabled, the reading position stays on terminal content throughout.
