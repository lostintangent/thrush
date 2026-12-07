// What the browser's session and a JavaScript server's host share as the two ends of the terminal protocol.

/**
 * Hands a protocol state its events in turn. Each runs once the state has taken the one before and every action it
 * decided on is performed, so an event that comes while an action is performed, as from an app that hears a status or
 * a host that closes a socket, waits its turn.
 */
export class EventQueue {
    readonly #events: (() => void)[] = [];
    /** Whether an event is running, so one pushed now waits. */
    handling = false;

    push(event: () => void) {
        this.#events.push(event);
        if (this.handling) return;
        this.handling = true;
        try {
            for (let next; (next = this.#events.shift());) next();
        } finally {
            this.handling = false;
        }
    }

    clear() {
        this.#events.length = 0;
    }
}

/** A control from the socket, or nothing for one that isn't JSON. Each end checks the fields it accepts. */
export function control(text: string): {
    type?: unknown;
    resumed?: unknown;
    history?: unknown;
    cols?: unknown;
    rows?: unknown;
} {
    try {
        return JSON.parse(text) ?? {};
    } catch {
        return {};
    }
}
