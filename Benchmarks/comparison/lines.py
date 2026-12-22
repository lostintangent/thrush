#!/usr/bin/env python3
"""Counts the lines of code in Thrush, xterm.js and libghostty-vt, layer by layer, and prints the table in
comparison.md's Lines section.

A line counts when it holds code, so blank lines, comments, tests and third-party code don't. A run of three
or more lines holding only numbers, such as the rows of a width table, counts as a table instead. xterm.js
counts the modules its packages import from its pinned source release, without its copy of VS Code's base
library. libghostty-vt counts the files of Ghostty's own source that the pinned library's debug information
names, without Zig's test blocks.

Usage: python3 Benchmarks/comparison/lines.py
"""

import itertools
import re
import subprocess
import sys
import tarfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import run  # noqa: E402

ROOT = run.ROOT
XTERM = ("6.0.0", "https://codeload.github.com/xtermjs/xterm.js/tar.gz/refs/tags/6.0.0",
         "64e8bc5cd7b067f6c05aa9d39e17d70ce8994af658ba8b2301bbaabd0bd3cfcb")
ADDONS = ["fit/src/FitAddon", "unicode11/src/Unicode11Addon", "webgl/src/WebglAddon", "search/src/SearchAddon",
          "web-links/src/WebLinksAddon"]

# Each of Thrush's layers, as globs from the root.
THRUSH = {
    "Core": ["Sources/ThrushCore/**/*.swift"],
    "Browser view": ["Wasm/src/index.ts", "Wasm/src/wasm.ts", "Wasm/src/view/*.ts",
                     "Wasm/Sources/ThrushWasmView/Exports.swift", "Wasm/Sources/ThrushWasmView/main.swift"],
    "Metal renderer": ["Sources/Thrush/Renderer/*.swift"],
    "Mac and iPhone views": ["Sources/Thrush/*.swift", "Sources/Thrush/View/*.swift", "Sources/Thrush/macOS/*.swift",
                             "Sources/Thrush/iOS/*.swift"],
    "Client": ["Sources/Thrush/Client/*.swift", "Wasm/src/client.ts", "Wasm/Sources/ThrushWasmView/Client.swift"],
    "Protocol": ["Sources/ThrushProtocol/*.swift", "Wasm/src/protocol.ts"],
    "Server": ["Sources/ThrushServer/*.swift", "Sources/ThrushServer/Shells/*", "Sources/thrush-server/*.swift",
               "Wasm/src/core.ts", "Wasm/src/server.ts", "Wasm/src/module.d.ts",
               "Wasm/Sources/ThrushWasmServer/*.swift"],
}

NUMBERS = re.compile(r"[\s,;.:+\-\[\](){}]*(?:(?:0x[\da-fA-F_]+|0[ob][01_]+|\d[\d_]*)[\s,;.:+\-\[\](){}]*)+")
# Zig's strings, characters and comments, whose braces don't open or close a test block.
ZIG_LITERALS = re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|\\\\.*|//.*')
# The shell scripts the server runs, whose comments start with #.
SCRIPTS = {".bash", ".zsh"}
IMPORT = re.compile(r"""(?:\bfrom|\bimport|\brequire\()\s*\(?\s*['"]([^'"]+)['"]""")


def code(path):
    """Returns the file's lines that hold code, leaving out blank lines, comments and Zig's test blocks."""
    lines, comment, test = [], False, 0
    for line in path.read_text(errors="replace").split("\n"):
        line = line.strip()
        if line.startswith("/*"):
            comment, line = True, line[2:]
        if comment:
            comment = "*/" not in line
            line = line.partition("*/")[2].strip()
        if not line or line.startswith("//") or path.suffix in SCRIPTS and line.startswith("#"):
            continue
        if path.suffix == ".zig" and (test or re.match(r"test\b", line)):
            braces = ZIG_LITERALS.sub("", line)
            test += braces.count("{") - braces.count("}")
            continue
        lines.append(line)
    return lines


def count(paths):
    """Returns the code and table lines in the files."""
    lines = tables = 0
    for path in paths:
        for numbers, group in itertools.groupby(code(path), lambda line: bool(NUMBERS.fullmatch(line))):
            size = len(list(group))
            if numbers and size >= 3:
                tables += size
            else:
                lines += size
    return lines, tables


def thrush():
    """Returns every source file by its layer, and fails on one that's in none, so a new file is never left out."""
    layers = {layer: {path for pattern in patterns for path in ROOT.glob(pattern)} for layer, patterns in THRUSH.items()}
    # Two Wasm modules link to files of another's, which count once, NativeReplay ships in nothing, and a hidden file
    # such as Finder's .DS_Store isn't source.
    sources = {path for folder in ("Sources", "Wasm/src", "Wasm/Sources") for path in (ROOT / folder).rglob("*")
               if path.is_file() and not path.is_symlink() and path.parent.name != "NativeReplay"
               and not path.name.startswith(".")}
    if missed := sources.difference(*layers.values()):
        raise SystemExit(f"No layer has {', '.join(str(path.relative_to(ROOT)) for path in sorted(missed))}")
    return layers


def imports(source, entries):
    """Returns every module an xterm.js package's entries import, following its TypeScript paths."""
    found, pending = set(), [source / entry for entry in entries]
    while pending:
        path = pending.pop()
        if path in found:
            continue
        found.add(path)
        for name in IMPORT.findall("\n".join(code(path))):
            if name.startswith("."):
                base = path.parent / name
            elif name.split("/")[0] in ("common", "browser", "headless"):
                base = source / "src" / name
            elif name.startswith("@xterm/addon-"):
                addon = name.removeprefix("@xterm/")
                base = source / "addons" / addon / "typings" / addon
            elif name.startswith("@xterm/"):
                base = source / "typings" / name.removeprefix("@xterm/").replace("headless", "xterm-headless")
            else:
                continue  # A package, or vs/, the part of VS Code that xterm.js copies.
            for candidate in (base.with_name(base.name + ".ts"), base.with_name(base.name + ".d.ts"), base / "index.ts"):
                if candidate.exists():
                    pending.append(candidate.resolve())
                    break
            else:
                raise SystemExit(f"{path} imports {name}, which isn't in xterm.js's source")
    return found


def xterm():
    version, url, sha = XTERM
    run.TOOLS.mkdir(parents=True, exist_ok=True)
    archive = run.TOOLS / f"xterm.js-{version}.tar.gz"
    run.fetch([url], archive, sha)
    source = run.TOOLS / f"xterm.js-{version}"
    if not source.exists():
        with tarfile.open(archive) as tar:
            tar.extractall(run.TOOLS, filter="data")
    core = imports(source, ["src/headless/public/Terminal.ts"])
    browser = imports(source, ["src/browser/public/Terminal.ts", *(f"addons/addon-{addon}.ts" for addon in ADDONS)])
    return {"Core": core, "Browser view": browser - core | {source / "css" / "xterm.css"}}


def ghostty():
    """Returns the files of Ghostty's own source that the built library's debug information names, leaving out
    what it vendors."""
    prefix = run.build_ghostty()
    tree = f"libghostty-vt-{run.GHOSTTY[0]}"
    table = subprocess.run(["dwarfdump", "--debug-line", prefix / "lib" / "libghostty-vt.a"],
                           capture_output=True, text=True, check=True).stdout
    files = set()
    for prologue in table.split("Line table prologue:")[1:]:
        directories = dict(re.findall(r'include_directories\[\s*(\d+)\] = "([^"]*)"', prologue))
        for name, index in re.findall(r'name: "([^"]*)"\s+dir_index: (\d+)', prologue):
            parts = Path(directories.get(index, "."), name).parts
            if tree in parts:
                parts = parts[parts.index(tree) + 1:]
            if parts[0] in ("src", "pkg") and "vendor" not in parts:
                files.add((run.TOOLS / tree / Path(*parts)).resolve())
    return {"Core": files}


def main():
    projects = {"Thrush": thrush(), "xterm.js": xterm(), "libghostty-vt": ghostty()}
    counts = [{layer: count(paths) for layer, paths in layers.items()} for layers in projects.values()]
    totals = [[sum(column) for column in zip(*layers.values())] for layers in counts]
    print(run.table(["Layer", *projects], [
        *([layer, *(f"{layers[layer][0]:,}" if layer in layers else "" for layers in counts)] for layer in THRUSH),
        ["**Total**", *(f"**{lines:,}**" for lines, _ in totals)],
        ["Tables", *(f"{tables:,}" for _, tables in totals)]]))


if __name__ == "__main__":
    main()
