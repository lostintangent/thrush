#!/usr/bin/env python3
"""Run a packaged Thrush host against real processes on a disposable terminal server."""
import argparse
from contextlib import ExitStack, contextmanager, suppress
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
from urllib.request import urlopen

import harness
from harness import ROOT
from iphone import simulator

WORKFLOWS = ("shell", "vim", "codex", "lifecycle")
RECORDINGS = {"shell": "shell-workflow", "vim": "vim-resume", "codex": "codex-session"}
ORIGIN = re.compile(r"http://127\.0\.0\.1:[0-9]+")
CODEX_VERSION = "codex-cli 0.166.0"
BUNDLE_ID = "app.thrush.e2e"
# The host writes a crashed end-to-end test app's report here, for the Mac app and the iPhone Simulator's alike.
CRASH_REPORTS = Path.home() / "Library/Logs/DiagnosticReports"
# Longer than the native driver's 150 seconds without a new controller phase.
DRIVER_PATIENCE = 180
# The iPhone Duo's grids by orientation and keyboard. With the keyboard up, the grid fits the canvas above it.
DUO_GRIDS = {("portrait", False): (45, 36), ("landscape", False): (71, 25),
             ("portrait", True): (45, 18), ("landscape", True): (71, 11)}


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem.replace("-", "_"), path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def private_environment(root):
    home, temp = root / "tools-home", root / "tools-tmp"
    home.mkdir(mode=0o700)
    temp.mkdir(mode=0o700)
    return {"PATH": os.environ["PATH"], "HOME": str(home), "CFFIXED_USER_HOME": str(home),
            "TMPDIR": str(temp), "LC_ALL": "en_US.UTF-8", "DEVELOPER_DIR": os.environ.get(
                "DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"),
            "LIBDISPATCH_COOPERATIVE_POOL_STRICT": "1", "GIT_TERMINAL_PROMPT": "0"}


def executable(path, contents):
    path.write_text(contents)
    path.chmod(0o700)


@contextmanager
def service(argv, log, env):
    with log.open("xb") as output, subprocess.Popen(
        argv, cwd=ROOT, env=env, stdout=output, stderr=subprocess.STDOUT, start_new_session=True
    ) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                # macOS refuses to signal a group whose processes have all just exited.
                with suppress(PermissionError, ProcessLookupError):
                    os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()


def wait_for(process, log, read, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = read()
        if result:
            return result
        if process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} exited with status {process.returncode}. See {log}")
        time.sleep(0.05)
    raise TimeoutError(f"Timed out waiting for {process.args[0]}. See {log}")


def configure_workspace(work, home, env, codex, responses):
    bin_dir = home / "bin"
    bin_dir.mkdir()
    (home / "inputrc").write_text("set editing-mode emacs\nset enable-bracketed-paste on\n")
    vim = load(ROOT / "Tests/Fixtures/reference/shell-and-vim/capture-shell-and-vim.py")
    executable(bin_dir / "vim", vim.VIM)
    (home / "vimrc").write_text(vim.VIMRC)
    (work / "scratch.txt").write_text("first line\nsecond line\n")
    shutil.copyfile(ROOT / "Tests/Fixtures/reference/shell-and-vim/build-log.py", work / "build")
    (work / "build").chmod(0o700)
    subprocess.run(["/usr/bin/git", "init", "-q", work], env=env, check=True)
    if responses:
        # Run the installed CLI itself and keep its profile, model traffic and tools local. Plugins stay off,
        # since their first sync clones a 100 MB marketplace that slows Codex's start on a busy runner.
        # A disabled server holds the name of Codex's in-process worktree tools, so Codex skips them. On a busy
        # runner their handshake can outlast Codex's 30 s MCP timeout and print a warning into the transcript.
        if not codex:
            raise ValueError("Pass --codex-bin pointing to the installed native Codex 0.166.0 executable")
        binary = Path(codex).absolute()
        version = subprocess.check_output([binary, "--version"], env=env, text=True, timeout=15).strip()
        if version != CODEX_VERSION:
            raise ValueError(f"Expected {CODEX_VERSION}, found {version}")
        executable(bin_dir / "codex", f'#!/bin/sh\nexec {shlex.quote(str(binary))} --no-daemon -s read-only -a never "$@"\n')
        profile = home / ".codex"
        profile.mkdir(mode=0o700)
        (profile / "config.toml").write_text(
            'model = "gpt-6.1-sol"\nmodel_provider = "thrush"\ncheck_for_update_on_startup = false\nweb_search = "disabled"\n'
            '[model_providers.thrush]\nname = "Thrush local Responses"\n'
            f'base_url = {json.dumps(responses)}\nwire_api = "responses"\nrequires_openai_auth = false\n'
            f'[projects.{json.dumps(str(work))}]\ntrust_level = "trusted"\n[analytics]\nenabled = false\n'
            '[features]\nplugins = false\n'
            '[mcp_servers.codex_worktrees]\ncommand = "false"\nenabled = false\n'
        )


@contextmanager
def live_pty(root, output, bash, codex, workflows):
    """Prepare an isolated fixture shell and start ThrushServer with it."""
    # Codex keys workspace trust by the canonical path of its PTY's current directory.
    root = root.resolve()
    env = private_environment(root)
    bash = Path(bash).absolute()
    bash_version = subprocess.check_output([bash, "--version"], env=env, text=True).splitlines()[0]
    if not bash_version.startswith("GNU bash, version "):
        raise ValueError("Pass --bash pointing to GNU Bash with Readline bracketed paste")
    data = root / "data"
    home, temp = data / "home", data / "tmp"
    work = home / "workspace"  # Keep the Codex header and footer at ~/workspace on every machine.
    shell = root / "shell"
    shell_env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(temp), PATH=f"{home}/bin:/usr/bin:/bin",
                     SHELL=str(bash), INPUTRC=str(home / "inputrc"), HISTFILE="/dev/null", PS1="thrush$ ",
                     TERM="xterm-256color", COLORTERM="truecolor", LC_ALL="en_US.UTF-8")
    executable(shell, "#!/bin/sh\nset -eu\ncd " + shlex.quote(str(work)) + "\n"
               + "exec " + shlex.join(["/usr/bin/env", "-i", *(f"{k}={v}" for k, v in shell_env.items()),
                                      str(bash), "--noprofile", "--norc", "-i"]) + "\n")
    with ExitStack() as stack:
        responses = None
        if "codex" in workflows:
            provider = load(ROOT / "Tests/Fixtures/reference/workflows/songbird_stream.py")
            responses = stack.enter_context(provider.local_responses(provider.QUESTION, provider.MODEL))
        server = harness.build_server(output)
        digest = hashlib.sha256(server.read_bytes()).hexdigest()
        endpoint = stack.enter_context(harness.server(server, data, shell, output / "pty-server.log"))
        source = json.loads((data / "source.json").read_bytes())
        source["executableSHA256"] = digest
        work.mkdir(mode=0o700)
        configure_workspace(work, home, env, codex, responses)
        if "recovery" in workflows:
            shutil.copyfile(ROOT / "Tests/E2E/live/recovery-producer.py", work / "recovery-producer.py")
        metadata = dict(source, bash=bash_version, workflows=list(workflows))
        if responses:
            metadata.update(codex=CODEX_VERSION, responses="local published songbird stream")
        (output / "server.json").write_text(json.dumps(metadata, indent=2) + "\n")
        yield endpoint, work, env


def controller_origins(log):
    for line in log.read_text(errors="replace").splitlines():
        if not line.startswith("{"):
            continue
        try:
            info = json.loads(line)
        except ValueError:
            continue
        endpoint, driver = info.get("endpoint", ""), info.get("driver", "")
        if ORIGIN.fullmatch(endpoint) and ORIGIN.fullmatch(driver) and endpoint != driver:
            return endpoint, driver


def verify_controller(name, output, driver):
    # The controller commits its wire and workflow checks before releasing the app's completed event.
    controller = json.loads((output / "controller-report.json").read_bytes())
    native = json.loads((driver / "workflow-report.json").read_bytes())
    if controller.get("completed") is not True or controller.get("workflow") != name:
        raise RuntimeError(controller.get("error") or f"Incomplete live {name} controller report in {output}")
    if controller.get("checkpoints") != native["checkpoints"]:
        raise RuntimeError(f"Live {name} controller acknowledgements differ from native checkpoints in {output}")


def image_path(output, marker, checkpoint_name):
    name = re.sub(r"[^a-z0-9]+", "-", checkpoint_name.lower()).strip("-")[:80]
    return output / f"{marker.stem}-{name}.png"


def collect_capture(marker, output, platform, target, *, require_keyboard=False):
    request = json.loads(marker.read_bytes())
    index = request["eventIndex"]
    if (type(index) is not int or index < 0 or marker.stem not in (f"capture-{index:03d}", f"capture-{index:03d}-history")
            or not isinstance(request["name"], str) or not request["name"].strip()):
        raise ValueError(f"invalid screenshot request in {marker}")
    image = image_path(output, marker, request["name"])
    raw = output / (marker.stem + "-framebuffer.png")
    # The deadline measures Thrush, so it leaves out a screenshot the Mac hung on and took again.
    deadline = harness.clock() + 160
    error = "No native image received"
    retry = True
    with (output / "capture.log").open("ab") as log:
        while harness.clock() < deadline:
            try:
                if platform == "mac":
                    harness.capture(int(target), raw)
                else:
                    retries = len(harness.retries)
                    # One hung screenshot is taken again, and a second hang in the same checkpoint fails.
                    try:
                        simulator.screenshot(target, raw, timeout=simulator.SHOT_LIMIT, retry=retry)
                    finally:
                        retry = retry and len(harness.retries) == retries
                with raw.open("rb") as stream:
                    header = stream.read(24)
                if header[:8] != b"\x89PNG\r\n\x1a\n":
                    raise ValueError("Native capture did not produce a PNG")
                width, height = struct.unpack(">II", header[16:24])
                if platform == "simulator" and request["windowSize"][0] > request["windowSize"][1] and width < height:
                    subprocess.run(["/usr/bin/sips", "-r", "90", raw, "--out", image], check=True,
                                   stdout=log, stderr=subprocess.STDOUT, timeout=10)
                else:
                    raw.replace(image)
                verify = [sys.executable, ROOT / "Tests/E2E/workflow-pixels.py", image, marker]
                if require_keyboard:
                    verify.append("--require-keyboard")
                subprocess.run(verify, check=True, stdout=log, stderr=subprocess.STDOUT, timeout=15)
                break
            except simulator.Hung:
                raise
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as exc:
                error = str(exc)
                log.write((error + "\n").encode())
                log.flush()
                time.sleep(0.25)
        else:
            raise RuntimeError(f"no matching native framebuffer for {request['name']}: {error}")
    marker.with_suffix(".done").touch()
    print(f"  {image.name}", flush=True)


def await_report(name, host, controller, driver, output, platform, target):
    """Capture each checkpoint the native driver requests until it writes its final report."""
    captured = set()
    deadline = time.monotonic() + DRIVER_PATIENCE
    trace_size = -1
    while True:
        trace = driver / "workflow-events.log"
        if trace.exists() and (size := trace.stat().st_size) != trace_size:
            trace_size = size
            deadline = time.monotonic() + DRIVER_PATIENCE
        failure = driver / "workflow-error.txt"
        if failure.exists():
            raise RuntimeError(failure.read_text(errors="replace").strip() or str(failure))
        for marker in sorted(set(driver.glob("capture-*.json")) - captured):
            collect_capture(marker, output, platform, target,
                            require_keyboard=platform == "simulator" and name in RECORDINGS)
            captured.add(marker)
            deadline = time.monotonic() + DRIVER_PATIENCE
        report = driver / "workflow-report.json"
        if report.exists():
            result = json.loads(report.read_bytes())
            if (result.get("completed") is not True or result.get("workflow") != RECORDINGS.get(name, "live-" + name)
                    or not result.get("checkpoints") or not captured):
                raise RuntimeError(f"Incomplete {name} checkpoint or capture evidence in {report}")
            return result
        for process, log in ((host, output / "app.log"), (controller, output / "controller.log")):
            if process.poll() is not None:
                raise RuntimeError(f"{process.args[0]} exited with status {process.returncode}. See {log}")
        if time.monotonic() >= deadline:
            raise RuntimeError(f"No {name} phase, capture or final report within {DRIVER_PATIENCE} seconds. See {output}")
        time.sleep(0.1)


def retain_crash_reports(output, since):
    """Keep the end-to-end test app's crash reports from this launch, since the app's console prints nothing for a trap."""
    deadline = time.monotonic() + 15
    while not (reports := [path for path in CRASH_REPORTS.glob("ThrushE2E*.ips") if path.stat().st_mtime >= since]):
        if time.monotonic() >= deadline:
            print("The end-to-end test app left no crash report.", file=sys.stderr)
            return
        time.sleep(0.5)
    for report in reports:
        shutil.copy2(report, output / report.name)
        try:
            crash = json.loads(report.read_text().split("\n", 1)[1])
            images = crash["usedImages"]
            frames = next(thread["frames"] for thread in crash["threads"] if thread.get("triggered"))
            summary = ", ".join(f"{frame.get('symbol', '?')} in {images[frame['imageIndex']].get('name', '?')}"
                                for frame in frames[:8])
            print(f"The end-to-end test app crashed with {crash['exception']['type']}: {summary}", file=sys.stderr)
        except (IndexError, KeyError, StopIteration, ValueError):
            print(f"The end-to-end test app crashed. See {report.name}", file=sys.stderr)


def recorded_events(name):
    return json.loads((ROOT / "Tests/Fixtures/recordings" / f"{RECORDINGS[name]}.json").read_bytes())["events"]


def verify_duo_grids(name, checkpoints):
    # The driver turns the Duo to landscape for Vim's second recorded resize and back for its third.
    resizes, orientations = 0, {}
    for index, event in enumerate(recorded_events(name)):
        resizes += "resize" in event
        if event.get("checkpoint"):
            orientations[index] = "landscape" if name == "vim" and resizes == 2 else "portrait"
    measured = {step["eventIndex"]: (step["columns"], step["rows"]) for step in checkpoints}
    expected = {step["eventIndex"]: DUO_GRIDS.get((orientations.get(step["eventIndex"]), step.get("keyboard")))
                for step in checkpoints}
    if measured != expected:
        raise ValueError(f"{name} iPhone grid differs: got {measured}, expected {expected}")


def verify_vim_replay(driver, output):
    # The resumed view must draw every grid pixel it drew before detach, including Vim's steady block cursor.
    events = recorded_events("vim")
    index = {event["name"]: i for i, event in enumerate(events)}
    pair = []
    for name in ("Vim before detach", "Vim serialized replay"):
        marker = driver / f"capture-{index[name]:03d}.json"
        pair += [image_path(output, marker, name), marker]
    cursor = events[index["Vim before detach"]]["checkpoint"]["cursor"]
    subprocess.run([sys.executable, ROOT / "Tests/E2E/workflow-pixels.py", *pair[:2], "--compare-grid", *pair[2:],
                    "--block-cursor", str(cursor["row"]), str(cursor["column"])], check=True, timeout=60)


def stall_upstream(proxy, host, log, work, output, device):
    wait_for(proxy, log, (work / "recovery-stop-now").exists, 60)
    # Stop the process that owns the real server socket. The native window keeps running.
    proxy.send_signal(signal.SIGSTOP)
    try:
        _, status = os.waitpid(proxy.pid, os.WUNTRACED)
        if not os.WIFSTOPPED(status):
            raise RuntimeError("The real upstream reader failed to stop")
        stopped = time.monotonic()
        (work / "recovery-go").touch()
        wait_for(host, log, (work / "recovery-produced.json").exists, 30)
        produced = time.monotonic()
        time.sleep(2)  # Let the server parse the finite silent tail before the reader drains.
    finally:
        proxy.send_signal(signal.SIGCONT)
    resumed = time.monotonic()
    (output / "recovery-stall.json").write_text(json.dumps(dict(
        upstreamReaderPID=proxy.pid, nativeProcessPID=host.pid if not device else None,
        readerStopSignal=os.WSTOPSIG(status), producerDoneAfterSeconds=produced - stopped,
        readerResumedAfterSeconds=resumed - stopped), indent=2) + "\n")


def run_workflow(name, upstream, work, env, app_executable, output, appearance, device, documents, trace_lifecycle_frames=False):
    output.mkdir()
    log = output / "controller.log"
    controller = ["bun", ROOT / "Tests/E2E/live/controller.ts", "--workflow", name,
                  "--upstream", upstream, "--work", work, "--report", output / "controller-report.json"]
    trace = ["--trace-lifecycle-frames"] if trace_lifecycle_frames and name == "lifecycle" else []
    with service([*controller, *trace], log, env) as proxy:
        # Like the mock server, bun can take over a minute to listen on a starved hosted runner.
        endpoint, control = wait_for(proxy, log, lambda: controller_origins(log), 180)
        driver = Path(tempfile.mkdtemp(prefix="thrush-live-", dir=documents)) if device else output
        try:
            options = ["--endpoint", endpoint, "--workflow-driver", control, "--workflow-output", str(driver),
                       "--appearance", appearance, *trace,
                       "--keyboard" if device else "--hide-keyboard"]
            if device:
                command = ["xcrun", "simctl", "launch", "--console", "--terminate-running-process", device, BUNDLE_ID]
            else:
                command = [app_executable, "-NSAppSleepDisabled", "YES"]
            with ExitStack() as processes:
                host = None
                try:
                    if device and trace:
                        processes.enter_context(simulator.record_screen(device, output / "lifecycle.mov"))
                    launched = time.time()
                    host = processes.enter_context(service([*command, *options], output / "app.log",
                                                           os.environ if device else env))
                    if not device:
                        # macOS keeps a script-launched app behind the active one. Once its driver starts,
                        # Launch Services brings the window to the front as opening it from the Finder would.
                        wait_for(host, output / "app.log", (driver / "workflow-events.log").exists, 60)
                        subprocess.run(["open", "-a", app_executable.parents[2]], check=True, timeout=20)
                    if name == "recovery":
                        stall_upstream(proxy, host, log, work, output, device)
                    report = await_report(name, host, proxy, driver, output, "simulator" if device else "mac",
                                          device or str(host.pid))
                    verify_controller(name, output, driver)
                    if device and name in RECORDINGS:
                        verify_duo_grids(name, report["checkpoints"])
                    if name == "vim":
                        verify_vim_replay(driver, output)
                except Exception as failure:
                    # The controller can still be waiting for the native acknowledgement that failed.
                    observations = {}
                    try:
                        with urlopen(control + "/observations", timeout=5) as response:
                            observations = json.load(response)
                        (output / "controller-at-failure.json").write_text(json.dumps(observations, indent=2) + "\n")
                    except (OSError, ValueError) as error:
                        print(f"Could not retain controller observations: {error}", file=sys.stderr)
                    if host is not None and host.poll() is not None:
                        retain_crash_reports(output, launched)
                        if device:
                            simulator.keep_app_log(device, output / "system.log")
                    if device and name == "lifecycle" and ("app toolbar" in str(failure) or "Final framebuffer" in str(failure)):
                        try:
                            simulator.screenshot(device, output / "view-at-failure.png", timeout=20, retry=False)
                        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
                            print(f"Could not retain the simulator view image: {error}", file=sys.stderr)
                    # The app's error can hide the controller's own verdict, so the failure's first line names both.
                    verdict = observations.get("error") if isinstance(observations, dict) else None
                    if verdict and verdict not in str(failure):
                        raise RuntimeError(f"{harness.first_line(failure)} The controller says: {verdict}") from failure
                    raise
                finally:
                    if device and host is not None and host.poll() is None:
                        # simctl --console is the console reader. Release our app before the next
                        # workflow, which also replaces it if a loaded runner's simctl hangs here.
                        try:
                            subprocess.run(["xcrun", "simctl", "terminate", device, BUNDLE_ID],
                                           timeout=20, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                        except subprocess.TimeoutExpired as error:
                            print(f"Simulator termination: {error}", file=sys.stderr)
        finally:
            if device:
                shutil.copytree(driver, output, dirs_exist_ok=True)
                shutil.rmtree(driver)


def lost_controller(output):
    """Whether the app's workflow failed because its request to the controller, a process on this Mac, timed out.
    No Thrush code sits on that path, so a starved host is to blame."""
    try:
        driver = json.loads((output / "controller.log").read_text().splitlines()[0])["driver"]
        error = (output / "workflow-error.txt").read_text(errors="replace")
    except (OSError, ValueError, KeyError, IndexError, TypeError):
        return False
    return "NSURLErrorDomain Code=-1001" in error and f"NSErrorFailingURLStringKey={driver}/state" in error


def stopped_before_attach(output, device):
    try:
        observed = json.loads((output / "controller-at-failure.json").read_bytes())
        state = observed["state"]
        if (observed["workflow"] != output.name or state["phase"] != "attaching"
                or state["attachments"] != 0 or state["outputBytes"] != 0
                or observed["attachments"] != 0 or observed["inputBytes"] != 0
                or any(observed[key] for key in ("ready", "closures", "checkpoints", "perAttachment",
                                                 "queuedFrames", "queuedBytes", "exits", "requestedExits"))
                or not observed["wire"] or any(observed["wire"].values())):
            return False
        # A traced lifecycle first uses simctl to start the recorder, then to launch the app.
        startup_log = output / "app.log"
        if not startup_log.exists():
            startup_log = output / "recording.log"
        message = startup_log.read_text(errors="replace")
        if "com.apple.CoreSimulator.SimError, code=405" not in message or "current state: Shutdown" not in message:
            return False
        inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "--json"], timeout=15))["devices"]
        return any(row["udid"] == device and row["isAvailable"] and row["state"] == "Shutdown"
                   for group in inventory.values() for row in group)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", required=True, choices=("mac", "simulator"))
    parser.add_argument("--appearance", choices=("dark", "light"), default="dark", help="Native terminal appearance (default: dark)")
    parser.add_argument("--output", type=Path, required=True, help="New or empty native evidence directory")
    parser.add_argument("--workflow", action="append", choices=(*WORKFLOWS, "recovery"),
                        help="Select workflows. Defaults to shell, vim, codex and lifecycle; recovery exercises a stalled reader.")
    parser.add_argument("--trace-lifecycle-frames", action="store_true", help="Record bounded relay and native WebSocket frames, plus an iPhone Simulator movie, for the lifecycle workflow")
    parser.add_argument("--bash", default=shutil.which("bash"), help="GNU Bash with Readline bracketed paste")
    parser.add_argument("--codex-bin", default=shutil.which("codex"), help="Installed native Codex 0.166.0 executable")
    args = parser.parse_args()
    workflows = args.workflow or list(WORKFLOWS)
    if args.trace_lifecycle_frames and "lifecycle" not in workflows:
        parser.error("--trace-lifecycle-frames requires the lifecycle workflow")
    if len(set(workflows)) != len(workflows):
        parser.error("Choose each workflow once")
    if args.bash is None:
        parser.error("Pass --bash pointing to GNU Bash with Readline bracketed paste")
    out = args.output.resolve()
    app = ROOT / ".build/e2e" / args.platform / "Thrush.app"
    bash = Path(args.bash).absolute()
    codex = Path(args.codex_bin).absolute() if args.codex_bin else None
    os.chdir(ROOT)
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("The output directory must be empty")
    harness.report_failures(out)
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    # Xcode can mount a read-only Metal toolchain under the build user's home.
    harness.run_logged(["scripts/build-app.sh", "e2e", args.platform], out / "build.log", 900)
    harness.run_logged(["bun", "install", "--cwd", "Tests/Fixtures/reference", "--frozen-lockfile"],
                       out / "reference-install.log", 120)
    with tempfile.TemporaryDirectory(prefix="thrush-live-") as scratch, ExitStack() as stack:
        endpoint, work, env = stack.enter_context(live_pty(Path(scratch), out, bash, codex, workflows))
        with (app / ("Contents/Info.plist" if args.platform == "mac" else "Info.plist")).open("rb") as file:
            info = plistlib.load(file)
        app_executable = (app / "Contents/MacOS" if args.platform == "mac" else app) / info["CFBundleExecutable"]
        digest = hashlib.sha256(app_executable.read_bytes()).hexdigest()
        (out / "source.json").write_text(json.dumps(dict(commit=info["ThrushGitCommit"], dirty=info["ThrushWorktreeDirty"],
            toolchain=info["ThrushToolchain"], platform=args.platform, appearance=args.appearance, executableSHA256=digest), indent=2) + "\n")
        device = documents = None
        if args.platform == "simulator":
            device = stack.enter_context(simulator.disposable_phone(out))
            documents = simulator.prepare_workflow_phone(device, app, out)
        may_reboot = device is not None
        may_reach_again = True
        for name in workflows:
            print(f"Running live {name} in the packaged {args.platform} host", flush=True)
            output = out / name
            workflow_args = (name, endpoint, work, env, app_executable, output,
                             args.appearance, device, documents, args.trace_lifecycle_frames)
            try:
                run_workflow(*workflow_args)
            except Exception as error:
                # One workflow in the run gets one more try when the host stalled its app's driver.
                if may_reach_again and lost_controller(output):
                    may_reach_again = False
                    first = output.rename(out / f"{name}-attempt-1")
                    harness.retry_after_host(f"live {name}", f"the app's request to its controller timed out; see {first.name}")
                    run_workflow(*workflow_args)
                    continue
                if not may_reboot or not stopped_before_attach(output, device):
                    raise
                may_reboot = False
                first = output.rename(out / f"{name}-attempt-1")
                harness.retried(f"live {name}", f"the phone shut down before the app attached; see {first.name}")
                retry = dict(workflow=name, device=device, stateBeforeBoot="Shutdown", nextAttempt=2,
                             firstAttemptDirectory=first.name, retryDirectory=output.name, rebootLog=f"{first.name}/reboot.log",
                             originalError=str(error))
                (out / "simulator-retry.json").write_text(json.dumps(retry, indent=2) + "\n")
                print(f"Rebooting the disposable simulator to retry {name}. First attempt in {first}", flush=True)
                with (first / "reboot.log").open("xb") as log:
                    subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], stdout=log,
                                   stderr=subprocess.STDOUT, timeout=300, check=True)
                run_workflow(*workflow_args)
    print(out)


if __name__ == "__main__":
    def interrupted(signum, _frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, interrupted)
    main()
