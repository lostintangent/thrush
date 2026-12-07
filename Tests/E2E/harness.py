"""What the end-to-end runners share: waiting and reports, the mock server, the packaged Mac app and its
window, the UI test runner, thrush-server, and captures read in sRGB and checked against the theme specifications."""
import collections
from contextlib import contextmanager
import functools
import http.server
from itertools import groupby
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socketserver
import struct
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
# An interrupted xcodebuild cancels its tests and still writes the result bundle, which keeps
# the screenshots and clips taken before a hang. Tearing down a hung test took 68 s on a Mac.
INTERRUPT_GRACE = 120
# Prints the window server's ID for a process's normal window, which screencapture takes.
WINDOW = """
import CoreGraphics
let pid = Int(CommandLine.arguments[1])
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
if let window = windows.first(where: {
    ($0[kCGWindowOwnerPID as String] as? Int) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
}), let id = window[kCGWindowNumber as String] as? Int { print(id) }
"""


# Seconds the Mac spent hung in a simulator request that was then tried again. That time is the host's, not
# Thrush's, so a wait doesn't count it against its deadline.
stalled = 0.0
def clock():
    """A monotonic clock that leaves out the time the host spent stalled."""
    return time.monotonic() - stalled


def wait(description, condition, timeout=22, process=None):
    """Polls until `condition` returns something, failing early if `process` exits."""
    end = clock() + timeout
    while clock() < end:
        value = condition()
        if value:
            return value
        if process is not None and process.poll() is not None:
            raise RuntimeError(f"{process.args[0]} exited with status {process.returncode} before {description}")
        time.sleep(0.1)
    raise TimeoutError(f"Timed out waiting for {description}")


def save(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


class LoopbackServer(http.server.ThreadingHTTPServer):
    """An HTTP server for a loopback address. HTTPServer looks up its own name as it binds, and on a hosted Mac that
    lookup can raise "Allow Python to find devices on local networks?", which then covers every test after it."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


@contextmanager
def mock_server(out):
    """Serves the scripted tests in peers/mock-server.ts on a loopback port and yields its address."""
    log = out / "mock-server.log"
    with log.open("w") as output:
        server = subprocess.Popen(["bun", "Tests/E2E/peers/mock-server.ts"], stdout=output, stderr=subprocess.STDOUT,
                                  cwd=ROOT, env=dict(os.environ, THRUSH_HOST="127.0.0.1", THRUSH_PORT="0"))
        try:
            def endpoint():
                if server.poll() is not None:
                    raise RuntimeError("The mock server exited: " + log.read_text())
                match = re.search(r"^Thrush mock server listening at (http://127\.0\.0\.1:\d+)$", log.read_text(), re.M)
                return match.group(1) if match else None
            # Bun has taken 80 seconds to listen while a hosted runner pages the newly booted simulator in.
            address = wait("the mock server", endpoint, 180)
            print(f"Mock server ready at {address}", flush=True)
            yield address
        finally:
            server.terminate()
            try:
                server.wait(10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


def mac_app(out, kind="e2e", **source):
    """Packages the end-to-end test app, or Thrush for Mac as `app`, and saves what it was built from."""
    subprocess.run([ROOT / "scripts/build-app.sh", kind, "mac"], cwd=ROOT, check=True)
    bundle = ROOT / f".build/{kind}/mac/Thrush.app"
    info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
    save(out / "source.json", dict(commit=info["ThrushGitCommit"], dirty=info["ThrushWorktreeDirty"],
                                   toolchain=info["ThrushToolchain"], **source,
                                   os=subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()))
    return bundle


@functools.cache
def window_finder():
    """Compiles the window lookup once a run, since `xcrun swift` takes seconds to start."""
    finder = ROOT / ".build/e2e/find-window"
    finder.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["xcrun", "swiftc", "-", "-o", finder], input=WINDOW, text=True, check=True, timeout=300)
    return finder


def window_id(pid):
    return subprocess.run([window_finder(), str(pid)], text=True, capture_output=True, timeout=10).stdout.strip()


def capture(pid, path):
    """Captures a process's window with its native chrome."""
    subprocess.run(["/usr/sbin/screencapture", "-x", "-o", "-l", window_id(pid), path], check=True, timeout=30)


# The first line of an XCTest assertion, a Swift Testing issue, a compiler error or a Swift trap.
# A hosted simulator's boot also logs a harmless "Data Migration Failed", so the patterns stay narrow.
FAILURE = re.compile(r"^.*(?::\d+: error: |recorded an issue|Fatal error: ).*$", re.M)


def run_logged(args, log, timeout):
    with log.open("w") as output, subprocess.Popen(args, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT) as result:
        try:
            result.wait(timeout=timeout)
        finally:
            if result.poll() is None:
                result.send_signal(signal.SIGINT)
                try:
                    result.wait(timeout=INTERRUPT_GRACE)
                except subprocess.TimeoutExpired:
                    result.kill()
    if result.returncode:
        text = log.read_text(errors="replace")
        failure = FAILURE.search(text)
        if failure:
            raise RuntimeError(f"{args[0]} exited {result.returncode}: {failure[0].strip()}\nThe whole log is {log}.")
        raise RuntimeError(f"{args[0]} exited {result.returncode}. The whole log is {log}, and it ends:\n"
                           + "\n".join(text.splitlines()[-12:]))


def failed(failures):
    """One error for a run's failed steps, each on its own line in the order they failed."""
    return RuntimeError("\n".join(f"{name}: {first_line(error)}" for name, error in failures.items()))


def first_line(error):
    return next(iter(str(error).splitlines()), "")


# A simulator fails some requests before any of Thrush runs, such as installing or launching the app. Each such
# failure gets one more try, and the runner names it on a line that begins with this, in its log and in checks.json.
RETRY = "Retrying after the simulator failed: "
retries = []
checks = None


def report_failures(out):
    """Ends the traceback of any error this run doesn't catch with its first line and the folder of captures and logs,
    so the last lines of a hosted job say what failed and where to look. Retries go in the folder's checks.json."""
    global checks
    checks = out / "checks.json"

    def report(kind, error, trace):
        sys.__excepthook__(kind, error, trace)
        print(f"\nFirst failure: {kind.__name__}: {first_line(error)}\nCaptures and logs: {out}", file=sys.stderr)
        try:
            save_checks(firstFailure=f"{kind.__name__}: {first_line(error)}")
        except (OSError, ValueError):
            pass
    sys.excepthook = report


def retried(what, error):
    """Names a request the simulator failed, which the caller is about to try once more."""
    retries.append(f"{what}: {first_line(error)}")
    print(f"{RETRY}{retries[-1]}", flush=True)
    if checks:
        save_checks()


# How long a retry waits for a stalled Mac to answer again.
HOST_LIMIT = 300


class HostSilent(Exception):
    """The Mac didn't answer a simulator request for minutes, so trying again would test nothing."""


def await_host(limit=HOST_LIMIT):
    """Waits until the Mac answers a cheap simulator request within 5 s, for up to `limit` seconds, and returns how
    long that took. A hosted Mac can stall for minutes, and a request tried again during the stall tests nothing.
    The wait is the host's time, so the run's waits leave it out. A Mac still silent at the limit fails the run."""
    global stalled
    began = time.monotonic()
    while True:
        try:
            if subprocess.run(["xcrun", "simctl", "list", "devices", "-j"], stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=5).returncode == 0:
                break
            time.sleep(1)
        except subprocess.TimeoutExpired:
            pass
        if time.monotonic() - began >= limit:
            stalled += time.monotonic() - began
            raise HostSilent(f"The Mac didn't answer a simulator request within 5 s for {limit} s, so the run "
                             "stopped rather than try again on a host that isn't running it.")
    waited = time.monotonic() - began
    stalled += waited
    return waited


def retry_after_host(what, error):
    """Waits for the host to answer, then names the retry the caller is about to make with how long that took."""
    waited = await_host()
    retried(f"{what} (the host answered after {waited:.0f} s)", error)


def save_checks(**fields):
    """Writes checks.json with the run's retries and any other fields, keeping the fields it already has."""
    saved = json.loads(checks.read_text()) if checks.is_file() else {}
    save(checks, dict(saved, **fields, retries=retries))


def build_test_runner(work, out, source, *, mac=False):
    """Builds a UI-test bundle of one XCTest source, named for it, and returns its test plan. A Support.swift beside
    the source holds what the tests in its folder share, and builds with each of them."""
    # XCUITest needs a UI-test bundle. Keep the product and its generated project inside
    # the disposable build directory; the real app is always the normal SwiftPM bundle.
    name = source.stem
    project = work / (name + ".xcodeproj")
    shared = project / "xcshareddata/xcschemes"
    shared.mkdir(parents=True)
    sources = [source, *source.parent.glob("Support.swift")]
    for file in sources:
        (work / file.name).symlink_to(file)
    objects = {}

    def item(key, isa, **values):
        objects[key] = {"isa": isa, **values}

    item("PROJECT", "PBXProject", mainGroup="GROUP", productRefGroup="PRODUCTS", buildConfigurationList="CFG",
         targets=["TARGET"], projectDirPath="", projectRoot="", compatibilityVersion="Xcode 14.0",
         developmentRegion="en", knownRegions=["en", "Base"])
    item("GROUP", "PBXGroup", children=[f"SOURCE{index}" for index in range(len(sources))] + ["PRODUCTS"],
         sourceTree="<group>")
    item("PRODUCTS", "PBXGroup", children=["BUNDLE"], name="Products", sourceTree="<group>")
    for index, file in enumerate(sources):
        item(f"SOURCE{index}", "PBXFileReference", lastKnownFileType="sourcecode.swift", path=file.name,
             sourceTree="<group>")
        item(f"BUILD{index}", "PBXBuildFile", fileRef=f"SOURCE{index}")
    item("BUNDLE", "PBXFileReference", explicitFileType="wrapper.cfbundle", path=name + ".xctest",
         sourceTree="BUILT_PRODUCTS_DIR")
    item("TARGET", "PBXNativeTarget", name=name, productName=name, productReference="BUNDLE",
         productType="com.apple.product-type.bundle.ui-testing", buildConfigurationList="TARGETCFG",
         buildPhases=["COMPILE", "LINK"], buildRules=[], dependencies=[])
    compiled = [f"BUILD{index}" for index in range(len(sources))]
    for key, kind, files in [("COMPILE", "PBXSourcesBuildPhase", compiled), ("LINK", "PBXFrameworksBuildPhase", [])]:
        item(key, kind, buildActionMask="2147483647", files=files, runOnlyForDeploymentPostprocessing="0")
    platform = dict(SDKROOT="macosx", MACOSX_DEPLOYMENT_TARGET="27.0") if mac else dict(
        SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="27.2", TARGETED_DEVICE_FAMILY="1")
    for key, debug, settings in [
        ("CFG", "DEBUG", dict(**platform, SWIFT_VERSION="5.0", CLANG_ENABLE_MODULES="YES")),
        ("TARGETCFG", "TARGETDEBUG", dict(PRODUCT_NAME=name, PRODUCT_BUNDLE_IDENTIFIER="app.thrush.review.interactions",
                                         GENERATE_INFOPLIST_FILE="YES", CODE_SIGN_IDENTITY="-")),
    ]:
        item(key, "XCConfigurationList", buildConfigurations=[debug], defaultConfigurationIsVisible="0",
             defaultConfigurationName="Debug")
        item(debug, "XCBuildConfiguration", name="Debug", buildSettings=settings)
    with (project / "project.pbxproj").open("wb") as file:
        plistlib.dump(dict(archiveVersion="1", objectVersion="56", classes={}, objects=objects, rootObject="PROJECT"), file)
    ref = (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="TARGET" '
           f'BuildableName="{name}.xctest" BlueprintName="{name}" ReferencedContainer="container:{project.name}"/>')
    (shared / (name + ".xcscheme")).write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7">
  <BuildAction parallelizeBuildables="NO" buildImplicitDependencies="YES"><BuildActionEntries>
    <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES">{ref}</BuildActionEntry>
  </BuildActionEntries></BuildAction>
  <TestAction buildConfiguration="Debug"><Testables><TestableReference skipped="NO">{ref}</TestableReference></Testables></TestAction>
</Scheme>
""")
    derived = work / "DerivedData"
    run_logged(["xcodebuild", "-project", project, "-scheme", name, "-derivedDataPath", derived,
                "-destination", "platform=macOS" if mac else "generic/platform=iOS Simulator", "build-for-testing"], out / "runner-build.log", 300)
    return next((derived / "Build/Products").glob("*.xctestrun"))


def configure(plan, **environment):
    """Sets environment variables for the plan's one test target, which sits beside its metadata."""
    settings = plistlib.loads(plan.read_bytes())
    target, = (value for key, value in settings.items() if not key.startswith("__"))
    target["EnvironmentVariables"].update(environment)
    plan.write_bytes(plistlib.dumps(settings))


def keep_recording(plan):
    """Keeps XCTest's recording of the screen through the plan's test when it passes, as it does when it fails."""
    settings = plistlib.loads(plan.read_bytes())
    target, = (value for key, value in settings.items() if not key.startswith("__"))
    target["SystemAttachmentLifetime"] = "keepAlways"
    plan.write_bytes(plistlib.dumps(settings))


def export_attachments(result, out, work):
    """Saves the runner's screenshots, and returns every attachment's file and time."""
    # XCTest retains completed frames and motion intervals when a later gesture fails.
    exported = work / "attachments"
    # A file whose tests run one at a time exports each one's results here in turn.
    shutil.rmtree(exported, ignore_errors=True)
    run_logged(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                "--output-path", exported], out / "attachments.log", 90)
    attachments = {}
    for test in json.loads((exported / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            match = re.search(r"thrush-e2e__([a-z0-9-]+)__", attachment["suggestedHumanReadableName"])
            test_name = re.sub(r"\W", "", test.get("testIdentifier", "test").split("/")[-1])
            # XCTest keeps its own recording of the screen through a test that failed, and through any of Thrush for
            # Mac's.
            if attachment["suggestedHumanReadableName"].startswith("Screen Recording"):
                recordings = len(list(out.glob(f"{test_name}*.mp4")))
                shutil.copyfile(exported / Path(attachment["exportedFileName"]).name,
                                out / f"{test_name}{f'-{recordings + 1}' if recordings else ''}.mp4")
            # And a spindump of the app when it stops answering, such as a launch that never loads accessibility,
            # which shows whether its main thread was busy in Thrush or waiting on the system.
            if attachment["suggestedHumanReadableName"].startswith("Spindump"):
                spindumps = len(list(out.glob(f"{test_name}-spindump*.txt")))
                shutil.copyfile(exported / Path(attachment["exportedFileName"]).name,
                                out / f"{test_name}-spindump{f'-{spindumps + 1}' if spindumps else ''}.txt")
            if not match:
                continue
            name, path = match[1], exported / Path(attachment["exportedFileName"]).name
            attachments[name] = path, attachment["timestamp"]
            if path.suffix == ".png":
                shutil.copyfile(path, out / (name + ".png"))
    return attachments


def build_server(out):
    """Builds thrush-server for release and returns its executable."""
    build = ["swift", "build", "--package-path", str(ROOT), "-c", "release"]
    with (out / "server-build.log").open("xb") as log:
        subprocess.run([*build, "--product", "thrush-server"], stdout=log, stderr=subprocess.STDOUT,
                       timeout=900, check=True)
        directory = subprocess.check_output([*build, "--show-bin-path"], stderr=log, text=True, timeout=60).strip()
    return Path(directory) / "thrush-server"


@contextmanager
def server(executable, data, shell, log):
    """Runs thrush-server with `shell` on a free loopback port and yields its address."""
    with log.open("w") as output, subprocess.Popen(
        [executable, "--port", "0", "--data-dir", data, "--shell", shell],
        cwd=ROOT, stdout=output, stderr=subprocess.STDOUT, start_new_session=True,
    ) as process:
        try:
            # Trust only the port bound by this process, read from its own output.
            listener = wait("thrush-server's loopback listener", lambda: re.search(
                r"Listening on: (http://127\.0\.0\.1:\d+)/", log.read_text(errors="replace")), 30, process)
            yield listener[1]
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGTERM)
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
            process.wait()


# Independent reference from the approved theme specifications.
COLORS = {
    "dark": dict(background="131D27", cursor="FD9A01", selection="466B85", current_match="F0B73F"),
    "light": dict(background="FBFDFE", cursor="995500", selection="7391A6", current_match="7A5D00"),
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


class Capture:
    def __init__(self, path, theme):
        # Window captures can be tagged Display P3. ColorSync converts their samples to
        # the same sRGB coordinates as a simulator framebuffer.
        profile = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
        with tempfile.TemporaryDirectory() as directory:
            bitmap = Path(directory, "capture.bmp")
            subprocess.run(["/usr/bin/sips", "-m", profile, "-s", "format", "bmp",
                            str(path), "--out", str(bitmap)], check=True, stdout=subprocess.DEVNULL)
            data = bitmap.read_bytes()
        offset = struct.unpack_from("<I", data, 10)[0]
        _, width, signed_height, _, bits, compression = struct.unpack_from("<IiiHHI", data, 14)
        require(data[:2] == b"BM" and width > 0 and bits in (24, 32) and compression in (0, 3),
                "Unsupported ColorSync bitmap")
        self.width, self.height = width, abs(signed_height)
        stride = ((width * bits + 31) // 32) * 4
        # Normalize BMP's two scan directions and optional padding to top-down BGRX.
        packed = bytearray(self.width * self.height * 4)
        for y in range(self.height):
            i = y if signed_height < 0 else self.height - 1 - y
            src = memoryview(data)[offset + stride * i:offset + stride * i + width * (bits // 8)]
            dst = memoryview(packed)[4 * width * y:4 * width * (y + 1)]
            if bits == 32:
                dst[:] = src
            else:
                for channel in range(3):
                    dst[channel::4] = src[channel::3]
        # A little-endian BGRX pixel cast to an integer is 0xXXRRGGBB.
        self.pixels = memoryview(packed).cast("I")
        self.hist = collections.Counter(self.pixels)
        self.colors = {name: bytes.fromhex(value) for name, value in COLORS[theme].items()}

    @staticmethod
    def rgb(value):
        return (value >> 16 & 255, value >> 8 & 255, value & 255)

    def matches(self, name, tolerance=3):
        target = self.colors[name]
        return {v for v in self.hist if max(abs(a - b) for a, b in zip(self.rgb(v), target)) <= tolerance}

    def count(self, name):
        return sum(self.hist[v] for v in self.matches(name))


def keyboard(image, state, grid=None):
    """Checks the native keyboard and that the grid fits above it. `grid` is the cell grid's bottom and row height
    in window points, read from the state's submitted cell grid when omitted."""
    require(state is not None, "Keyboard verification requires the frame's geometry")
    (wx, wy), (width, height) = state["windowPoints"]
    (gx, gy), (gw, _) = state["gridFrame"]
    scale = state["displayScale"]
    guide, accessory = state["keyboardHeight"], state["accessoryHeight"]
    require((image.width, image.height) == (round(width * scale), round(height * scale)),
            "Keyboard framebuffer is not upright at the submitted window size")
    require(guide > 90 and 44 <= accessory < guide, "Missing the native keyboard or its accessory")
    # The grid fits the canvas above the keyboard, so its last row ends above the key row by the canvas's
    # padding and less than a row more, and the cursor shows above the keys.
    if grid is None:
        require(state.get("cellGridPixels") and state.get("rows"), "Missing the completed terminal grid")
        (_, cell_y), (_, cell_height) = state["cellGridPixels"]
        grid = gy - wy + (cell_y + cell_height) / scale, cell_height / scale / state["rows"]
    bottom, row_height = grid
    require(state.get("keys"), "Missing the key row")
    keys_top = min(y for (_, y), _ in state["keys"]) - wy
    gap = keys_top - bottom
    require(7.5 <= gap < 8 + row_height, f"The grid ends {gap:.1f} pt above the key row instead of just above it")
    require(not state.get("showsLatest"), "Latest shows with the keyboard up at the latest output")
    cursor = state.get("cursorCellFrame")
    if cursor:
        (_, cy), (_, ch) = cursor
        require(0 <= cy - wy and cy - wy + ch <= keys_top,
                f"The cursor at {cursor} must show above the key row")
    left, right = round(gx - wx), round(gx - wx + gw)
    top = round(height - guide)
    require(0 <= left < right <= width and 0 <= top < height, "Keyboard is outside the window")

    def sample(x, y):
        r, g, b = image.rgb(image.pixels[int(y * scale) * image.width + int(x * scale)])
        return (54 * r + 183 * g + 19 * b) // 256

    def luma(x, y):
        return sample(x + 0.5, y + 0.5)

    # The key row floats as a capsule of eight equal controls, which the app reports in window points.
    keys = state.get("keys") or []
    require(len(keys) == 8, f"Expected the key row's eight controls, found {len(keys)}")
    widths = [w for _, (w, _) in keys]
    require(min(widths) >= 44 and max(widths) - min(widths) <= 0.5,
            f"Key row controls must share one width of at least 44 points, measured {widths}")
    for button, ((kx, ky), (kw, kh)) in enumerate(keys):
        x, y = kx - wx, ky - wy
        require(0 <= x and x + kw <= width and top <= y and y + kh <= top + accessory + 0.5,
                f"Keyboard accessory control {button + 1} lies outside the accessory")
        # Stay clear of the dividers at the edges. A label or arrow stands out from the glass behind it.
        samples = [sample(x + kw * (0.2 + 0.6 * i / 23), y + kh * (0.2 + 0.6 * j / 15))
                   for i in range(24) for j in range(16)]
        glass = sorted(samples)[len(samples) // 2]
        ink = sum(abs(v - glass) >= 70 for v in samples)
        require(ink >= 10, f"Keyboard accessory control {button + 1} has no visible label or arrow")

    # Native keycaps are brighter than the gutters in both system appearances.
    # Look for the repeated key-width fills, independently on each scanline. This
    # follows the actual system keyboard without assuming QWERTY row coordinates.
    def letter_row(y):
        samples = [luma(x, y) for x in range(left, right)]
        ranked = sorted(samples)
        gutter, cap = ranked[len(ranked) // 25], ranked[len(ranked) * 2 // 3]
        if cap - gutter < 15:
            return False
        threshold = (gutter + cap) / 2
        widths = [sum(1 for _ in run) for filled, run in groupby(samples, lambda v: v >= threshold) if filled]
        keys = [w for w in widths if len(samples) * 0.026 <= w <= len(samples) * 0.16]
        return len(keys) >= 6 and sum(keys) >= len(samples) * 0.42

    # Require sustained keycaps in three vertically separate bands. Spacing scales
    # with the available keyboard height on a compact landscape keyboard.
    body = round(top + accessory)
    bands = []
    for filled, lines in groupby(range(body, int(height)), key=letter_row):
        if filled:
            lines = list(lines)
            if len(lines) >= 4:
                center = (lines[0] + lines[-1]) / 2
                if not bands or center - bands[-1] >= (height - body) * 0.09:
                    bands.append(center)
    require(len(bands) >= 3, f"Expected three native letter-key rows below the accessory, found {len(bands)}")
