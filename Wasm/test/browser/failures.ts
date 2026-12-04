// What a group of view or session checks finds. Each failed expectation names its check. An error that stops the rest
// names the last check that ran and where in the check files it came from, and what the pages logged as errors, such
// as WebKit's "WebGL: context lost.", explains a failure the checks can't see. The pages serve a strict Content
// Security Policy, and anything it refuses fails the group, since the view must need nothing it refuses.

import type { Page } from "playwright-core";

/** How long a group of checks may run. An evaluate that never settles would otherwise hold the job to its limit. */
const minutes = 3;

/** The checks that failed in a group, and the errors its pages logged. */
export class Findings {
    readonly failures: string[] = [];
    readonly logged: string[] = [];
    #last = "none";
    #pages: Page[] = [];
    #expired = false;
    // Past the deadline the group's pages close, which fails whatever a check is waiting on in one of them.
    #deadline = setTimeout(
        () => {
            this.#expired = true;
            for (const page of this.#pages) void page.close();
        },
        minutes * 60 * 1000,
    );

    /** Fails the check `what` unless `actual` and `expected` are the same as JSON. */
    expect(what: string, actual: unknown, expected: unknown) {
        this.#last = what;
        const [found, wanted] = [JSON.stringify(actual), JSON.stringify(expected)];
        if (found !== wanted) this.failures.push(`${what}: ${found}, not ${wanted}`);
    }

    /** Keeps the errors `page` logs and throws, fails what its policy refuses, and closes it at the deadline. */
    listen(page: Page) {
        this.#pages.push(page);
        page.on("console", (message) => {
            if (message.type() !== "error") return;
            this.logged.push(message.text());
            if (message.text().startsWith("The page's policy refused")) this.failures.push(message.text());
        });
        page.on("pageerror", (error) => this.logged.push(error.message));
    }

    /** Records the error that stopped the rest of the checks, with the last check that ran and where it came from. */
    stop(error: unknown) {
        const message = this.#expired
            ? `they ran past their ${minutes} minute deadline`
            : error instanceof Error
              ? error.message
              : String(error);
        const lines = error instanceof Error ? [...(error.stack ?? "").matchAll(/test\/browser\/(\w+\.ts:\d+)/g)] : [];
        const at = lines.length ? ` at ${lines.map((line) => line[1]).join(" ← ")}` : "";
        this.failures.push(`the checks stopped after "${this.#last}"${at}: ${message}`);
    }

    /** Ends the group's deadline. */
    finish(): this {
        clearTimeout(this.#deadline);
        return this;
    }
}
