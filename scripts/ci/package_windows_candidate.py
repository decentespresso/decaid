#!/usr/bin/env python3
"""Prepare and verify an isolated Windows Server 2025 candidate build."""

import argparse
import os
import re
import shutil
import struct
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

PE_MACHINE_AMD64 = 0x8664
REQUIRED_RELEASE_FILES = ("Decaid.exe", "flutter_windows.dll")
REQUIRED_RUNTIME_DLLS = ("vcruntime140.dll", "msvcp140.dll")
SMOKE_TIMEOUT_SECONDS = 60.0
TOOLSET_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")
MSVC_COMPILER_VERSION_RE = re.compile(r"^19(?:\.\d+){2,}$")
REDIST_VERSION_RE = re.compile(r"^\d+(?:\.\d+)+$")
SET_VALUE_RE = re.compile(r'^\s*set\(\s*([A-Za-z0-9_]+)\s+"([^"]*)"\s*\)\s*$')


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
    cmake_command: Path | None


def _same_path(left, right):
    def key(value):
        return os.path.normcase(os.path.realpath(os.path.abspath(str(value).strip().strip('"'))))

    return key(left) == key(right)


def _parse_cache(text):
    values = {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith(("#", "//")) or "=" not in line:
            continue
        left, value = line.split("=", 1)
        if ":" in left:
            values.setdefault(left.split(":", 1)[0].strip(), value.strip())
    return values


def _parse_compiler_file(text):
    return {
        match.group(1): match.group(2)
        for match in (SET_VALUE_RE.match(line) for line in text.splitlines())
        if match
    }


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


def _require_compiler_version(compiler_values, toolset_version):
    compiler_version = compiler_values.get("CMAKE_CXX_COMPILER_VERSION", "").strip()
    if not compiler_version:
        raise PackagingError(
            "COMPILER_VERSION_MISSING: CMakeCXXCompiler.cmake lacks CMAKE_CXX_COMPILER_VERSION"
        )
    if not MSVC_COMPILER_VERSION_RE.match(compiler_version):
        raise PackagingError(
            f"COMPILER_VERSION_INVALID: {compiler_version!r} is not a numeric MSVC 19.x version"
        )
    if compiler_version.split(".")[1] != toolset_version.split(".")[1]:
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: compiler {compiler_version} != toolset {toolset_version}"
        )
    return compiler_version


def _require_cmake_version(cache):
    components = []
    for key in (
        "CMAKE_CACHE_MAJOR_VERSION",
        "CMAKE_CACHE_MINOR_VERSION",
        "CMAKE_CACHE_PATCH_VERSION",
    ):
        value = cache.get(key, "").strip()
        if not value:
            raise PackagingError(f"CMAKE_VERSION_MISSING: CMakeCache.txt lacks {key}")
        if not value.isdigit():
            raise PackagingError(f"CMAKE_VERSION_INVALID: {key}={value!r} is not numeric")
        components.append(value)
    return ".".join(components)


def load_build_metadata(build_dir):
    build_dir = Path(build_dir)
    cache_path = build_dir / "CMakeCache.txt"
    if not cache_path.is_file():
        raise PackagingError(f"BUILD_METADATA_MISSING: CMakeCache.txt not found in {build_dir}")
    compiler_files = sorted(build_dir.rglob("CMakeCXXCompiler.cmake"))
    if not compiler_files:
        raise PackagingError(f"TOOLCHAIN_METADATA_MISSING: no CMakeCXXCompiler.cmake under {build_dir}")
    if len(compiler_files) > 1:
        raise PackagingError("BUILD_METADATA_AMBIGUOUS: " + ", ".join(map(str, compiler_files)))
    cache = _parse_cache(cache_path.read_text(encoding="utf-8", errors="replace"))
    compiler_values = _parse_compiler_file(compiler_files[0].read_text(encoding="utf-8", errors="replace"))
    generator = cache.get("CMAKE_GENERATOR", "").strip()
    if not generator.startswith("Visual Studio"):
        raise PackagingError(f"BUILD_METADATA_INVALID: generator {generator!r} is not Visual Studio")
    platform = (
        cache.get("CMAKE_GENERATOR_PLATFORM") or compiler_values.get("CMAKE_VS_PLATFORM_NAME") or ""
    ).strip()
    if platform.lower() != "x64":
        raise PackagingError(f"BUILD_METADATA_INVALID: platform {platform!r} is not x64")
    instance_text = cache.get("CMAKE_GENERATOR_INSTANCE", "").strip()
    compiler_text = compiler_values.get("CMAKE_CXX_COMPILER", "").strip()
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
    toolset_dir = instance / "VC" / "Tools" / "MSVC" / toolset_version
    allowed_compilers = (
        toolset_dir / "bin/Hostx64/x64/cl.exe",
        toolset_dir / "bin/Hostx86/x64/cl.exe",
    )
    if not any(_same_path(compiler, expected) for expected in allowed_compilers):
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: compiler {str(compiler)!r} is not one of "
            + ", ".join(map(str, allowed_compilers))
        )
    if not compiler.is_file():
        raise PackagingError(f"COMPILER_MISSING: CMake-selected compiler not found: {compiler}")
    recorded = (
        cache.get("CMAKE_VS_PLATFORM_TOOLSET_VERSION")
        or compiler_values.get("CMAKE_VS_PLATFORM_TOOLSET_VERSION")
        or ""
    ).strip()
    if recorded and not (recorded == toolset_version or toolset_version.startswith(recorded + ".")):
        raise PackagingError(f"TOOLCHAIN_MISMATCH: recorded toolset {recorded!r} != {toolset_version}")
    compiler_version = _require_compiler_version(compiler_values, toolset_version)
    cmake_text = cache.get("CMAKE_COMMAND", "").strip()
    return BuildMetadata(
        instance=instance, platform=platform, generator=generator, toolset_version=toolset_version,
        compiler=compiler, compiler_version=compiler_version,
        cmake_version=_require_cmake_version(cache),
        cmake_command=Path(cmake_text) if cmake_text else None,
    )


def query_vcvars(instance, toolset_version):
    vcvarsall = Path(instance) / "VC/Auxiliary/Build/vcvarsall.bat"
    if not vcvarsall.is_file():
        raise PackagingError(f"TOOLCHAIN_MAPPING_MISSING: instance has no {vcvarsall}")
    command = (
        f'cmd.exe /d /s /c ""{vcvarsall}" x64 -vcvars_ver={toolset_version} '
        f'&& set VCToolsInstallDir && set VCToolsRedistDir"'
    )
    env = {
        key: value
        for key, value in os.environ.items()
        if key.lower() not in ("vctoolsinstalldir", "vctoolsredistdir")
    }
    try:
        completed = subprocess.run(
            command, capture_output=True, text=True, errors="replace", timeout=120, env=env
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise PackagingError(f"TOOLCHAIN_MAPPING_FAILED: vcvarsall could not run: {error}") from error
    if completed.returncode != 0:
        details = []
        stdout = (completed.stdout or "").strip()
        stderr = (completed.stderr or "").strip()
        if stdout:
            details.append(f"stdout={stdout!r}")
        if stderr:
            details.append(f"stderr={stderr!r}")
        suffix = "; " + "; ".join(details) if details else ""
        raise PackagingError(
            f"TOOLCHAIN_MAPPING_FAILED: vcvarsall {toolset_version} exited "
            f"{completed.returncode}{suffix}"
        )
    values = {}
    for line in (completed.stdout or "").splitlines():
        stripped = line.strip()
        for key in ("VCToolsInstallDir", "VCToolsRedistDir"):
            prefix = key + "="
            if stripped.lower().startswith(prefix.lower()):
                value = stripped[len(prefix) :].strip().strip('"')
                if value:
                    if key in values:
                        raise PackagingError(
                            f"TOOLCHAIN_MAPPING_DUPLICATE: vcvarsall reported {key} more than once"
                        )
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
            f"TOOLCHAIN_MISMATCH: VCToolsInstallDir {values['VCToolsInstallDir']!r} != {toolset_dir}"
        )
    redist_text = values["VCToolsRedistDir"]
    redist = Path(redist_text)
    if not redist.is_absolute():
        raise PackagingError(f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not absolute")
    redist_root = metadata.instance / "VC/Redist/MSVC"
    resolved_root = Path(os.path.realpath(redist_root))
    resolved_redist = Path(os.path.realpath(redist))
    if not _same_path(resolved_redist.parent, resolved_root):
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not an immediate child of "
            f"{redist_root}"
        )
    version_name = resolved_redist.name
    if not REDIST_VERSION_RE.match(version_name):
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: VCToolsRedistDir {redist_text!r} is not a numeric version directory"
        )
    expected_major_minor = ".".join(metadata.toolset_version.split(".")[:2])
    actual_major_minor = ".".join(version_name.split(".")[:2])
    if actual_major_minor != expected_major_minor:
        raise PackagingError(
            f"TOOLCHAIN_MISMATCH: VCToolsRedistDir version {version_name!r} does not match "
            f"toolset {metadata.toolset_version!r}"
        )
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


def select_runtime_crt(metadata):
    x64_root = resolve_mapped_redist(metadata) / "x64"
    if not x64_root.is_dir():
        raise PackagingError(f"CRT_MISSING: mapped x64 runtime directory missing: {x64_root}")
    candidates = sorted(
        path for path in x64_root.iterdir()
        if path.is_dir() and path.name.startswith("Microsoft.VC") and path.name.endswith(".CRT")
    )
    if not candidates:
        raise PackagingError(f"CRT_MISSING: no x64 CRT under {x64_root} for {metadata.toolset_version}")
    if len(candidates) > 1:
        raise PackagingError("CRT_AMBIGUOUS: " + ", ".join(map(str, candidates)))
    crt_dir = candidates[0]
    dlls = sorted(p for p in crt_dir.iterdir() if p.is_file() and p.suffix.lower() == ".dll")
    names = {path.name.lower() for path in dlls}
    missing = [name for name in REQUIRED_RUNTIME_DLLS if name not in names]
    if not dlls or missing:
        raise PackagingError(f"CRT_DLL_MISSING: {crt_dir} missing {', '.join(missing) or 'all DLLs'}")
    for dll in dlls:
        try:
            machine = pe_machine(dll)
        except PackagingError as error:
            raise PackagingError(f"CRT_ARCH_MISMATCH: {error}") from error
        if machine != PE_MACHINE_AMD64:
            raise PackagingError(
                f"CRT_ARCH_MISMATCH: {dll} is 0x{machine:04x}, expected 0x{PE_MACHINE_AMD64:04x}"
            )
    return crt_dir


def copy_runtime_crt(crt_dir, release_dir):
    for dll in sorted(
        path for path in Path(crt_dir).iterdir() if path.is_file() and path.suffix.lower() == ".dll"
    ):
        destination = Path(release_dir) / dll.name
        shutil.copy2(dll, destination)
        print(f"COPIED_RUNTIME_DLL={destination.name} source={dll}")


def log_build_metadata(metadata):
    print(f"CMAKE_GENERATOR={metadata.generator}")
    print(f"CMAKE_GENERATOR_INSTANCE={metadata.instance}")
    print(f"CMAKE_GENERATOR_PLATFORM={metadata.platform}")
    print(f"CMAKE_VS_PLATFORM_TOOLSET_VERSION={metadata.toolset_version}")
    print(f"CMAKE_CXX_COMPILER={metadata.compiler}")
    print(f"CMAKE_CXX_COMPILER_VERSION={metadata.compiler_version}")
    if metadata.cmake_command is not None:
        print(f"CMAKE_COMMAND={metadata.cmake_command}")
    print(f"CMAKE_VERSION={metadata.cmake_version}")


def diagnose_build_metadata(build_dir):
    try:
        metadata = load_build_metadata(build_dir)
    except PackagingError as error:
        print(f"BUILD_METADATA_DIAGNOSTIC_UNAVAILABLE: {error}")
        return
    log_build_metadata(metadata)


def prepare_candidate(mode, build_dir, release_dir):
    if mode not in ("development", "release"):
        raise PackagingError(f"PACKAGE_MODE_INVALID: unsupported mode {mode!r}")
    release_dir = Path(release_dir)
    if not release_dir.is_dir():
        raise PackagingError(f"PACKAGE_CONTENT_MISSING: Release directory not found: {release_dir}")
    metadata = load_build_metadata(build_dir)
    log_build_metadata(metadata)
    if mode == "release":
        crt_dir = select_runtime_crt(metadata)
        print(f"SELECTED_VS_INSTANCE={metadata.instance}")
        print(f"SELECTED_MSVC_TOOLSET={metadata.toolset_version}")
        print(f"SELECTED_VS_CRT={crt_dir}")
        copy_runtime_crt(crt_dir, release_dir)


def validate_extracted_tree(directory, mode):
    directory = Path(directory)
    if not directory.is_dir():
        raise PackagingError(f"SMOKE_CONTENT_MISSING: extracted directory not found: {directory}")
    required = list(REQUIRED_RELEASE_FILES)
    if mode == "release":
        required.extend(REQUIRED_RUNTIME_DLLS)
    for name in required:
        if not (directory / name).is_file():
            raise PackagingError(f"SMOKE_CONTENT_MISSING: {name} missing from {directory}")
    if not (directory / "data").is_dir():
        raise PackagingError(f"SMOKE_CONTENT_MISSING: data directory missing from {directory}")
    binaries = [directory / "Decaid.exe"] + sorted(
        path for path in directory.iterdir() if path.is_file() and path.suffix.lower() == ".dll"
    )
    for binary in binaries:
        try:
            machine = pe_machine(binary)
        except PackagingError as error:
            raise PackagingError(f"PE_ARCH_MISMATCH: {error}") from error
        if machine != PE_MACHINE_AMD64:
            raise PackagingError(
                f"PE_ARCH_MISMATCH: {binary} is 0x{machine:04x}, expected 0x{PE_MACHINE_AMD64:04x}"
            )


def _run_process(command, timeout):
    try:
        return subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise PackagingError(f"SMOKE_TIMEOUT: {command[0]} did not exit within {timeout:g}s") from error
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
            f"stdout={(completed.stdout or '').strip()!r} stderr={(completed.stderr or '').strip()!r}"
        )
    for line in (completed.stdout or "").splitlines():
        print(f"SMOKE_OUTPUT={line}")
    for line in (completed.stderr or "").splitlines():
        print(f"SMOKE_STDERR={line}")
    print(f"SMOKE_OK={executable} --print-storage-paths exit=0")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)
    prepare = subparsers.add_parser("prepare")
    prepare.add_argument("--mode", choices=("development", "release"), required=True)
    prepare.add_argument("--build-dir", type=Path, required=True)
    prepare.add_argument("--release-dir", type=Path, required=True)
    diagnose = subparsers.add_parser("diagnose")
    diagnose.add_argument("--build-dir", type=Path, required=True)
    verify = subparsers.add_parser("verify")
    verify.add_argument("--mode", choices=("development", "release"), required=True)
    verify.add_argument("--extracted-dir", type=Path, required=True)
    verify.add_argument("--timeout", type=float, default=SMOKE_TIMEOUT_SECONDS)
    args = parser.parse_args(argv)
    if args.command == "prepare":
        prepare_candidate(args.mode, args.build_dir, args.release_dir)
    elif args.command == "diagnose":
        diagnose_build_metadata(args.build_dir)
    else:
        verify_extracted(args.extracted_dir, mode=args.mode, timeout=args.timeout)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PackagingError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
