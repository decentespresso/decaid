#!/usr/bin/env python3
"""Fetch, validate and install the pinned Auto Flow Calibration plugin bundle."""

import argparse
import dataclasses
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path


CANONICAL_SHA256 = "5df3c73284f4a7220a13b536824033682316dd725b6a3076fdc28f6932146b39"
REVIEWED_PERMISSIONS = (
    "log",
    "api",
    "emit",
    "pluginStorage",
    "events.workflow",
    "events.shots",
    "events.machine",
)
MAX_MANIFEST_BYTES = 64 * 1024
MAX_PLUGIN_BYTES = 8 * 1024 * 1024
CONNECT_TIMEOUT_SECONDS = 20
DOWNLOAD_TIMEOUT_SECONDS = 180
HEX_SHA256 = set("0123456789abcdef")


class FetchError(RuntimeError):
    pass


@dataclasses.dataclass(frozen=True)
class ReleasePin:
    repository: str
    tag: str
    asset: str
    sha256: str
    plugin_id: str
    version: str
    api_version: int
    permissions: tuple


PINNED_RELEASE = ReleasePin(
    repository="decentespresso/decaid-de1-autocal-plugin",
    tag="v2.1.1",
    asset="auto-flow-cal-v2.1.1.zip",
    sha256=CANONICAL_SHA256,
    plugin_id="auto-flow-cal.reaplugin",
    version="2.1.1",
    api_version=1,
    permissions=REVIEWED_PERMISSIONS,
)


def validate_release_source(pin=PINNED_RELEASE):
    identity = (
        pin.repository,
        pin.tag,
        pin.asset,
        pin.plugin_id,
        pin.version,
        pin.api_version,
        tuple(pin.permissions),
    )
    canonical_identity = (
        PINNED_RELEASE.repository,
        PINNED_RELEASE.tag,
        PINNED_RELEASE.asset,
        PINNED_RELEASE.plugin_id,
        PINNED_RELEASE.version,
        PINNED_RELEASE.api_version,
        tuple(PINNED_RELEASE.permissions),
    )
    if identity != canonical_identity:
        raise FetchError(
            "release source does not match the reviewed pinned Auto Flow Calibration release"
        )
    if (
        not isinstance(pin.sha256, str)
        or len(pin.sha256) != 64
        or any(character not in HEX_SHA256 for character in pin.sha256)
    ):
        raise FetchError("release pin SHA-256 must be a lowercase 64-character hex digest")
    return pin


def release_url(pin=PINNED_RELEASE):
    validate_release_source(pin)
    return f"https://github.com/{pin.repository}/releases/download/{pin.tag}/{pin.asset}"


def resolve_release():
    return validate_release_source(PINNED_RELEASE)


def download_release(url, destination, runner=subprocess.run):
    destination = Path(destination)
    if destination.is_symlink() or destination.is_file():
        destination.unlink(missing_ok=True)
    argv = [
        "curl",
        "-q",
        "--fail",
        "--location",
        "--silent",
        "--show-error",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--connect-timeout",
        str(CONNECT_TIMEOUT_SECONDS),
        "--max-time",
        str(DOWNLOAD_TIMEOUT_SECONDS),
        "--retry",
        "3",
        "--retry-delay",
        "1",
        "--retry-max-time",
        str(DOWNLOAD_TIMEOUT_SECONDS),
        "--output",
        str(destination),
        url,
    ]
    try:
        completed = runner(
            argv,
            capture_output=True,
            text=True,
            check=False,
            timeout=DOWNLOAD_TIMEOUT_SECONDS + 30,
        )
    except subprocess.TimeoutExpired as error:
        destination.unlink(missing_ok=True)
        raise FetchError(f"download timed out for {url}") from error
    except OSError as error:
        raise FetchError(f"cannot run curl to download {url}: {error}") from error
    if completed.returncode != 0:
        destination.unlink(missing_ok=True)
        detail = (completed.stderr or "").strip() or f"curl exit status {completed.returncode}"
        raise FetchError(f"download failed for {url}: {detail}")
    if (
        destination.is_symlink()
        or not destination.is_file()
        or destination.stat().st_size == 0
    ):
        destination.unlink(missing_ok=True)
        raise FetchError(f"download produced no asset at {destination}")
    return destination


def verify_sha256(path, expected_sha256):
    digest = hashlib.sha256()
    try:
        with Path(path).open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as error:
        raise FetchError(f"cannot read archive {path}: {error}") from error
    if digest.hexdigest() != expected_sha256:
        raise FetchError(
            f"checksum mismatch for {Path(path).name}: expected {expected_sha256}, actual {digest.hexdigest()}"
        )


def _validate_entry_name(name):
    if not isinstance(name, str) or not name:
        raise FetchError("unsafe archive entry name: empty name")
    if "\x00" in name or "\\" in name or name.startswith("/"):
        raise FetchError(f"unsafe archive entry name: {name!r}")
    trimmed = name[:-1] if name.endswith("/") else name
    if not trimmed or any(part in ("", ".", "..") for part in trimmed.split("/")):
        raise FetchError(f"unsafe archive entry name: {name!r}")


def _entry_kind(info):
    file_type = stat.S_IFMT(info.external_attr >> 16)
    if file_type == stat.S_IFLNK:
        return "symlink"
    if file_type == stat.S_IFDIR:
        return "directory"
    if file_type == 0:
        return "directory" if info.orig_filename.endswith("/") else "regular"
    return "regular" if file_type == stat.S_IFREG else "special"


def _read_member(archive, info, limit, label):
    if info.file_size <= 0:
        raise FetchError(f"archive member {label} is empty")
    if info.file_size > limit:
        raise FetchError(f"archive member {label} is too large")
    try:
        with archive.open(info, "r") as stream:
            data = stream.read(limit + 1)
    except (OSError, RuntimeError, ValueError, EOFError, zipfile.BadZipFile) as error:
        raise FetchError(f"malformed archive member {label}: {error}") from error
    if len(data) > limit:
        raise FetchError(f"archive member {label} is too large")
    if not data:
        raise FetchError(f"archive member {label} is empty")
    return data


def _reject_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key {key!r}")
        result[key] = value
    return result


def _validate_manifest(manifest, pin):
    if not isinstance(manifest, dict):
        raise FetchError("manifest must be a JSON object")
    if manifest.get("id") != pin.plugin_id:
        raise FetchError(
            f"manifest id is {manifest.get('id')!r}, expected {pin.plugin_id!r}"
        )
    if manifest.get("version") != pin.version:
        raise FetchError(
            f"manifest version is {manifest.get('version')!r}, expected {pin.version!r}"
        )
    api_version = manifest.get("apiVersion")
    if (
        isinstance(api_version, bool)
        or not isinstance(api_version, int)
        or api_version != pin.api_version
    ):
        raise FetchError(
            f"manifest apiVersion is {api_version!r}, expected {pin.api_version!r}"
        )
    permissions = manifest.get("permissions")
    if not isinstance(permissions, list) or any(
        not isinstance(permission, str) or not permission for permission in permissions
    ):
        raise FetchError("manifest permissions must be a list of non-empty strings")
    if len(permissions) != len(set(permissions)):
        raise FetchError("manifest permissions contain duplicates")
    expected_permissions = set(pin.permissions)
    actual_permissions = set(permissions)
    if actual_permissions != expected_permissions:
        raise FetchError(
            "manifest permissions do not match the reviewed set"
            f" (missing={sorted(expected_permissions - actual_permissions)}, "
            f"unexpected={sorted(actual_permissions - expected_permissions)})"
        )
    settings = manifest.get("settings")
    if not isinstance(settings, dict):
        raise FetchError("manifest settings must be an object")
    enabled = settings.get("Enabled")
    if not isinstance(enabled, dict):
        raise FetchError("manifest settings.Enabled must be an object")
    if enabled.get("type") != "boolean":
        raise FetchError("manifest settings.Enabled must be boolean")
    if enabled.get("default") is not False:
        raise FetchError("manifest settings.Enabled must default to false")


def validate_archive(archive_path, pin=PINNED_RELEASE):
    validate_release_source(pin)
    archive_path = Path(archive_path)
    root_directory = f"{pin.plugin_id}/"
    manifest_name = f"{pin.plugin_id}/manifest.json"
    plugin_name = f"{pin.plugin_id}/plugin.js"
    allowed_names = {root_directory, manifest_name, plugin_name}
    try:
        with zipfile.ZipFile(archive_path) as archive:
            infos = {}
            for info in archive.infolist():
                name = info.orig_filename
                _validate_entry_name(name)
                if name in infos:
                    raise FetchError(f"duplicate archive entry: {name!r}")
                infos[name] = info
                if name not in allowed_names:
                    raise FetchError(f"unexpected archive entry: {name!r}")
                if info.flag_bits & 0x1:
                    raise FetchError(f"encrypted archive entry: {name!r}")
                kind = _entry_kind(info)
                if name == root_directory:
                    if kind != "directory":
                        raise FetchError(f"archive root entry {name!r} is not a directory")
                    if info.file_size != 0:
                        raise FetchError(f"archive root entry {name!r} contains data")
                    continue
                if kind != "regular":
                    raise FetchError(f"archive entry {name!r} is non-regular ({kind})")
            missing = [
                name for name in (manifest_name, plugin_name) if name not in infos
            ]
            if missing:
                raise FetchError("missing " + ", ".join(missing))
            manifest_bytes = _read_member(
                archive, infos[manifest_name], MAX_MANIFEST_BYTES, "manifest.json"
            )
            plugin_bytes = _read_member(
                archive, infos[plugin_name], MAX_PLUGIN_BYTES, "plugin.js"
            )
    except FetchError:
        raise
    except (zipfile.BadZipFile, OSError, RuntimeError, ValueError, EOFError) as error:
        raise FetchError(f"malformed archive {archive_path.name}: {error}") from error
    try:
        manifest = json.loads(
            manifest_bytes.decode("utf-8"),
            object_pairs_hook=_reject_duplicate_keys,
        )
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError) as error:
        raise FetchError(f"malformed manifest.json: {error}") from error
    _validate_manifest(manifest, pin)
    if b"createPlugin" not in plugin_bytes:
        raise FetchError("plugin.js has no createPlugin entry point")
    return manifest_bytes, plugin_bytes


def stage_package(plugins_dir, manifest_bytes, plugin_bytes):
    plugins_dir = Path(plugins_dir)
    plugins_dir.mkdir(parents=True, exist_ok=True)
    staging = Path(
        tempfile.mkdtemp(prefix=".auto-flow-cal-staging-", dir=str(plugins_dir))
    )
    try:
        for name, data in (("manifest.json", manifest_bytes), ("plugin.js", plugin_bytes)):
            path = staging / name
            with path.open("xb") as stream:
                stream.write(data)
                stream.flush()
                os.fsync(stream.fileno())
        return staging
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise


def promote_package(staging, destination, rename=os.rename):
    staging = Path(staging)
    destination = Path(destination)
    if destination.is_symlink() or (destination.exists() and not destination.is_dir()):
        raise FetchError(f"plugin destination is not a regular directory: {destination}")
    backup_root = None
    backup = None
    if destination.exists():
        backup_root = Path(
            tempfile.mkdtemp(prefix=".auto-flow-cal-previous-", dir=str(destination.parent))
        )
        backup = backup_root / destination.name
        try:
            rename(destination, backup)
        except BaseException:
            shutil.rmtree(backup_root, ignore_errors=True)
            raise
    try:
        rename(staging, destination)
    except BaseException:
        if backup is not None and backup.exists() and not destination.exists():
            rename(backup, destination)
        if backup_root is not None:
            shutil.rmtree(backup_root, ignore_errors=True)
        raise
    if backup_root is not None:
        shutil.rmtree(backup_root, ignore_errors=True)


def install_archive(archive_path, plugins_dir, pin=PINNED_RELEASE):
    validate_release_source(pin)
    verify_sha256(archive_path, pin.sha256)
    manifest_bytes, plugin_bytes = validate_archive(archive_path, pin)
    plugins_dir = Path(plugins_dir)
    destination = plugins_dir / pin.plugin_id
    staging = None
    try:
        staging = stage_package(plugins_dir, manifest_bytes, plugin_bytes)
        promote_package(staging, destination)
    except FetchError:
        if staging is not None:
            shutil.rmtree(staging, ignore_errors=True)
        raise
    except OSError as error:
        if staging is not None:
            shutil.rmtree(staging, ignore_errors=True)
        raise FetchError(f"cannot install {destination}: {error}") from error
    return destination


def _download_and_install(plugins_dir, pin, runner=subprocess.run):
    validate_release_source(pin)
    url = release_url(pin)
    with tempfile.TemporaryDirectory(prefix="auto-flow-cal-download-") as temporary:
        archive = Path(temporary) / pin.asset
        download_release(url, archive, runner=runner)
        return install_archive(archive, plugins_dir, pin)


def acquire_and_install(plugins_dir, runner=subprocess.run):
    return _download_and_install(plugins_dir, resolve_release(), runner=runner)


def main(argv=None, plugins_dir=None, runner=subprocess.run):
    parser = argparse.ArgumentParser(
        description="Fetch and install the pinned Auto Flow Calibration plugin."
    )
    parser.parse_args(argv)
    pin = resolve_release()
    destination_root = (
        Path(plugins_dir)
        if plugins_dir is not None
        else Path(__file__).resolve().parents[1] / "assets" / "plugins"
    )
    destination = _download_and_install(destination_root, pin, runner)
    print(f"fetch_auto_flow_cal_plugin: installed {pin.asset} -> {destination}")
    return 0


def cli(argv=None):
    try:
        return main(argv)
    except FetchError as error:
        print(f"fetch_auto_flow_cal_plugin: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(cli())
