"""Record fish moving its cursor to a click on its command line, which it asks for on its prompt's mark."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT.parent))
from capture import PROMPT, Session

# The prompt, without a greeting, title, suggestions or the folder's OSC 7, which would name the recording machine.
CONFIG = """set -g fish_greeting
set -g fish_autosuggestion_enabled 0
function fish_prompt; printf 'thrush$ '; end
function fish_title; printf fish; end
function __fish_update_cwd_osc; end
"""
MARK = b"\x1b]133;A;click_events=1\x07"


def capture(fish):
    with tempfile.TemporaryDirectory(prefix="thrush-fish-click-") as work:
        home = Path(work)
        (home / ".config/fish").mkdir(parents=True)
        (home / ".config/fish/config.fish").write_text(CONFIG)
        env = dict(HOME=str(home), XDG_CONFIG_HOME=str(home / ".config"), XDG_DATA_HOME=str(home / ".local/share"),
                   PATH="/usr/bin:/bin", TERM="xterm-256color", LC_ALL="en_US.UTF-8")
        session = Session(home, [str(fish), "-i"], env, columns=40, rows=8)
        try:
            assert MARK in session.read("Shell prompt", PROMPT), "fish must ask for clicks on its prompt's mark."
            session.checkpoint("Fresh prompt")
            session.type("Type first command", b"echo one", "text")
            assert MARK in session.type("Run first command", b"\r", "key", "enter", until=PROMPT)
            session.checkpoint("First command")
            session.type("Type command", b"echo world", "text")
            session.checkpoint("Typed command")
            # The click lands on `w`, where the reference shows it. With click_events=1 the terminal sends only the
            # left button's press, in SGR with the screen's one-based column and row.
            session.exchange({"inspect": True})
            row = next(y for y, line in enumerate(session.response["visible"]) if line.startswith("thrush$ echo world"))
            column = session.response["visible"][row].index("world")
            assert (column, row) == (13, 2)
            moved = session.type("Click on world", f"\x1b[<0;{column + 1};{row + 1}M".encode())
            assert moved == b"\r\x1b[13C", f"fish moves its cursor to the click: {moved!r}"
            session.checkpoint("Cursor at the click")
            session.type("Type before the click", b"hello ", "text")
            session.checkpoint("Typed at the click")
            output = session.type("Run edited command", b"\r", "key", "enter", until=PROMPT)
            assert b"\rhello world\r\n" in output and MARK in output
            session.checkpoint("Edited command")
            recording = dict(name="fish-click", term="xterm-256color", shell="fish -i",
                             shellVersion=subprocess.check_output([fish, "--version"], text=True).strip(),
                             config=CONFIG, columns=40, rows=8)
            session.save(ROOT / "fish-click.capture.json", recording)
        finally:
            session.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fish", type=Path, default=Path(shutil.which("fish") or "/opt/homebrew/bin/fish"),
                        help="fish 4, which asks for clicks on its prompt (fish 4.2.1 for the checked-in capture)")
    args = parser.parse_args()
    capture(args.fish.resolve())
