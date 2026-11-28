#!/usr/bin/env python3
"""Run one Mac UI test against the packaged end-to-end test app. `links` opens the links test's links with
⌘-clicks, tooltips and menus in both appearances. `voiceover` has VoiceOver read a known row, turning it
on for the test. Both drive this Mac's pointer and keyboard."""
import argparse
import os
from pathlib import Path
import sys
import tempfile

# Runners in mac/ and iphone/ import their modules from Tests/E2E.
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import harness

TESTS = {"links": "MacLinkTests", "voiceover": "MacVoiceOverTests"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("test", choices=TESTS)
    parser.add_argument("--output", required=True, type=Path, help="A new or empty directory for captures and logs.")
    parser.add_argument("--build-only", action="store_true", help="Compile the test without driving the end-to-end test app.")
    args = parser.parse_args()
    os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        parser.error("Use an empty output directory.")
    harness.report_failures(out)
    with tempfile.TemporaryDirectory(prefix="thrush-mac-ui-test-") as directory:
        work = Path(directory)
        plan = harness.build_test_runner(work, out, harness.HERE / "UITests" / (TESTS[args.test] + ".swift"), mac=True)
        if args.build_only:
            return
        bundle = harness.mac_app(out)
        result = work / "result.xcresult"
        with harness.mock_server(out) as endpoint:
            harness.configure(plan, THRUSH_E2E_APP=str(bundle), THRUSH_CAPTURE_ENDPOINT=endpoint)
            try:
                harness.run_logged(["xcodebuild", "test-without-building", "-xctestrun", plan,
                                  "-destination", "platform=macOS", "-parallel-testing-enabled", "NO",
                                  "-resultBundlePath", result], out / (args.test + ".log"), 600)
            finally:
                if result.exists():
                    harness.export_attachments(result, out, work, ())
    print(f"{TESTS[args.test]} passed.")


if __name__ == "__main__":
    main()
