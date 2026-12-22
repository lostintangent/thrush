// The browsers the view is checked and timed in. WebKit stands in for Safari, which Playwright can't drive.

import { type Browser, chromium, webkit } from "playwright-core";

export type { Browser };

const types = { chromium, webkit };

/** Launches each of the browsers `names` lists, or both when it's empty, one after another, for `use`. */
export async function inEachBrowser(
    names: string[],
    use: (browser: Browser, name: string) => Promise<void>,
    chromiumArguments: string[] = [],
) {
    for (const name of names.length ? names : Object.keys(types)) {
        if (!(name in types)) throw new Error(`No browser named ${name}`);
        // Headless Chromium draws WebGL in software unless it's let onto the GPU. It emulates a page's scale without the
        // device pixels a ResizeObserver reports, so it runs at 2× instead.
        const gpu = ["--use-angle=metal", "--enable-gpu", "--ignore-gpu-blocklist", "--force-device-scale-factor=2"];
        const args = name === "chromium" ? [...gpu, ...chromiumArguments] : [];
        const browser = await types[name as keyof typeof types].launch({ args });
        await use(browser, name);
        await browser.close();
    }
}
