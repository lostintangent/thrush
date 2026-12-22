// What a group of view or client checks finds. Each failed expectation names its check. An error that stops the rest
// names the last check that ran and where in the check files it came from, and what the pages logged as errors, such
// as WebKit's "WebGL: context lost.", explains a failure the checks can't see. The pages serve a strict Content
// Security Policy, and anything it refuses fails the group, since the view must need nothing it refuses.

import type { Browser, BrowserContextOptions, Page } from "playwright-core";
import { prepare } from "./show.ts";

/** How long a group of checks may run. An evaluate that never settles would otherwise hold the job to its limit. */
const minutes = 3;

/** The checks that failed in a group, and the errors its pages logged. */
export class Findings {
    readonly failures: string[] = [];
    readonly logged: string[] = [];
    #last = "none";
    #pages: Page[] = [];

    /** Runs a group of `checks`, closes the pages it opened and returns what it found. */
    static async of(checks: (found: Findings) => Promise<void>): Promise<Findings> {
        const found = new Findings();
        let expired = false;
        const close = () => Promise.all(found.#pages.map((page) => page.close()));
        // Past the deadline the group's pages close, which fails whatever a check is waiting on in one of them.
        const deadline = setTimeout(() => ((expired = true), close()), minutes * 60 * 1000);
        try {
            await checks(found);
        } catch (error) {
            const { message, stack = "" } = error instanceof Error ? error : new Error(String(error));
            const lines = [...stack.matchAll(/test\/browser\/(\w+\.ts:\d+)/g)].map((line) => line[1]);
            const at = lines.length ? ` at ${lines.join(" ← ")}` : "";
            const why = expired ? `they ran past their ${minutes} minute deadline` : message;
            found.failures.push(`the checks stopped after "${found.#last}"${at}: ${why}`);
        }
        clearTimeout(deadline);
        await close();
        return found;
    }

    /** Fails the check `what` unless `actual` and `expected` are the same as JSON. */
    expect(what: string, actual: unknown, expected: unknown) {
        this.#last = what;
        const [found, wanted] = [JSON.stringify(actual), JSON.stringify(expected)];
        if (found !== wanted) this.failures.push(`${what}: ${found}, not ${wanted}`);
    }

    /** Opens the page `server` serves for the checks, keeps the errors it logs and fails what its policy refuses. */
    async open(browser: Browser, server: URL, options?: BrowserContextOptions): Promise<Page> {
        const page = await browser.newPage(options);
        this.#pages.push(page);
        page.on("console", (message) => {
            if (message.type() !== "error") return;
            this.logged.push(message.text());
            if (message.text().startsWith("The page's policy refused")) this.failures.push(message.text());
        });
        page.on("pageerror", (error) => this.logged.push(error.message));
        await page.goto(new URL("/view", server).href);
        await page.waitForFunction(() => window.TerminalView);
        await page.evaluate(prepare);
        return page;
    }
}
