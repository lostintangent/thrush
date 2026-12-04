// The page that shows Thrush's browser view, as the thrush package ships it, at 200 × 60 in Menlo.

import { TerminalView } from "thrush";
import { start } from "./page.ts";

start((echo) => {
    const view = new TerminalView({
        element: document.getElementById("terminal")!,
        onInput: echo,
        onFit: () => view.resize(200, 60),
        fontFamily: "Menlo",
        fontSize: 13,
        blinksCursor: false,
    });
    view.resize(200, 60);
    return {
        write(bytes, parsed) {
            view.write(bytes);
            parsed?.();
        },
        reset: () => view.reset(),
        focus: () => view.focus(),
    };
});
