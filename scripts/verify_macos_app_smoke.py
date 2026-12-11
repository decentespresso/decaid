#!/usr/bin/env python3
"""Smoke-test a packaged, signed and notarized macOS Decaid application bundle.

The release workflow mounts the notarized DMG, re-verifies its signature and
ticket, copies ``Decaid.app`` from that mount into a fresh runner temp
directory, and runs this helper on the copy. The helper:

1. requires the packaged executable and one of the bundled serial frameworks
   that the pinned resolver looks for, so a bundle that would silently fall back
   to a host standalone library fails instead of passing;
2. removes any inherited ``LIBSERIALPORT_PATH`` so the run reports on the
   library the artifact ships;
3. runs ``Decaid --check-native-dependencies --print-storage-paths`` with a
   bounded timeout;
4. requires exit status 0, the smoke's ``Native dependency check passed:`` line,
   and the storage-path lines that keep the existing launch check.

Zero serial ports is a pass. A missing library, a refused plugin admission or a
failed enumeration is not: those exit nonzero and fail the job.
"""

import argparse
import os
import platform
import subprocess
import sys
from pathlib import Path

SUCCESS_MARKER = "Native dependency check passed:"
SMOKE_ARGUMENTS = ("--check-native-dependencies", "--print-storage-paths")
STORAGE_PATH_KEYS = ("support", "hive", "drift", "logs", "plugins", "webUi", "temp")
OVERRIDE_VARIABLE = "LIBSERIALPORT_PATH"
BUNDLED_FRAMEWORKS = (
    "flutter-libserialport.framework/flutter-libserialport",
    "libserialport.framework/libserialport",
)
EXECUTABLE_RELATIVE = "Contents/MacOS/Decaid"
DEFAULT_TIMEOUT_SECONDS = 120


class SmokeFailure(Exception):
    pass


def smoke_executable(app):
    executable = app / EXECUTABLE_RELATIVE
    if not executable.is_file():
        raise SmokeFailure(f"{executable} is missing from the application bundle")
    if not os.access(executable, os.X_OK):
        raise SmokeFailure(f"{executable} is not executable")
    return executable


def bundled_framework(app):
    for relative in BUNDLED_FRAMEWORKS:
        candidate = app / "Contents" / "Frameworks" / relative
        if candidate.is_file() and candidate.stat().st_size > 0:
            return relative
    raise SmokeFailure(
        "no supported bundled serial framework found in "
        f"{app / 'Contents' / 'Frameworks'}; expected one of "
        f"{', '.join(BUNDLED_FRAMEWORKS)}. A packaged application must carry "
        "its own framework: the host standalone library is not accepted."
    )


def child_environment(environment):
    stripped = dict(environment)
    removed = stripped.pop(OVERRIDE_VARIABLE, None)
    return stripped, removed


def run_smoke(executable, environment, timeout):
    try:
        completed = subprocess.run(
            [str(executable), *SMOKE_ARGUMENTS],
            capture_output=True,
            text=True,
            errors="replace",
            env=environment,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as expired:
        raise SmokeFailure(f"{executable} timed out after {timeout:g}s") from expired
    except OSError as error:
        raise SmokeFailure(f"{executable} could not be launched: {error}") from error
    return completed


def validate(completed, executable):
    if completed.returncode != 0:
        raise SmokeFailure(f"{executable} exited with status {completed.returncode}")
    lines = completed.stdout.splitlines()
    success = next((line for line in lines if line.startswith(SUCCESS_MARKER)), None)
    if success is None:
        raise SmokeFailure(f"stdout is missing the {SUCCESS_MARKER!r} success line")
    missing = [
        key
        for key in STORAGE_PATH_KEYS
        if not any(line.startswith(f"{key}: ") for line in lines)
    ]
    if missing:
        raise SmokeFailure(
            "stdout is missing the --print-storage-paths lines for "
            f"{', '.join(missing)}"
        )
    return success


def verify(app, environment, timeout):
    if not app.is_dir():
        raise SmokeFailure(f"{app} is not an application bundle directory")
    executable = smoke_executable(app)
    framework = bundled_framework(app)
    child_env, removed_override = child_environment(environment)
    if removed_override is not None:
        print(
            f"notice: unset inherited {OVERRIDE_VARIABLE} for the smoke run",
            file=sys.stderr,
        )
    print(f"host architecture: {platform.machine()}")
    print(f"bundled framework: Contents/Frameworks/{framework}")
    print(f"running: {executable} {' '.join(SMOKE_ARGUMENTS)}")
    completed = run_smoke(executable, child_env, timeout)
    for part in (completed.stdout, completed.stderr):
        if part:
            print(part, end="" if part.endswith("\n") else "\n")
    success = validate(completed, executable)
    print(f"OK: {success}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("app", type=Path, help="path to the packaged Decaid.app")
    parser.add_argument(
        "--timeout",
        type=float,
        default=DEFAULT_TIMEOUT_SECONDS,
        help=(
            "seconds before the smoke run is killed "
            f"(default {DEFAULT_TIMEOUT_SECONDS})"
        ),
    )
    args = parser.parse_args(argv)
    try:
        verify(args.app, os.environ, args.timeout)
    except SmokeFailure as failure:
        print(f"FAIL: {failure}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
