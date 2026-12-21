#!/usr/bin/env python3

import contextlib
import dataclasses
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import fetch_auto_flow_cal_plugin as fetch


CANONICAL_URL = (
    "https://github.com/decentespresso/decaid-de1-autocal-plugin/releases/download/"
    "v2.1.1/auto-flow-cal-v2.1.1.zip"
)
ROOT_ENTRY = "auto-flow-cal.reaplugin/"
MANIFEST_ENTRY = "auto-flow-cal.reaplugin/manifest.json"
PLUGIN_ENTRY = "auto-flow-cal.reaplugin/plugin.js"
REVIEWED_PERMISSIONS = [
    "log",
    "api",
    "emit",
    "pluginStorage",
    "events.workflow",
    "events.shots",
    "events.machine",
]
PLUGIN_JS = b"function createPlugin() { return {}; }\n"


def manifest(**overrides):
    value = {
        "id": "auto-flow-cal.reaplugin",
        "name": "Auto Flow Calibration",
        "author": "Decent",
        "description": "Review calibration changes before applying them.",
        "version": "2.1.1",
        "apiVersion": 1,
        "permissions": list(REVIEWED_PERMISSIONS),
        "settings": {
            "Enabled": {
                "type": "boolean",
                "label": "Enable flow calibration",
                "default": False,
            }
        },
        "api": [],
    }
    value.update(overrides)
    return value


def entry(name, data, mode=0o100644):
    info = zipfile.ZipInfo(name, date_time=(2026, 12, 11, 12, 39, 46))
    info.create_system = 3
    info.external_attr = mode << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    return info, data


def default_entries(manifest_value=None, plugin_js=PLUGIN_JS):
    if manifest_value is None:
        manifest_value = manifest()
    if isinstance(manifest_value, bytes):
        manifest_bytes = manifest_value
    elif isinstance(manifest_value, str):
        manifest_bytes = manifest_value.encode("utf-8")
    else:
        manifest_bytes = json.dumps(manifest_value).encode("utf-8")
    return [
        entry(MANIFEST_ENTRY, manifest_bytes),
        entry(PLUGIN_ENTRY, plugin_js),
    ]


def write_archive(path, entries=None, with_root=True):
    path = Path(path)
    if entries is None:
        entries = default_entries()
    with zipfile.ZipFile(path, "w") as archive:
        if with_root:
            archive.writestr(entry(ROOT_ENTRY, b"", 0o040755)[0], b"")
        for info, data in entries:
            archive.writestr(info, data)
    return path


def pin_for(archive_path, **changes):
    sha = hashlib.sha256(Path(archive_path).read_bytes()).hexdigest()
    return dataclasses.replace(fetch.PINNED_RELEASE, sha256=sha, **changes)


def completed(returncode=0, stderr=""):
    return subprocess.CompletedProcess([], returncode, stdout="", stderr=stderr)


class FetchAutoFlowCalPluginTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.plugins = self.root / "assets/plugins"
        self.archive = self.root / "auto-flow-cal-v2.1.1.zip"
        write_archive(self.archive)

    def install(self, archive=None, pin=None, plugins=None):
        archive = Path(archive or self.archive)
        return fetch.install_archive(
            archive,
            self.plugins if plugins is None else plugins,
            pin_for(archive) if pin is None else pin,
        )

    def snapshot(self, directory):
        directory = Path(directory)
        if not directory.exists():
            return {}
        return {
            path.relative_to(directory).as_posix(): path.read_bytes()
            for path in sorted(directory.rglob("*"))
            if path.is_file()
        }

    def test_release_pin_is_canonical_and_not_overridable(self):
        self.assertEqual(fetch.PINNED_RELEASE.repository, "decentespresso/decaid-de1-autocal-plugin")
        self.assertEqual(fetch.PINNED_RELEASE.tag, "v2.1.1")
        self.assertEqual(fetch.PINNED_RELEASE.asset, "auto-flow-cal-v2.1.1.zip")
        self.assertEqual(
            fetch.PINNED_RELEASE.sha256,
            "5df3c73284f4a7220a13b536824033682316dd725b6a3076fdc28f6932146b39",
        )
        self.assertEqual(fetch.PINNED_RELEASE.plugin_id, "auto-flow-cal.reaplugin")
        self.assertEqual(fetch.PINNED_RELEASE.version, "2.1.1")
        self.assertEqual(fetch.PINNED_RELEASE.api_version, 1)
        self.assertEqual(list(fetch.PINNED_RELEASE.permissions), REVIEWED_PERMISSIONS)
        environment = {
            "AUTO_FLOW_CAL_REPO": "fork/auto-flow-cal",
            "AUTO_FLOW_CAL_VERSION": "latest",
            "AUTO_FLOW_CAL_ASSET": "auto-flow-cal-latest.zip",
            "AUTO_FLOW_CAL_SHA256": "0" * 64,
            "DYE2_VERSION": "v9.9.9",
        }
        with mock.patch.dict(os.environ, environment):
            self.assertEqual(fetch.resolve_release(), fetch.PINNED_RELEASE)
        self.assertEqual(fetch.release_url(fetch.PINNED_RELEASE), CANONICAL_URL)
        for bad in (
            dataclasses.replace(fetch.PINNED_RELEASE, repository="fork/repo"),
            dataclasses.replace(fetch.PINNED_RELEASE, tag="latest"),
            dataclasses.replace(fetch.PINNED_RELEASE, asset="auto-flow-cal-latest.zip"),
            dataclasses.replace(fetch.PINNED_RELEASE, plugin_id="other.reaplugin"),
            dataclasses.replace(fetch.PINNED_RELEASE, version="2.1.0"),
            dataclasses.replace(fetch.PINNED_RELEASE, api_version=2),
            dataclasses.replace(fetch.PINNED_RELEASE, permissions=("log", "api")),
            dataclasses.replace(fetch.PINNED_RELEASE, sha256="0" * 63),
        ):
            with self.subTest(bad=bad), self.assertRaisesRegex(fetch.FetchError, "reviewed|SHA-256"):
                fetch.release_url(bad)
        for options in (["--repo", "fork/repo"], ["--version", "latest"], ["--sha256", "0" * 64]):
            with self.subTest(options=options), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    fetch.main(options)

    def test_download_and_checksum_failures_leave_no_plugin(self):
        self.assertFalse(self.plugins.exists())
        recorded = []

        def runner(argv, **kwargs):
            recorded.append(list(argv))
            Path(argv[argv.index("--output") + 1]).write_bytes(b"tampered release bytes")
            return completed()

        with mock.patch.dict(
            os.environ, {"AUTO_FLOW_CAL_REPO": "fork/repo", "AUTO_FLOW_CAL_SHA256": "0" * 64}
        ):
            with self.assertRaisesRegex(fetch.FetchError, "checksum mismatch"):
                fetch.main([], plugins_dir=self.plugins, runner=runner)
        self.assertEqual(len(recorded), 1)
        argv = recorded[0]
        self.assertEqual(argv[0], "curl")
        self.assertIn(CANONICAL_URL, argv)
        self.assertIn("--proto", argv)
        self.assertFalse(any("fork" in value or "latest" in value for value in argv))
        self.assertFalse(self.plugins.exists())

        destination = self.root / "download/auto-flow-cal-v2.1.1.zip"
        destination.parent.mkdir()
        cases = [
            (
                "http error",
                lambda argv, **kwargs: (
                    Path(argv[argv.index("--output") + 1]).write_bytes(b"partial bytes"),
                    completed(22, "curl: (22) 404"),
                )[1],
                "download failed",
            ),
            ("empty output", lambda argv, **kwargs: completed(), "no asset"),
            ("missing curl", lambda argv, **kwargs: (_ for _ in ()).throw(FileNotFoundError("curl")), "cannot run curl"),
            (
                "timeout",
                lambda argv, **kwargs: (_ for _ in ()).throw(subprocess.TimeoutExpired(argv, 1)),
                "timed out",
            ),
        ]
        for name, failing_runner, diagnostic in cases:
            with self.subTest(name=name), self.assertRaisesRegex(fetch.FetchError, diagnostic):
                fetch.download_release(CANONICAL_URL, destination, runner=failing_runner)
            self.assertFalse(destination.exists())

        archive_bytes = self.archive.read_bytes()
        pin = pin_for(self.archive)

        def good_runner(argv, **kwargs):
            Path(argv[argv.index("--output") + 1]).write_bytes(archive_bytes)
            return completed()

        fetch._download_and_install(self.plugins, pin, runner=good_runner)
        self.assertEqual(
            (self.plugins / "auto-flow-cal.reaplugin/plugin.js").read_bytes(), PLUGIN_JS
        )

    def test_archive_validation_accepts_only_the_reviewed_package(self):
        self.install()
        destination = self.plugins / "auto-flow-cal.reaplugin"
        self.assertEqual(
            sorted(path.name for path in destination.iterdir()),
            ["manifest.json", "plugin.js"],
        )
        self.assertEqual((destination / "plugin.js").read_bytes(), PLUGIN_JS)
        installed_manifest = json.loads(
            (destination / "manifest.json").read_text(encoding="utf-8")
        )
        self.assertEqual(installed_manifest["version"], "2.1.1")
        self.assertEqual(installed_manifest["permissions"], REVIEWED_PERMISSIONS)
        self.assertIs(installed_manifest["settings"]["Enabled"]["default"], False)

        valid = default_entries()
        manifest_entry, plugin_entry = valid
        cases = [
            ("missing manifest", [plugin_entry], "missing auto-flow-cal.reaplugin/manifest.json"),
            ("missing plugin", [manifest_entry], "missing auto-flow-cal.reaplugin/plugin.js"),
            ("extra file", valid + [entry("auto-flow-cal.reaplugin/extra.js", b"x")], "unexpected archive entry"),
            ("extra sibling", valid + [entry("other.reaplugin/manifest.json", b"x")], "unexpected archive entry"),
            ("traversal", valid + [entry("../outside/pwned", b"x")], "unsafe archive entry"),
            ("absolute path", valid + [entry("/tmp/pwned", b"x")], "unsafe archive entry"),
            ("backslash path", valid + [entry("auto-flow-cal.reaplugin\\..\\pwned", b"x")], "unsafe archive entry"),
            ("symlink", [manifest_entry, entry(PLUGIN_ENTRY, b"manifest.json", 0o120777)], "symlink"),
            ("non-regular", [manifest_entry, entry(PLUGIN_ENTRY, b"x", 0o010644)], "non-regular"),
            ("duplicate entry", [manifest_entry, manifest_entry, plugin_entry], "duplicate"),
            ("regular root", [entry(ROOT_ENTRY, b"", 0o100644)] + valid, "not a directory"),
            ("malformed json", default_entries(b"{not json"), "manifest"),
            ("non-object manifest", default_entries(b"[]"), "manifest"),
            ("wrong id", default_entries(manifest(id="other.reaplugin")), "id"),
            ("wrong version", default_entries(manifest(version="2.1.0")), "version"),
            ("wrong api", default_entries(manifest(apiVersion=2)), "apiVersion"),
            ("boolean api", default_entries(manifest(apiVersion=True)), "apiVersion"),
            ("missing permission", default_entries(manifest(permissions=REVIEWED_PERMISSIONS[:-1])), "permissions"),
            ("extra permission", default_entries(manifest(permissions=REVIEWED_PERMISSIONS + ["proxy.decent_api.write"])), "permissions"),
            ("duplicate permission", default_entries(manifest(permissions=REVIEWED_PERMISSIONS + ["api"])), "permissions"),
            ("missing settings", default_entries(manifest(settings=None)), "settings"),
            (
                "enabled defaults true",
                default_entries(
                    manifest(settings={"Enabled": {"type": "boolean", "default": True}})
                ),
                "Enabled",
            ),
            (
                "enabled wrong type",
                default_entries(manifest(settings={"Enabled": {"type": "string", "default": "false"}})),
                "Enabled",
            ),
            ("empty plugin", default_entries(plugin_js=b""), "plugin.js"),
            ("missing entry point", default_entries(plugin_js=b"console.log('x')\n"), "createPlugin"),
            ("oversized manifest", default_entries(b" " * (fetch.MAX_MANIFEST_BYTES + 1)), "too large"),
        ]
        for index, (name, entries, diagnostic) in enumerate(cases):
            with self.subTest(name=name):
                archive = self.root / f"case-{index}.zip"
                destination_root = self.root / f"negative-{index}"
                write_archive(archive, entries, with_root=name != "regular root")
                with self.assertRaisesRegex(fetch.FetchError, diagnostic):
                    self.install(archive, plugins=destination_root)
                self.assertFalse((destination_root / "auto-flow-cal.reaplugin").exists())

        corrupt = self.root / "corrupt.zip"
        corrupt.write_bytes(b"this is not a zip archive")
        with self.assertRaisesRegex(fetch.FetchError, "checksum mismatch"):
            fetch.install_archive(
                corrupt, self.plugins, dataclasses.replace(fetch.PINNED_RELEASE, sha256="0" * 64)
            )
        with self.assertRaisesRegex(fetch.FetchError, "malformed archive"):
            fetch.install_archive(corrupt, self.plugins, pin_for(corrupt))
        with self.assertRaisesRegex(fetch.FetchError, "cannot read archive"):
            fetch.install_archive(
                self.root / "missing.zip", self.plugins, pin_for(self.archive)
            )

    def test_staging_and_promotion_preserve_existing_assets_on_failure(self):
        existing = self.plugins / "auto-flow-cal.reaplugin"
        existing.mkdir(parents=True)
        (existing / "manifest.json").write_bytes(b'{"version":"2.1.0"}')
        (existing / "plugin.js").write_bytes(b"old plugin")
        (existing / "stale.txt").write_bytes(b"stale")
        sibling = self.plugins / "dye2.reaplugin"
        sibling.mkdir()
        (sibling / "plugin.js").write_bytes(b"dye2")
        before = self.snapshot(self.plugins)

        bad = self.root / "bad-manifest.zip"
        write_archive(
            bad,
            default_entries(manifest(permissions=REVIEWED_PERMISSIONS + ["log2"])),
        )
        with self.assertRaisesRegex(fetch.FetchError, "permissions"):
            self.install(bad)
        self.assertEqual(self.snapshot(self.plugins), before)
        self.assertEqual(
            [path.name for path in self.plugins.iterdir() if path.name.startswith(".auto-flow-cal-")],
            [],
        )

        self.install()
        self.assertEqual(
            sorted(path.name for path in existing.iterdir()),
            ["manifest.json", "plugin.js"],
        )
        self.assertEqual(self.snapshot(sibling), {"plugin.js": b"dye2"})

        (existing / "plugin.js").write_bytes(b"old plugin")
        pin = pin_for(self.archive)
        manifest_bytes, plugin_bytes = fetch.validate_archive(self.archive, pin)
        staging = fetch.stage_package(self.plugins, manifest_bytes, plugin_bytes)
        self.assertEqual(staging.parent.resolve(), self.plugins.resolve())
        renames = []
        real_rename = os.rename

        def failing_rename(source, target):
            renames.append((Path(source), Path(target)))
            if Path(source) == staging and Path(target) == existing:
                raise OSError("simulated promote failure")
            return real_rename(source, target)

        with self.assertRaisesRegex(OSError, "simulated promote failure"):
            fetch.promote_package(staging, existing, rename=failing_rename)
        self.assertEqual(len(renames), 3)
        self.assertEqual((existing / "plugin.js").read_bytes(), b"old plugin")
        self.assertEqual(
            [path.name for path in self.plugins.iterdir() if path.name.startswith(".auto-flow-cal-")],
            [staging.name],
        )
        shutil.rmtree(staging)

        file_destination = self.plugins / "not-a-directory"
        file_destination.write_bytes(b"unrelated")
        staging = fetch.stage_package(self.plugins, manifest_bytes, plugin_bytes)
        with self.assertRaisesRegex(fetch.FetchError, "not a regular directory"):
            fetch.promote_package(staging, file_destination)
        self.assertEqual(file_destination.read_bytes(), b"unrelated")
        shutil.rmtree(staging)

    def test_ignored_assets_and_build_entrypoints(self):
        for path in (
            "assets/plugins/auto-flow-cal.reaplugin/manifest.json",
            "assets/plugins/auto-flow-cal.reaplugin/plugin.js",
            "assets/plugins/.auto-flow-cal-staging-abc123/manifest.json",
            "assets/plugins/.auto-flow-cal-previous-abc123/auto-flow-cal.reaplugin/manifest.json",
        ):
            with self.subTest(path=path):
                result = subprocess.run(
                    ["git", "-C", str(ROOT), "check-ignore", "--no-index", "-q", path],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
        result = subprocess.run(
            [
                "git",
                "-C",
                str(ROOT),
                "check-ignore",
                "--no-index",
                "-q",
                "assets/plugins/.auto-flow-cal-other/manifest.json",
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(result.returncode, 0)

        wrapper = (ROOT / "flutter_with_commit.sh").read_text(encoding="utf-8")
        self.assertIn("scripts/fetch_auto_flow_cal_plugin.py", wrapper)
        self.assertLess(
            wrapper.index("scripts/fetch_auto_flow_cal_plugin.py"),
            wrapper.index('if [ "$COMMAND" = "build" ]'),
        )
        checks = (ROOT / ".github/workflows/pr-checks.yml").read_text(encoding="utf-8")
        self.assertEqual(checks.count("python3 scripts/fetch_auto_flow_cal_plugin.py"), 5)
        self.assertEqual(
            checks.count(
                "./scripts/fetch_dcamp_plugin.sh\n"
                "          python3 scripts/fetch_auto_flow_cal_plugin.py"
            ),
            5,
        )
        self.assertIn("python3 tool/ci/fetch_auto_flow_cal_plugin_test.py", checks)
        self.assertIn("assets/plugins/auto-flow-cal.reaplugin/", (ROOT / "pubspec.yaml").read_text(encoding="utf-8"))
        self.assertIn("assets/plugins/auto-flow-cal.reaplugin/", (ROOT / ".gitignore").read_text(encoding="utf-8"))
        self.assertIn("python3", (ROOT / "Dockerfile").read_text(encoding="utf-8"))
        self.assertIn(
            '"auto-flow-cal.reaplugin"',
            (ROOT / "tool/ci/flutter_ci_provenance.py").read_text(encoding="utf-8"),
        )
        for document in ("AGENTS.md", "doc/AI_TESTING_NOTES.md", "doc/Plugins.md"):
            with self.subTest(document=document):
                self.assertIn(
                    "fetch_auto_flow_cal_plugin.py",
                    (ROOT / document).read_text(encoding="utf-8"),
                )


if __name__ == "__main__":
    unittest.main()
