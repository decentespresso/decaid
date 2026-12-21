"""Contract for the packaged macOS native dependency smoke gate.

The release workflow mounts the notarized DMG, re-verifies its signature and
ticket, copies ``Decaid.app`` from the mount into a fresh runner temp directory
and runs ``scripts/verify_macos_app_smoke.py`` on that copy. The checks below
run the helper against fake application bundles and execute the workflow's own
``run:`` block against stubbed macOS commands, so the gate cannot drift away
from what a release actually runs. Everything is stdlib-only and needs no
macOS host, signing identity or serial hardware.
"""

import json
import os
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RELEASE_WORKFLOW = ROOT / ".github" / "workflows" / "release.yml"
PR_CHECKS_WORKFLOW = ROOT / ".github" / "workflows" / "pr-checks.yml"
HELPER = ROOT / "scripts" / "verify_macos_app_smoke.py"

SMOKE_STEP = "Verify DMG contents, signature, and launch"
METADATA_TAG = "${{ needs.release-metadata.outputs.tag }}"
TAG = "v0.9.4"
SMOKE_ARGUMENTS = ["--check-native-dependencies", "--print-storage-paths"]
STORAGE_KEYS = ("support", "hive", "drift", "logs", "plugins", "webUi", "temp")
FRAMEWORK_RELATIVE = "flutter-libserialport.framework/flutter-libserialport"

FAKE_BINARY = '''#!/usr/bin/env python3
import json
import os
import sys
import time

mode = os.environ.get("FAKE_APP_MODE", "pass")
record = os.environ.get("FAKE_APP_RECORD")
if record:
    with open(record, "w", encoding="utf-8") as handle:
        json.dump(
            {
                "argv": sys.argv[1:],
                "executable": sys.argv[0],
                "libserialport_path": os.environ.get("LIBSERIALPORT_PATH"),
            },
            handle,
        )
if mode == "pass":
    print("Native dependency check passed: 0 serial port(s) enumerated")
    for key in ("support", "hive", "drift", "logs", "plugins", "webUi", "temp"):
        print("{}: /tmp/decaid/{}".format(key, key))
    sys.exit(0)
if mode == "fail":
    print("Native dependency check failed: serial enumeration failed: test failure")
    sys.exit(1)
if mode == "no-marker":
    print("Decaid started")
    sys.exit(0)
if mode == "no-storage":
    print("Native dependency check passed: 0 serial port(s) enumerated")
    sys.exit(0)
if mode == "sleep":
    time.sleep(10)
    sys.exit(0)
sys.exit("unknown FAKE_APP_MODE: {}".format(mode))
'''

HDIUTIL_STUB = '''#!/usr/bin/env bash
set -euo pipefail
printf 'hdiutil %s\\n' "$*" >> "$FAKE_CALLS"
if [ "${1:-}" = "attach" ]; then
  mount=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -mountpoint) mount="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  mkdir -p "$mount"
  cp -R "$FAKE_DMG_STAGE/Decaid.app" "$mount/"
  ln -s /Applications "$mount/Applications"
fi
'''

RECORDING_STUB = '''#!/usr/bin/env bash
set -euo pipefail
printf '{name} %s\\n' "$*" >> "$FAKE_CALLS"
'''


def step_run_script(text, step_name):
    """Return the dedented ``run:`` block of the named workflow step."""
    lines = text.splitlines()
    marker = "- name: {}".format(step_name)
    start = next(
        index for index, line in enumerate(lines) if line.strip() == marker
    )
    run_index = next(
        index
        for index in range(start, len(lines))
        if lines[index].strip() == "run: |"
    )
    run_indent = len(lines[run_index]) - len(lines[run_index].lstrip())
    body = []
    for line in lines[run_index + 1 :]:
        indented = len(line) - len(line.lstrip())
        if line.strip() and indented <= run_indent:
            break
        body.append(line)
    return textwrap.dedent("\n".join(body)) + "\n"


def render(script):
    """Substitute the release tag GitHub would resolve before running."""
    rendered = script.replace(METADATA_TAG, TAG)
    if "${{" in rendered:
        raise AssertionError(
            "unresolved workflow expression in snippet:\n{}".format(rendered)
        )
    return rendered


def build_app(directory, with_framework=True):
    """Create a fake ``Decaid.app`` in the packaged bundle layout."""
    app = Path(directory) / "Decaid.app"
    macos = app / "Contents" / "MacOS"
    macos.mkdir(parents=True)
    executable = macos / "Decaid"
    executable.write_text(FAKE_BINARY)
    executable.chmod(0o755)
    frameworks = app / "Contents" / "Frameworks"
    frameworks.mkdir(parents=True)
    if with_framework:
        framework = frameworks / FRAMEWORK_RELATIVE
        framework.parent.mkdir(parents=True)
        framework.write_text("fake bundled library")
    return app


class PackagedSmokeHelperTest(unittest.TestCase):
    """The helper's verdict on a fake packaged application bundle."""

    def run_helper(self, app, environment=None, arguments=()):
        env = dict(os.environ)
        env.pop("LIBSERIALPORT_PATH", None)
        env.update(environment or {})
        return subprocess.run(
            [sys.executable, str(HELPER), str(app), *arguments],
            capture_output=True,
            text=True,
            env=env,
        )

    def test_passes_on_the_packaged_bundle_with_the_smoke_flags(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            record = Path(directory) / "record.json"
            result = self.run_helper(
                app,
                {
                    "FAKE_APP_MODE": "pass",
                    "FAKE_APP_RECORD": str(record),
                    "LIBSERIALPORT_PATH": "/opt/homebrew/lib/libserialport.dylib",
                },
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Native dependency check passed", result.stdout)
            payload = json.loads(record.read_text())
            self.assertEqual(payload["argv"], SMOKE_ARGUMENTS)
            self.assertEqual(
                payload["executable"],
                str(app / "Contents" / "MacOS" / "Decaid"),
            )
            self.assertIsNone(
                payload["libserialport_path"],
                "the inherited LIBSERIALPORT_PATH override must be unset",
            )

    def test_fails_when_the_binary_reports_a_native_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            result = self.run_helper(
                app,
                {
                    "FAKE_APP_MODE": "fail",
                    "FAKE_APP_RECORD": str(Path(directory) / "record.json"),
                },
            )
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("exited with status 1", result.stderr)
            self.assertIn("Native dependency check failed", result.stdout)

    def test_fails_when_the_success_line_is_missing(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            result = self.run_helper(
                app,
                {
                    "FAKE_APP_MODE": "no-marker",
                    "FAKE_APP_RECORD": str(Path(directory) / "record.json"),
                },
            )
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("Native dependency check passed:", result.stderr)

    def test_fails_when_the_storage_paths_are_missing(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            result = self.run_helper(
                app,
                {
                    "FAKE_APP_MODE": "no-storage",
                    "FAKE_APP_RECORD": str(Path(directory) / "record.json"),
                },
            )
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("support", result.stderr)

    def test_fails_when_the_binary_exceeds_the_timeout(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            started = time.monotonic()
            result = self.run_helper(
                app,
                {
                    "FAKE_APP_MODE": "sleep",
                    "FAKE_APP_RECORD": str(Path(directory) / "record.json"),
                },
                arguments=("--timeout", "1"),
            )
            elapsed = time.monotonic() - started
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("timed out after 1", result.stderr)
            self.assertLess(elapsed, 9, "the helper must bound the run")

    def test_fails_without_launching_when_the_bundled_framework_is_missing(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory, with_framework=False)
            record = Path(directory) / "record.json"
            result = self.run_helper(
                app,
                {"FAKE_APP_MODE": "pass", "FAKE_APP_RECORD": str(record)},
            )
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn(FRAMEWORK_RELATIVE, result.stderr)
            self.assertFalse(
                record.exists(),
                "a bundle without a supported framework must not be launched",
            )

    def test_fails_when_the_binary_is_missing(self):
        with tempfile.TemporaryDirectory() as directory:
            app = build_app(directory)
            (app / "Contents" / "MacOS" / "Decaid").unlink()
            result = self.run_helper(app, {"FAKE_APP_MODE": "pass"})
            self.assertEqual(result.returncode, 1, result.stdout)
            self.assertIn("Decaid", result.stderr)


class ReleaseWorkflowSmokeStepTest(unittest.TestCase):
    """The real ``run:`` block, executed against stubbed macOS commands."""

    def setUp(self):
        self.step = render(step_run_script(RELEASE_WORKFLOW.read_text(), SMOKE_STEP))

    def prepare(self, directory, with_framework=True):
        case = Path(directory)
        stage = case / "stage"
        build_app(stage, with_framework=with_framework)
        bin_dir = case / "bin"
        bin_dir.mkdir()
        for name, body in (
            ("hdiutil", HDIUTIL_STUB),
            ("spctl", RECORDING_STUB.format(name="spctl")),
            ("xcrun", RECORDING_STUB.format(name="xcrun")),
        ):
            path = bin_dir / name
            path.write_text(body)
            path.chmod(0o755)
        scripts = case / "scripts"
        scripts.mkdir()
        (scripts / "verify_macos_signature.sh").write_text(
            RECORDING_STUB.format(name="verify-signature")
        )
        (scripts / "verify_macos_signature.sh").chmod(0o755)
        (scripts / HELPER.name).write_text(HELPER.read_text())
        dmg = case / "decaid-macos-{}.dmg".format(TAG)
        dmg.write_text("fake disk image")
        runner_temp = case / "runner-temp"
        runner_temp.mkdir()
        calls = case / "calls.txt"
        calls.touch()
        return case, stage, runner_temp, calls

    def run_step(self, case, stage, runner_temp, calls, mode="pass"):
        record = case / "app-record.json"
        env = dict(os.environ)
        env.pop("LIBSERIALPORT_PATH", None)
        env.update(
            {
                "PATH": "{}{}{}".format(
                    case / "bin", os.pathsep, env.get("PATH", "")
                ),
                "RUNNER_TEMP": str(runner_temp),
                "FAKE_CALLS": str(calls),
                "FAKE_DMG_STAGE": str(stage),
                "FAKE_APP_MODE": mode,
                "FAKE_APP_RECORD": str(record),
            }
        )
        result = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", self.step],
            capture_output=True,
            text=True,
            cwd=case,
            env=env,
        )
        return result, record

    def test_signs_then_smokes_the_copy_taken_from_the_mount(self):
        with tempfile.TemporaryDirectory() as directory:
            case, stage, runner_temp, calls = self.prepare(directory)
            result, record = self.run_step(case, stage, runner_temp, calls)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Native dependency check passed", result.stdout)
            mount = runner_temp / "dmg-mount"
            payload = json.loads(record.read_text())
            expected_executable = (
                runner_temp / "Applications" / "Decaid.app" / "Contents" / "MacOS" / "Decaid"
            )
            self.assertEqual(payload["executable"], str(expected_executable))
            self.assertEqual(payload["argv"], SMOKE_ARGUMENTS)
            logged = calls.read_text()
            self.assertIn("hdiutil attach", logged)
            self.assertIn(
                "verify-signature {}/Decaid.app XLS3XF57J8 1".format(mount),
                logged,
            )
            self.assertIn("spctl --assess --type open", logged)
            self.assertIn("xcrun stapler validate", logged)
            self.assertIn("hdiutil detach", logged)
            self.assertLess(
                logged.index("verify-signature"),
                logged.index("hdiutil detach"),
            )
            self.assertNotIn("build/macos", self.step)

    def test_fails_the_job_when_the_smoke_reports_a_native_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            case, stage, runner_temp, calls = self.prepare(directory)
            result, _ = self.run_step(
                case, stage, runner_temp, calls, mode="fail"
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Native dependency check failed", result.stdout)
            self.assertIn("verify-signature", calls.read_text())

    def test_fails_before_launch_when_the_packaged_framework_is_missing(self):
        with tempfile.TemporaryDirectory() as directory:
            case, stage, runner_temp, calls = self.prepare(
                directory, with_framework=False
            )
            result, record = self.run_step(case, stage, runner_temp, calls)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(FRAMEWORK_RELATIVE, result.stderr)
            self.assertFalse(record.exists())

    def test_retains_the_signature_and_notary_checks(self):
        for expected in (
            'test -d "$MOUNT/Decaid.app"',
            'test -L "$MOUNT/Applications"',
            'scripts/verify_macos_signature.sh "$MOUNT/Decaid.app" XLS3XF57J8 1',
            'spctl --assess --type open --context context:primary-signature '
            '--verbose=4 "$DMG"',
            'xcrun stapler validate "$DMG"',
            'cp -R "$MOUNT/Decaid.app" "$RUNNER_TEMP/Applications/"',
        ):
            self.assertTrue(expected in self.step, expected)

    def test_helper_runs_the_storage_path_flag_with_the_smoke_flag(self):
        helper = HELPER.read_text()
        self.assertTrue(
            '"--check-native-dependencies"' in helper,
            "the helper must pass --check-native-dependencies",
        )
        self.assertTrue(
            '"--print-storage-paths"' in helper,
            "the helper must keep the --print-storage-paths check",
        )

    def test_release_workflow_never_supplies_a_library_override(self):
        self.assertTrue(
            "LIBSERIALPORT_PATH" not in RELEASE_WORKFLOW.read_text(),
            "release.yml must not supply a libserialport override",
        )

    def test_pr_checks_tools_job_runs_this_suite(self):
        self.assertTrue(
            "python3 -m unittest tool/ci/test_release_macos_smoke.py"
            in PR_CHECKS_WORKFLOW.read_text(),
            "the tools job must run this suite",
        )


if __name__ == "__main__":
    unittest.main()
