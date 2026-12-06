import { start, type ViewExports } from "../wasm.ts";

/** Each session takes its four protocol words before calling into the app. */
export const actions: [number, number, number, number][] = [];
export function startView(module: WebAssembly.Module): ViewExports {
    const perform = (action: number, x: number, y: number, z: number) => actions.push([action, x, y, z]);
    return start<ViewExports>(module, { thrush: { perform } });
}
