"""Exercise real PTYs and compare numbered logs and terminal screens with an independent reference."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import pty
import re
import select
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid


def wait_for(description, check, process=None, seconds=45):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        if process and process.poll() is not None:
            raise RuntimeError(f"{description}: process exited with {process.returncode}")
        time.sleep(0.025)
    raise TimeoutError(description)


def bash_version(path):
    """`path`'s bash version as a number, such as 302 for bash 3.2, or 0 when there's none to run there."""
    if not os.access(path, os.X_OK):
        return 0
    version = subprocess.run([path, "-c", "echo $((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))"],
                             capture_output=True, text=True, timeout=10).stdout.strip()
    return int(version) if version.isdigit() else 0


def run_commands(binary, address, token, root, shell, home):
    """Checks the marks `shell` makes through the server's script, of each command's prompt and, from bash 4.4, its
    start and end, and keeps zsh's prompt once through a resize and through bursts of them. zsh marks where its command
    line starts, and a click there walks its cursor. It runs a client's command once the line editor draws the first
    marked prompt. Then bash's own startup files replace PROMPT_COMMAND, so it marks no prompt, and the command runs
    again. bash 5.1 turns on bracketed paste as its line editor starts either way, where bash 3.2 unmarked shows
    nothing, so the client waits it out."""
    def run(scenario):
        subprocess.run([binary, "--pty", f"{address}/", token, scenario, root], check=True, timeout=60)

    version = bash_version(shell) if Path(shell).name == "bash" else None
    run("marks" if version is None or version >= 404 else "prompt-marks")
    if version is None:
        run("prompt-resize")
        run("prompt-burst")
        run("prompt-end")
    run("command")
    if version is not None:
        with (home / ".bashrc").open("a") as rc:
            rc.write("PROMPT_COMMAND=true\n")
        run("command" if version >= 501 else "command-wait")


@contextmanager
def server(executable, data, shell, log, *options, listen=("--port", "0")):
    with log.open("w") as output, subprocess.Popen(
        [executable, *listen, "--data-dir", data, "--shell", shell, *options],
        stdout=output, stderr=subprocess.STDOUT,
        start_new_session=True,
    ) as process:
        try:
            # Trust only the port bound by this process, read from its own stdout.
            address = wait_for("thrush-server loopback listener",
                               lambda: re.search(r"Listening on: (http://127\.0\.0\.1:\d+)/", log.read_text()),
                               process, seconds=15)
            yield address[1]
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
            process.wait()


def upgrades(address, secret):
    """Whether the server at `address` upgrades a request for a shell with no ID that carries `secret`, or none."""
    host = address.removeprefix("http://")
    query = "&".join([*([f"secret={secret}"] if secret else []), "cols=80", "rows=24"])
    with socket.create_connection(tuple(host.rsplit(":", 1)), timeout=5) as connection:
        connection.sendall((f"GET /?{query} HTTP/1.1\r\nHost: {host}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        try:
            return connection.recv(64).startswith(b"HTTP/1.1 101 ")
        except ConnectionResetError:
            return False


def serve_from_file(binary, root, token):
    """Runs a copy of thrush-server from a file, as a Mac app runs its own server, and checks what the app asks of
    the file: where to attach, which process serves and moving that process onto a new build."""
    folder = root / "app"
    file = folder / "Server.json"

    def ask(question):
        return subprocess.run([binary, "--server-file", file, question], check=True, capture_output=True, text=True,
                              timeout=10).stdout.strip()

    url = ask("url")
    address, secret = re.fullmatch(r"(http://127\.0\.0\.1:\d+)/\?secret=([0-9A-F-]{36})", url).groups()
    if ask("url") != url or file.stat().st_mode & 0o777 != 0o600 or ask("process") != "none":
        raise RuntimeError("The app's first URL didn't make a file only the user can read, or the next didn't read it")
    executable = folder / "thrush-server"
    shutil.copy2(binary.with_name("thrush-server"), executable)
    log = root / "file.log"
    with server(executable, root / "file-data", "/bin/sh", log, listen=("--file", file)) as listening:
        if listening != address:
            raise RuntimeError(f"The server listened at {listening} rather than the file's {address}")
        process = ask("process")
        second = subprocess.run([executable, "--file", file, "--shell", "/bin/sh"], capture_output=True, timeout=10)
        if second.returncode != 0 or ask("process") != process:
            raise RuntimeError(f"A second server on the file ended with {second.returncode} or took the first's place")
        started = time.monotonic()
        ask("update")
        if time.monotonic() - started > 1 or log.read_text().count("Listening on:") != 1:
            raise RuntimeError("update(file:) moved a server whose executable was still there")
        replacement = folder / "replacement"
        shutil.copy2(executable, replacement)
        os.replace(replacement, executable)
        subprocess.run([binary, "--pty", url, token, "update", folder], check=True, timeout=60)
        if log.read_text().count(f"Listening on: {address}/") != 2:
            raise RuntimeError("update(file:) didn't move the server onto its replaced executable at its port")
        os.kill(int(process), signal.SIGTERM)
        wait_for("the file to name no process once the server ended", lambda: ask("process") == "none", seconds=10)
    print("A server listened at the address its file's first URL picked, a second server on the file returned at "
          "once, and the file named the server's process until it ended", flush=True)
    print("update(file:) moved a server onto its replaced executable, whose client resumed the same shell, while the "
          "file named its process throughout, and left one whose executable was still there", flush=True)
    with server(executable, root / "file-data-2", "/bin/sh", root / "file-2.log", listen=("--file", file)) as listening:
        if listening != address:
            raise RuntimeError(f"A server that started again listened at {listening} rather than {address}")
        os.kill(int(ask("process")), signal.SIGKILL)
        wait_for("the file to name no process once SIGKILL ended the server", lambda: ask("process") == "none",
                 seconds=10)
    print("A server that started again listened where its clients left it, and the file named no process once "
          "SIGKILL ended it", flush=True)
    with socket.socket() as taken:
        # The earlier servers' closed connections can hold the port for a while, which only a listener may reuse.
        taken.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        taken.bind(("127.0.0.1", int(address.rsplit(":", 1)[1])))
        taken.listen()
        with server(executable, root / "file-data-3", "/bin/sh", root / "file-3.log",
                    listen=("--file", file)) as listening:
            if listening == address or ask("url") != f"{listening}/?secret={secret}":
                raise RuntimeError("A server whose port was taken didn't move to another and write it to the file")
    print("A server whose port something else took moved to another and wrote it to the file", flush=True)


def read_json(path):
    return json.loads(path.read_text())


def timing(run, payload_offset, payload_length):
    frames = read_json(run / "frames.json")
    writes = read_json(run / "writes.json")
    # Both clocks use macOS mach_absolute_time. Compare bytes accepted by the PTY in 8 KiB batches
    # with bytes applied from each binary frame, excluding the shell prompt and protocol fences.
    if not frames[0]["uptimeNanoseconds"] <= writes[0][0] <= writes[-1][0] <= frames[-1]["uptimeNanoseconds"]:
        raise RuntimeError("Producer and client timestamps do not share the expected uptime interval")
    events = [(stamp, written, None) for stamp, written in writes]
    delivered = []
    largest = previous = previous_wire = 0
    for frame in frames:
        stamp = frame["uptimeNanoseconds"]
        wire = frame["cumulativeBytes"]
        applied = min(payload_length, max(0, wire - payload_offset))
        largest = max(largest, wire - previous_wire)
        if applied > previous:
            delivered.append(stamp)
            events.append((stamp, None, applied))
        previous, previous_wire = applied, wire
    produced = applied = peak = 0
    for _, written, read in sorted(events, key=lambda item: item[0]):
        if written is not None:
            produced = written
        if read is not None:
            applied = read
        peak = max(peak, produced - applied)
    # A skipped tail can end the timed live interval early. Permanent loss also contributes to peak.
    return {"peakProducedMinusAppliedBytes": peak, "largestReceivedFrameBytes": largest,
            "liveFrames": len(frames), "firstToLastAppliedMiBPerSecond":
            round(payload_length / 1048576 / ((delivered[-1] - delivered[0]) / 1e9), 3) if len(delivered) > 1 else None}


def check_log(run, scenario):
    producer = read_json(run / "produced.json")
    client = read_json(run / "client.json")
    wire = (run / "wire.bin").read_bytes()
    if len(wire) + client.get("replayBytes", 0) != client["receivedBytes"]:
        raise RuntimeError("Adapter byte counts disagree with the independent stream capture")
    before, start, remainder = wire.partition(b"THRUSH-BEGIN\r\n")
    payload, end, _ = remainder.partition(b"\x1b[1;1HTHRUSH-END\x1b[K")
    # The suspended shell exits while its reader is behind, so only the final replay carries the end fence.
    if not (start and (end or scenario == "suspended")):
        raise RuntimeError(f"Missing PTY boundary in {scenario} ({len(wire)} bytes)")

    count = 8192 if scenario == "paced" else 131072
    expected = b"".join(("THRUSH " + str(i).zfill(6) + " " + "." * 48 + "\r\n").encode()
                        for i in range(1, count + 1))
    if producer["markers"] != count or producer["payloadBytes"] != len(expected):
        raise RuntimeError("Producer workload differs from the oracle")
    markers = [int(match[1]) for match in re.finditer(rb"THRUSH (\d{6}) \.{48}\r\n", payload)]
    unique = set(markers)
    if markers != sorted(unique) or not unique.issubset(range(1, count + 1)):
        raise RuntimeError("Duplicate, out-of-range, or reordered complete marker")
    missing = count - len(unique)
    first_missing = next((i for i in range(1, count + 1) if i not in unique), None)
    expected_rows = ["THRUSH-END"] + [f"THRUSH {i:06d} " + "." * 48 for i in range(count - 21, count + 1)] + [""]
    live_rows, replay_rows = client.pop("liveRows"), client.pop("replayRows")

    def last_marker(rows):
        return max((int(match[1]) for row in rows if (match := re.fullmatch(r"THRUSH (\d{6}) \.{48}", row))),
                   default=None)

    # Keep evidence when a direct run fails too, including corruptions with the same byte count.
    return {
        **client, **timing(run, len(before) + len(start), len(payload)), "scenario": scenario,
        "liveLastVisibleMarker": last_marker(live_rows), "replayLastVisibleMarker": last_marker(replay_rows),
        "liveScreenMatchesExpected": live_rows == expected_rows, "replayScreenMatchesExpected": replay_rows == expected_rows,
        "markersExpected": count, "markersIntact": len(unique),
        "missingOrPartialMarkers": missing, "firstMissingOrPartialMarker": first_missing,
        "expectedPayloadBytes": len(expected), "receivedPayloadBytes": len(payload),
        "missingPayloadBytes": len(expected) - len(payload), "payloadMatches": expected == payload,
        "producerSeconds": producer["seconds"],
        "producerMiBPerSecond": round(len(expected) / 1048576 / producer["seconds"], 3),
        "receivedPayloadMiBPerSecondToExit": round(len(payload) / 1048576 / (client["commandToExitMs"] / 1000), 3),
    }


def dead(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def supervisor_status(server):
    """The wait status of a shell's supervisor once a signal ends its shell, which macOS reports as a crash when the
    supervisor ends by a signal too."""
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(server, [server, "--pty-child", "/bin/sh", "sh"])
    try:
        os.write(fd, b"kill -9 $$\n")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            done, status = os.waitpid(pid, os.WNOHANG)
            if done:
                return status
            # A session leader can't exit while its terminal holds output no one has read, so read it as a server does.
            if select.select([fd], [], [], 0.05)[0]:
                try:
                    os.read(fd, 4096)
                except OSError:
                    time.sleep(0.05)
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)
        raise RuntimeError("A shell's supervisor outlived its shell")
    finally:
        os.close(fd)


def exercise(binary, endpoint, token, work, scenario):
    run = work / scenario
    run.mkdir()
    with subprocess.Popen([binary, "--pty", endpoint, token, scenario, run]) as process:
        try:
            wait_for("Real shell started its numbered log", (run / "armed").exists, process)
            if scenario == "suspended":
                # Suspend the whole client, including the URLSession receive loop and socket reads.
                process.send_signal(signal.SIGSTOP)
                _, status = os.waitpid(process.pid, os.WUNTRACED)
                if not os.WIFSTOPPED(status):
                    raise RuntimeError("Swift client did not enter the suspended state")
            (run / "go").touch()
            wait_for("Real PTY finished writing the log", (run / "produced.json").exists, process)
            if scenario == "suspended":
                # Resume the client only after the shell has exited and the server has had time to finish it.
                pid = int((run / "armed").read_text())
                wait_for("Real shell exited", lambda: dead(pid), process, seconds=10)
                time.sleep(1)
                process.send_signal(signal.SIGCONT)
            if process.wait(timeout=60):
                raise RuntimeError(f"Swift client failed in {scenario}")
        finally:
            if process.poll() is None:
                process.kill()
    return check_log(run, scenario)


def rotate(binary, endpoint, token, work):
    run = work / "resize"
    run.mkdir()
    try:
        subprocess.run([binary, "--pty", endpoint, token, "resize", run], check=True, timeout=60)
    except subprocess.TimeoutExpired:
        raise RuntimeError("The Swift client's resize scenario was still running after 60 s, though each of its waits "
                           "gives up after 20 s and says what it waited for. So it hung outside a wait, such as in "
                           "attaching or in a resize's send.") from None
    return read_json(run / "client.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    args = parser.parse_args()

    def terminate(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, terminate)
    binary = args.binary.resolve()
    path = Path(".build/benchmarks/pty-smoke.json")
    path.parent.mkdir(parents=True, exist_ok=True)
    token = str(uuid.uuid4())
    with tempfile.TemporaryDirectory(prefix="thrush-pty-") as temp:
        root = Path(temp)
        # Check the private shell's nonce before sending the producer command.
        shell = root / "shell"
        work = root / "data" / "work"
        shell.write_text(f"#!/bin/sh\ncd {shlex.quote(str(work))} || exit 1\nprintf '\\nTHRUSH-{token}\\n'\nexec /bin/sh -i\n")
        shell.chmod(0o700)
        log = root / "server.log"
        try:
            with server(binary.with_name("thrush-server"), root / "data", shell, log) as address:
                # An app's own path and query, with an item that has no value and one that repeats.
                endpoint = address + "/apps/terminal?debug&tag=a&tag=b"
                shutil.copyfile(Path(__file__).with_name("producer.py"), work / "producer.py")
                source = read_json(root / "data" / "source.json")
                runs = []
                for scenario in ("paced", "live", "suspended"):
                    result = exercise(binary, endpoint, token, work, scenario)
                    print(json.dumps(result), flush=True)
                    runs.append(result)
                resize = rotate(binary, endpoint, token, work)
                print(json.dumps(resize), flush=True)
                (work / "no-id").mkdir()
                subprocess.run([binary, "--pty", endpoint, token, "no-id", work / "no-id"], check=True, timeout=60)
                print("A shell with no ID ended once its socket closed", flush=True)
            # A server that keeps one shell turns a second client away until the first closes its shell.
            log = root / "full.log"
            secret = str(uuid.uuid4())
            with server(binary.with_name("thrush-server"), root / "full", "/bin/sh", log, "--limit", "1",
                        "--secret", secret) as address:
                endpoint = f"{address}/?secret={secret}"
                subprocess.run([binary, "--pty", endpoint, token, "full", root], check=True, timeout=60)
                print("A full server turned a client away until a shell closed", flush=True)
                folder = root / "start here"
                folder.mkdir()
                link = root / "linked here"
                link.symlink_to(folder)
                subprocess.run([binary, "--pty", endpoint, token, "directory", link], check=True, timeout=60)
                started = folder / "started"
                if not started.exists() or not (root / "full" / "work" / "fallback").exists():
                    raise RuntimeError("A shell didn't start in its URL's folder, or in the server's when that was missing")
                if started.read_text() != str(link):
                    raise RuntimeError(f"A shell started through a link said it was in {started.read_text()}")
                print("Each shell started in its URL's folder at the path it named, or in the server's when that was "
                      "missing", flush=True)
                subprocess.run([binary, "--pty", endpoint, token, "shell", folder.resolve()], check=True, timeout=60)
                print("A shell started the program its URL named, or the server's when that wasn't one", flush=True)
                subprocess.run([binary, "--pty", endpoint, token, "exit", root], check=True, timeout=60)
                status = supervisor_status(binary.with_name("thrush-server"))
                if not os.WIFEXITED(status) or os.WEXITSTATUS(status) != 0:
                    raise RuntimeError(f"A shell's supervisor ended with wait status {status} rather than exiting")
                print("A shell closed its client however it ended, and its supervisor exited normally", flush=True)
                subprocess.run([binary, "--pty", endpoint, token, "handoff", root], check=True, timeout=60)
                if log.read_text().count(f"Listening on: {address}/") != 2:
                    raise RuntimeError("The server didn't listen again at its port after SIGHUP")
                print("On SIGHUP the server ran its executable again in its own place, and its client resumed the "
                      "same shell with its screen", flush=True)
                if upgrades(address, None) or upgrades(address, "wrong") or not upgrades(address, secret):
                    raise RuntimeError("The server didn't open only a socket that carried its secret")
                print("The server opened only a socket that carried its secret", flush=True)
            log = root / "file.log"
            serve_from_file(binary, root, token)
            # zsh and bash report their folder and mark their commands through what the server adds to their
            # startup, and each shell's running program from its foreground. The user's own startup files can't stop
            # them, whether they break autoload in zsh or set -u and take its working names in bash, and zsh's prompt
            # takes two lines.
            startup = {
                "zsh": {".zshenv": "fpath=()\nalias autoload=false\nsetopt nounset\n", ".zshrc": "PROMPT=$'%m\\n%# '\n"},
                "bash": {".bashrc": "set -u\nunset HOSTNAME\nreadonly s=1 p=x\ndeclare -i c=0\n"},
            }
            for shell in ("/bin/zsh", "/bin/bash"):
                log = root / f"{Path(shell).name}.log"
                with server(binary.with_name("thrush-server"), root / Path(shell).name, shell, log,
                            "--limit", "1") as address:
                    for name, text in startup[Path(shell).name].items():
                        (root / Path(shell).name / "home" / name).write_text(text)
                    folder = (root / f"{Path(shell).name} folder").resolve()
                    (folder / "a b%é#?").mkdir(parents=True)
                    subprocess.run([binary, "--pty", f"{address}/", token, "folder", folder], check=True, timeout=60)
                    subprocess.run([binary, "--pty", f"{address}/", token, "program", root], check=True, timeout=60)
                    run_commands(binary, address, token, root, shell, root / Path(shell).name / "home")
            # bash 5.1's readline turns on bracketed paste at every prompt, as zsh's line editor does.
            newer = next((bash for bash in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash") if bash_version(bash) >= 501),
                         None)
            if newer:
                log = root / "bash5.log"
                with server(binary.with_name("thrush-server"), root / "bash5", newer, log, "--limit", "1") as address:
                    run_commands(binary, address, token, root, newer, root / "bash5" / "home")
            print("zsh and bash reported each folder they were in", flush=True)
            print("zsh and bash reported their running program or script, which kept a detached shell", flush=True)
            print(f"zsh{f' and {newer}' if newer else ''} marked each command's prompt, start and end, and bash 3.2 "
                  "each prompt, through the server's script, with zsh's prompt on two lines", flush=True)
            print("zsh drew its prompt once, above output left intact, as the grid narrowed, replayed and widened, "
                  "and through bursts of a grid a frame", flush=True)
            print("zsh marked where its command line starts, under a theme's prompt too, and a click there walked its "
                  "cursor past a wide character", flush=True)
            print(f"zsh, bash 3.2{f' and {newer}' if newer else ''} ran a client's command once at their first prompt, "
                  "marked or not, as soon as they showed their line editor, or after the wait in bash 3.2 unmarked",
                  flush=True)
            if not newer:
                print("No bash 5.1 or later was here to check its bracketed paste", flush=True)
        except BaseException:
            if log.exists():
                print(log.read_text()[-4000:], file=sys.stderr)
            raise

    report = {**source, "thrushHead": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
              "thrushWorktreeDirty": bool(subprocess.check_output(["git", "status", "--porcelain"])),
              "macOS": platform.mac_ver()[0], "hardware": subprocess.check_output(
                  ["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
              "grid": [80, 24], "runs": runs, "resize": resize}
    path.write_text(json.dumps(report, indent=2) + "\n")
    if not runs[0]["payloadMatches"]:
        raise RuntimeError(f"Paced live output differs from the reference. See {path}")
    if not all(run["replayScreenMatchesExpected"] for run in runs):
        raise RuntimeError(f"Server replay did not restore the expected visible rows. See {path}")
    if any(run["missingPayloadBytes"] < 0 for run in runs):
        raise RuntimeError("Live output contains extra payload bytes")
    print(path)


if __name__ == "__main__":
    main()
