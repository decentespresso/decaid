#!/usr/bin/env python3
"""Prepare and verify Windows CI build packaging and toolchain metadata."""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

PE_MACHINE_AMD64 = 0x8664
REQUIRED_RELEASE_FILES = ("Decaid.exe", "flutter_windows.dll")
REQUIRED_RUNTIME_DLLS = ("vcruntime140.dll", "msvcp140.dll")
SMOKE_TIMEOUT_SECONDS = 60.0
STORAGE_PATH_MARKERS = ("support:", "hive:", "drift:", "logs:", "plugins:", "webUi:", "temp:")
TOOLSET_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")
MSVC_COMPILER_VERSION_RE = re.compile(r"^19(?:\.\d+){2,}$")
REDIST_VERSION_RE = re.compile(r"^\d+(?:\.\d+)+$")
SET_VALUE_RE = re.compile(r'^\s*set\(\s*([A-Za-z0-9_]+)\s+"([^"]*)"\s*\)\s*$')
PLATFORM_TOOLSET_RE = re.compile(r"^v(\d+)$")
RUNNER_PROJECT = Path("runner") / "Decaid.vcxproj"
RELEASE_X64_CONDITION_RE = re.compile(
    r"^'\$\(Configuration\)\|\$\(Platform\)'\s*==\s*'([^|']+)\|([^']+)'$",
    re.IGNORECASE,
)
NATIVE_PLUGINS = ("flutter_inappwebview_windows", "permission_handler_windows")


class PackagingError(RuntimeError):
    pass


@dataclass(frozen=True)
class BuildMetadata:
    instance: Path
    platform: str
    generator: str
    toolset_version: str
    compiler: Path
    compiler_version: str
    cmake_version: str
    build_dir: Path


def _same_path(left, right):
    def key(value):
        return os.path.normcase(os.path.realpath(os.path.abspath(str(value).strip().strip('"'))))
    return key(left) == key(right)


def _parse_cache(text):
    values = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if line and not line.startswith(("#", "//")) and "=" in line:
            left, value = line.split("=", 1)
            if ":" in left:
                values.setdefault(left.split(":", 1)[0].strip(), value.strip())
    return values


def _compiler_toolset(compiler_text):
    compiler = Path(compiler_text)
    parts = compiler.parts
    lowered = [part.lower() for part in parts]
    if (
        not compiler.is_absolute()
        or len(parts) < 8
        or lowered[-4] != "bin"
        or lowered[-3] not in ("hostx64", "hostx86")
        or lowered[-2] != "x64"
        or lowered[-1] != "cl.exe"
        or lowered[-8:-5] != ["vc", "tools", "msvc"]
        or not TOOLSET_VERSION_RE.match(parts[-5])
    ):
        return None, None, None
    return Path(*parts[:-8]), parts[-5], compiler


def _compiler_version(values, toolset_version):
    version = values.get("CMAKE_CXX_COMPILER_VERSION", "").strip()
    if not version:
        raise PackagingError("COMPILER_VERSION_MISSING: CMakeCXXCompiler.cmake lacks CMAKE_CXX_COMPILER_VERSION")
    if not MSVC_COMPILER_VERSION_RE.match(version):
        raise PackagingError(f"COMPILER_VERSION_INVALID: {version!r} is not a numeric MSVC 19.x version")
    if version.split(".")[1] != toolset_version.split(".")[1]:
        raise PackagingError(f"TOOLCHAIN_MISMATCH: compiler {version} != toolset {toolset_version}")
    return version


def _cmake_version(cache):
    parts = []
    for key in ("CMAKE_CACHE_MAJOR_VERSION", "CMAKE_CACHE_MINOR_VERSION", "CMAKE_CACHE_PATCH_VERSION"):
        value = cache.get(key, "").strip()
        if not value or not value.isdigit():
            marker = "CMAKE_VERSION_MISSING" if not value else "CMAKE_VERSION_INVALID"
            raise PackagingError(f"{marker}: CMakeCache.txt {key}={value!r}")
        parts.append(value)
    return ".".join(parts)


def _read_json(path, marker):
    path = Path(path)
    try:
        return json.loads(path.read_text(encoding="utf-8-sig"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise PackagingError(f"{marker}: cannot read {path}: {error}") from error


def load_build_metadata(build_dir):
    build_dir = Path(build_dir)
    cache_path = build_dir / "CMakeCache.txt"
    if not cache_path.is_file():
        raise PackagingError(f"BUILD_METADATA_MISSING: CMakeCache.txt not found in {build_dir}")
    compiler_root = build_dir / "CMakeFiles"
    compiler_files = (
        sorted(compiler_root.glob("*/CMakeCXXCompiler.cmake")) if compiler_root.is_dir() else []
    )
    if not compiler_files:
        raise PackagingError(f"TOOLCHAIN_METADATA_MISSING: no CMakeCXXCompiler.cmake under {compiler_root}")
    if len(compiler_files) > 1:
        raise PackagingError("BUILD_METADATA_AMBIGUOUS: " + ", ".join(map(str, compiler_files)))
    cache = _parse_cache(cache_path.read_text(encoding="utf-8", errors="replace"))
    values = {
        match.group(1): match.group(2)
        for match in (SET_VALUE_RE.match(line) for line in
                      compiler_files[0].read_text(encoding="utf-8", errors="replace").splitlines())
        if match
    }
    generator = cache.get("CMAKE_GENERATOR", "").strip()
    if not generator.startswith("Visual Studio"):
        raise PackagingError(f"BUILD_METADATA_INVALID: generator {generator!r} is not Visual Studio")
    platform = (cache.get("CMAKE_GENERATOR_PLATFORM") or values.get("CMAKE_VS_PLATFORM_NAME") or "").strip()
    if platform.lower() != "x64":
        raise PackagingError(f"BUILD_METADATA_INVALID: platform {platform!r} is not x64")
    instance_text = cache.get("CMAKE_GENERATOR_INSTANCE", "").strip()
    compiler_text = values.get("CMAKE_CXX_COMPILER", "").strip()
    if not instance_text or not compiler_text:
        raise PackagingError("TOOLCHAIN_METADATA_MISSING: CMake metadata lacks VS instance or compiler")
    instance = Path(instance_text)
    compiler_instance, toolset_version, compiler = _compiler_toolset(compiler_text)
    if toolset_version is None:
        raise PackagingError(f"TOOLCHAIN_METADATA_MISSING: not a VS x64 cl.exe path: {compiler_text!r}")
    if not _same_path(instance, compiler_instance):
        raise PackagingError(f"TOOLCHAIN_MISMATCH: instance {instance_text!r} != {str(compiler_instance)!r}")
    if not instance.is_dir():
        raise PackagingError(f"VS_INSTANCE_MISSING: Visual Studio instance not found: {instance}")
    if not compiler.is_file():
        raise PackagingError(f"COMPILER_MISSING: CMake-selected compiler not found: {compiler}")
    recorded = (cache.get("CMAKE_VS_PLATFORM_TOOLSET_VERSION")
                or values.get("CMAKE_VS_PLATFORM_TOOLSET_VERSION") or "").strip()
    if recorded and not (recorded == toolset_version or toolset_version.startswith(recorded + ".")):
        raise PackagingError(f"TOOLCHAIN_MISMATCH: recorded toolset {recorded!r} != {toolset_version}")
    return BuildMetadata(
        instance=instance, platform=platform, generator=generator, toolset_version=toolset_version,
        compiler=compiler, compiler_version=_compiler_version(values, toolset_version),
        cmake_version=_cmake_version(cache), build_dir=build_dir,
    )


def _vcvars_command(vcvarsall, toolset_version):
    text = str(vcvarsall)
    if any(character in text for character in ('"', "%", "\r", "\n")):
        raise PackagingError(f"TOOLCHAIN_PATH_UNSUPPORTED: vcvarsall path contains unsafe characters: {text!r}")
    if not TOOLSET_VERSION_RE.match(toolset_version):
        raise PackagingError(f"TOOLSET_VERSION_INVALID: {toolset_version!r}")
    return (f'cmd.exe /d /s /c ""{text}" x64 -vcvars_ver={toolset_version} '
            f'&& set VCToolsInstallDir && set VCToolsRedistDir"')


def query_vcvars(instance, toolset_version):
    vcvarsall = Path(instance) / "VC/Auxiliary/Build/vcvarsall.bat"
    if not vcvarsall.is_file():
        raise PackagingError(f"TOOLCHAIN_MAPPING_MISSING: instance has no {vcvarsall}")
    command = _vcvars_command(vcvarsall, toolset_version)
    env = {key: value for key, value in os.environ.items()
           if key.lower() not in ("vctoolsinstalldir", "vctoolsredistdir")}
    try:
        completed = subprocess.run(command, capture_output=True, text=True, errors="replace",
                                   timeout=120, env=env)
    except (OSError, subprocess.SubprocessError) as error:
        raise PackagingError(f"TOOLCHAIN_MAPPING_FAILED: vcvarsall could not run: {error}") from error
    if completed.returncode != 0:
        details = "; ".join(f"{label}={(text or '').strip()!r}"
                            for label, text in (("stdout", completed.stdout), ("stderr", completed.stderr))
                            if (text or "").strip())
        raise PackagingError(f"TOOLCHAIN_MAPPING_FAILED: vcvarsall {toolset_version} exited "
                             f"{completed.returncode}" + (f"; {details}" if details else ""))
    values = {}
    for line in (completed.stdout or "").splitlines():
        stripped = line.strip()
        for key in ("VCToolsInstallDir", "VCToolsRedistDir"):
            prefix = key + "="
            if stripped.lower().startswith(prefix.lower()):
                value = stripped[len(prefix):].strip().strip('"')
                if value:
                    if key in values:
                        raise PackagingError(
                            f"TOOLCHAIN_MAPPING_DUPLICATE: vcvarsall reported {key} more than once")
                    values[key] = value
    missing = [key for key in ("VCToolsInstallDir", "VCToolsRedistDir") if not values.get(key)]
    if missing:
        raise PackagingError("TOOLCHAIN_MAPPING_MISSING: vcvarsall omitted " + ", ".join(missing))
    return values


def resolve_mapped_redist(metadata):
    values = query_vcvars(metadata.instance, metadata.toolset_version)
    toolset_dir = metadata.instance / "VC/Tools/MSVC" / metadata.toolset_version
    if not _same_path(values["VCToolsInstallDir"], toolset_dir):
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: VCToolsInstallDir {values['VCToolsInstallDir']!r} != {toolset_dir}")
    redist_text = values["VCToolsRedistDir"]
    redist = Path(redist_text)
    if not redist.is_absolute():
        raise PackagingError(f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not absolute")
    redist_root = metadata.instance / "VC/Redist/MSVC"
    resolved_redist = Path(os.path.realpath(redist))
    if not _same_path(resolved_redist.parent, Path(os.path.realpath(redist_root))):
        raise PackagingError(f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not an "
                             f"immediate child of {redist_root}")
    version_name = resolved_redist.name
    if not REDIST_VERSION_RE.match(version_name):
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not a numeric version directory")
    if ".".join(version_name.split(".")[:2]) != ".".join(metadata.toolset_version.split(".")[:2]):
        raise PackagingError(f"TOOLCHAIN_MISMATCH: VCToolsRedistDir version {version_name!r} does not "
                             f"match toolset {metadata.toolset_version!r}")
    return redist


def pe_machine(path):
    path = Path(path)
    try:
        with path.open("rb") as stream:
            dos_header = stream.read(0x40)
            if len(dos_header) < 0x40 or dos_header[:2] != b"MZ":
                raise PackagingError(f"not a PE file: {path}")
            stream.seek(struct.unpack_from("<I", dos_header, 0x3C)[0])
            pe_header = stream.read(6)
            if len(pe_header) < 6 or pe_header[:4] != b"PE\0\0":
                raise PackagingError(f"missing PE header: {path}")
            return struct.unpack_from("<H", pe_header, 4)[0]
    except OSError as error:
        raise PackagingError(f"cannot read PE file {path}: {error}") from error


def _local_name(tag):
    return tag.rsplit("}", 1)[-1]


def _condition_applies_to_release_x64(condition):
    normalized = " ".join((condition or "").split()).replace('"', "'")
    match = RELEASE_X64_CONDITION_RE.match(normalized)
    if match is None:
        raise PackagingError(
            f"PLATFORM_TOOLSET_UNSUPPORTED: cannot interpret MSBuild condition {condition!r}"
        )
    return match.group(1).casefold() == "release" and match.group(2).casefold() == "x64"


def _load_platform_toolset(build_dir):
    project = Path(build_dir) / RUNNER_PROJECT
    if not project.is_file():
        raise PackagingError(f"BUILD_PROJECT_MISSING: {project} not found")
    try:
        root = ET.parse(project).getroot()
    except (OSError, ET.ParseError) as error:
        raise PackagingError(f"BUILD_PROJECT_INVALID: cannot parse {project}: {error}") from error
    if _local_name(root.tag) != "Project":
        raise PackagingError(
            f"BUILD_PROJECT_INVALID: unexpected root element {root.tag!r} in {project}"
        )
    toolsets = set()
    for group in root:
        if _local_name(group.tag) != "PropertyGroup":
            continue
        elements = [child for child in group if _local_name(child.tag) == "PlatformToolset"]
        if not elements:
            continue
        try:
            applies = _condition_applies_to_release_x64(group.get("Condition"))
        except PackagingError as error:
            raise PackagingError(f"{error} in {project}") from error
        if not applies:
            continue
        for element in elements:
            if element.get("Condition") is not None:
                raise PackagingError(
                    f"PLATFORM_TOOLSET_UNSUPPORTED: conditional PlatformToolset element in {project}"
                )
            value = (element.text or "").strip()
            if not PLATFORM_TOOLSET_RE.match(value):
                raise PackagingError(
                    f"PLATFORM_TOOLSET_UNSUPPORTED: Release|x64 PlatformToolset {value!r} in "
                    f"{project} is not a v<digits> Visual Studio toolset"
                )
            toolsets.add(value)
    if not toolsets:
        raise PackagingError(
            f"PLATFORM_TOOLSET_MISSING: no Release|x64 PlatformToolset in {project}"
        )
    if len(toolsets) > 1:
        raise PackagingError(
            "PLATFORM_TOOLSET_CONFLICT: conflicting Release|x64 PlatformToolset values "
            f"{sorted(toolsets)} in {project}"
        )
    toolset = toolsets.pop()
    digits = PLATFORM_TOOLSET_RE.match(toolset).group(1)
    return toolset, f"Microsoft.VC{digits}.CRT"


def select_runtime_crt(metadata):
    x64_root = resolve_mapped_redist(metadata) / "x64"
    platform_toolset, expected_crt_name = _load_platform_toolset(metadata.build_dir)
    print(f"SELECTED_VS_PLATFORM_TOOLSET={platform_toolset}")
    if not x64_root.is_dir():
        raise PackagingError(f"CRT_MISSING: mapped x64 runtime directory missing: {x64_root}")
    candidates = sorted(path for path in x64_root.iterdir()
                        if path.is_dir() and path.name.startswith("Microsoft.VC")
                        and path.name.endswith(".CRT"))
    if not candidates:
        raise PackagingError(f"CRT_MISSING: no x64 CRT under {x64_root} for {metadata.toolset_version}")
    if len(candidates) > 1:
        raise PackagingError("CRT_AMBIGUOUS: " + ", ".join(map(str, candidates)))
    crt_dir = candidates[0]
    if crt_dir.name != expected_crt_name:
        raise PackagingError(
            f"CRT_FAMILY_MISMATCH: {crt_dir} does not match Release|x64 PlatformToolset "
            f"{platform_toolset} (expected {expected_crt_name})"
        )
    dlls = sorted(path for path in crt_dir.iterdir()
                  if path.is_file() and path.suffix.lower() == ".dll")
    names = {path.name.lower() for path in dlls}
    missing = [name for name in REQUIRED_RUNTIME_DLLS if name not in names]
    if missing:
        raise PackagingError(f"CRT_DLL_MISSING: {crt_dir} missing {', '.join(missing)}")
    for dll in dlls:
        try:
            machine = pe_machine(dll)
        except PackagingError as error:
            raise PackagingError(f"CRT_ARCH_MISMATCH: {error}") from error
        if machine != PE_MACHINE_AMD64:
            raise PackagingError(
                f"CRT_ARCH_MISMATCH: {dll} is 0x{machine:04x}, expected 0x{PE_MACHINE_AMD64:04x}")
    return crt_dir


def log_build_metadata(metadata):
    print(f"CMAKE_GENERATOR={metadata.generator}")
    print(f"CMAKE_GENERATOR_INSTANCE={metadata.instance}")
    print(f"CMAKE_GENERATOR_PLATFORM={metadata.platform}")
    print(f"CMAKE_VS_PLATFORM_TOOLSET_VERSION={metadata.toolset_version}")
    print(f"CMAKE_CXX_COMPILER={metadata.compiler}")
    print(f"CMAKE_CXX_COMPILER_VERSION={metadata.compiler_version}")
    print(f"CMAKE_VERSION={metadata.cmake_version}")


def diagnose_build_metadata(build_dir):
    try:
        metadata = load_build_metadata(build_dir)
    except PackagingError as error:
        print(f"BUILD_METADATA_DIAGNOSTIC_UNAVAILABLE: {error}")
        return
    log_build_metadata(metadata)


def prepare_package(mode, build_dir, release_dir=None):
    if mode not in ("development", "release"):
        raise PackagingError(f"PACKAGE_MODE_INVALID: unsupported mode {mode!r}")
    if mode == "release" and (release_dir is None or not Path(release_dir).is_dir()):
        raise PackagingError(f"PACKAGE_CONTENT_MISSING: Release directory not found: {release_dir}")
    metadata = load_build_metadata(build_dir)
    log_build_metadata(metadata)
    if mode == "development":
        return
    crt_dir = select_runtime_crt(metadata)
    print(f"SELECTED_VS_INSTANCE={metadata.instance}")
    print(f"SELECTED_MSVC_TOOLSET={metadata.toolset_version}")
    print(f"SELECTED_VS_CRT={crt_dir}")
    for dll in sorted(path for path in crt_dir.iterdir()
                      if path.is_file() and path.suffix.lower() == ".dll"):
        destination = Path(release_dir) / dll.name
        shutil.copy2(dll, destination)
        print(f"COPIED_RUNTIME_DLL={destination.name} source={dll}")


def validate_extracted_tree(directory, mode):
    directory = Path(directory)
    if not directory.is_dir():
        raise PackagingError(f"SMOKE_CONTENT_MISSING: extracted directory not found: {directory}")
    required = list(REQUIRED_RELEASE_FILES) + (list(REQUIRED_RUNTIME_DLLS) if mode == "release" else [])
    for name in required:
        if not (directory / name).is_file():
            raise PackagingError(f"SMOKE_CONTENT_MISSING: {name} missing from {directory}")
    if not (directory / "data").is_dir():
        raise PackagingError(f"SMOKE_CONTENT_MISSING: data directory missing from {directory}")
    binaries = [directory / "Decaid.exe"] + sorted(
        path for path in directory.iterdir() if path.is_file() and path.suffix.lower() == ".dll")
    for binary in binaries:
        try:
            machine = pe_machine(binary)
        except PackagingError as error:
            raise PackagingError(f"PE_ARCH_MISMATCH: {error}") from error
        if machine != PE_MACHINE_AMD64:
            raise PackagingError(
                f"PE_ARCH_MISMATCH: {binary} is 0x{machine:04x}, expected 0x{PE_MACHINE_AMD64:04x}")


def _captured_presence(value):
    if value is None:
        return "unavailable"
    if isinstance(value, (bytes, bytearray)):
        return "present" if len(value) else "empty"
    if isinstance(value, str):
        return "present" if value else "empty"
    return "present"


def _captured_text(value):
    if isinstance(value, str):
        return value
    if isinstance(value, (bytes, bytearray)):
        return bytes(value).decode("utf-8", errors="replace")
    return ""


def _storage_path_marker_count(value):
    seen = set()
    for line in _captured_text(value).splitlines():
        for marker in STORAGE_PATH_MARKERS:
            if line.startswith(marker):
                seen.add(marker)
    return len(seen)


def _timeout_summary(error):
    stdout = getattr(error, "stdout", None)
    stderr = getattr(error, "stderr", None)
    return (
        f"stdout={_captured_presence(stdout)} "
        f"storage_path_markers={_storage_path_marker_count(stdout)}/{len(STORAGE_PATH_MARKERS)} "
        f"stderr={_captured_presence(stderr)}"
    )


def _run_process(command, timeout):
    try:
        return subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise PackagingError(
            f"SMOKE_TIMEOUT: {command[0]} bounded {timeout:g}s wait did not finish; "
            f"{_timeout_summary(error)}"
        ) from error
    except OSError as error:
        raise PackagingError(f"SMOKE_FAILED: {command[0]} could not launch: {error}") from error


def run_storage_paths_probe(executable, timeout):
    return _run_process([str(executable), "--print-storage-paths"], timeout)


def verify_extracted(extracted_dir, mode="release", timeout=SMOKE_TIMEOUT_SECONDS):
    extracted_dir = Path(extracted_dir)
    validate_extracted_tree(extracted_dir, mode)
    executable = extracted_dir / "Decaid.exe"
    completed = run_storage_paths_probe(executable, timeout)
    if completed.returncode != 0:
        raise PackagingError(
            f"SMOKE_FAILED: {executable} exited {completed.returncode}; "
            f"stdout={(completed.stdout or '').strip()!r} stderr={(completed.stderr or '').strip()!r}")
    for line in (completed.stdout or "").splitlines():
        print(f"SMOKE_OUTPUT={line}")
    for line in (completed.stderr or "").splitlines():
        print(f"SMOKE_STDERR={line}")
    print(f"SMOKE_OK={executable} --print-storage-paths exit=0")


def check_flutter_version(json_path, expected):
    payload = _read_json(json_path, "FLUTTER_VERSION_INVALID")
    version = payload.get("frameworkVersion") if isinstance(payload, dict) else None
    if version != expected:
        raise PackagingError(f"FLUTTER_VERSION_MISMATCH: reported {version!r}, expected {expected!r}")
    print(f"FLUTTER_VERSION={version} FLUTTER_ROOT={os.environ.get('FLUTTER_ROOT', '')}")
    return version


def check_native_plugins(deps_json):
    payload = _read_json(deps_json, "PLUGIN_DEPS_INVALID")
    packages_value = payload.get("packages") if isinstance(payload, dict) else None
    if not isinstance(packages_value, list):
        raise PackagingError(f"PLUGIN_DEPS_INVALID: {deps_json} has no packages list")
    packages = {package.get("name"): package for package in packages_value if isinstance(package, dict)}
    for name in NATIVE_PLUGINS:
        package = packages.get(name)
        if package is None:
            raise PackagingError(f"NATIVE_PLUGIN_MISSING: {name} absent from pub deps JSON")
        if package.get("source") != "hosted":
            raise PackagingError(
                f"NATIVE_PLUGIN_SOURCE: {name} source={package.get('source')!r}, expected hosted")
        version = package.get("version")
        if not isinstance(version, str) or not version.strip():
            raise PackagingError(
                f"NATIVE_PLUGIN_VERSION_MISSING: {name} resolved version={version!r}")
        print(f"NATIVE_PLUGIN={name} version={version.strip()} source=hosted")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    command = sub.add_parser("prepare")
    command.add_argument("--mode", choices=("development", "release"), required=True)
    command.add_argument("--build-dir", type=Path, required=True)
    command.add_argument("--release-dir", type=Path)
    command = sub.add_parser("diagnose")
    command.add_argument("--build-dir", type=Path, required=True)
    command = sub.add_parser("verify")
    command.add_argument("--mode", choices=("development", "release"), required=True)
    command.add_argument("--extracted-dir", type=Path, required=True)
    command.add_argument("--timeout", type=float, default=SMOKE_TIMEOUT_SECONDS)
    command = sub.add_parser("check-flutter")
    command.add_argument("--json", type=Path, required=True)
    command.add_argument("--expected", required=True)
    command = sub.add_parser("check-plugins")
    command.add_argument("--json", type=Path, required=True)
    args = parser.parse_args(argv)
    if args.command == "prepare":
        prepare_package(args.mode, args.build_dir, args.release_dir)
    elif args.command == "diagnose":
        diagnose_build_metadata(args.build_dir)
    elif args.command == "check-flutter":
        check_flutter_version(args.json, args.expected)
    elif args.command == "check-plugins":
        check_native_plugins(args.json)
    else:
        verify_extracted(args.extracted_dir, mode=args.mode, timeout=args.timeout)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PackagingError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
