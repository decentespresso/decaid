"""Contract tests for the isolated Windows Server 2025 candidate path."""

import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_CI = ROOT / "scripts" / "ci"
WORKFLOW = ROOT / ".github" / "workflows" / "windows-2025-candidate.yml"
HELPER = SCRIPTS_CI / "package_windows_candidate.py"
DOC = ROOT / "doc" / "RELEASE.md"
TOOLSET = "14.44.35207"

sys.path.insert(0, str(SCRIPTS_CI))
import package_windows_candidate as candidate


def pe_bytes(machine=0x8664):
    data = bytearray(0x200)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 0x3C, 0x80)
    data[0x80:0x84] = b"PE\0\0"
    struct.pack_into("<H", data, 0x84, machine)
    return bytes(data)


def write_pe(path, machine=0x8664):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(pe_bytes(machine))
    return path


def write_text(path, text, executable=False):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    if executable:
        path.chmod(0o755)
    return path


def make_instance(root, relative="VS/2022/BuildTools", toolsets=(TOOLSET,), host="Hostx64"):
    instance = Path(root) / relative
    for toolset in toolsets:
        write_pe(instance / "VC/Tools/MSVC" / toolset / f"bin/{host}/x64/cl.exe")
    write_text(
        instance / "Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe",
        "#!/usr/bin/env bash\necho 'cmake version 3.31.6'\n",
        executable=True,
    )
    return instance


def add_redist(instance, toolset=TOOLSET, crt_name="Microsoft.VC143.CRT", dll_machine=0x8664,
               dll_names=("msvcp140.dll", "vcruntime140.dll")):
    crt = instance / "VC/Redist/MSVC" / toolset / "x64" / crt_name
    crt.mkdir(parents=True, exist_ok=True)
    for name in dll_names:
        write_pe(crt / name, dll_machine)
    return crt


def mapping(instance, toolset=TOOLSET):
    return {
        "VCToolsInstallDir": str(instance / "VC/Tools/MSVC" / toolset),
        "VCToolsRedistDir": str(instance / "VC/Redist/MSVC" / toolset),
    }


def write_build_metadata(build_dir, instance, toolset=TOOLSET, compiler_path=None,
                         instance_value=None, generator="Visual Studio 17 2022", platform="x64",
                         host="Hostx64", compiler_version=None,
                         cache_cmake_version=("3", "31", "6")):
    build_dir = Path(build_dir)
    compiler = compiler_path or instance / "VC/Tools/MSVC" / toolset / f"bin/{host}/x64/cl.exe"
    _, minor, patch = toolset.split(".")
    cache_value = str(instance) if instance_value is None else instance_value
    cache_lines = [
        "// fixture cache",
        f"CMAKE_GENERATOR:INTERNAL={generator}",
        f"CMAKE_GENERATOR_INSTANCE:INTERNAL={cache_value}",
        f"CMAKE_GENERATOR_PLATFORM:INTERNAL={platform}",
        f"CMAKE_COMMAND:INTERNAL={instance}/Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe",
    ]
    if cache_cmake_version is not None:
        cache_major, cache_minor, cache_patch = cache_cmake_version
        cache_lines.extend((
            f"CMAKE_CACHE_MAJOR_VERSION:INTERNAL={cache_major}",
            f"CMAKE_CACHE_MINOR_VERSION:INTERNAL={cache_minor}",
            f"CMAKE_CACHE_PATCH_VERSION:INTERNAL={cache_patch}",
        ))
    write_text(build_dir / "CMakeCache.txt", "\n".join(cache_lines))
    if compiler_version is None:
        compiler_version = f"19.{minor}.{patch}.0"
    write_text(build_dir / "CMakeFiles/3.31.6-msvc3/CMakeCXXCompiler.cmake", "\n".join((
        f'set(CMAKE_CXX_COMPILER "{compiler}")',
        f'set(CMAKE_CXX_COMPILER_VERSION "{compiler_version}")',
        'set(CMAKE_CXX_COMPILER_ID "MSVC")',
        f'set(CMAKE_VS_PLATFORM_NAME "{platform}")',
        'set(CMAKE_VS_PLATFORM_TOOLSET "v143")',
    )))
    return build_dir


def workflow_steps(text):
    matches = list(re.finditer(r"(?m)^      - name: (.+)$", text))
    steps = []
    for index, match in enumerate(matches):
        end = matches[index + 1].start() if index + 1 < len(matches) else len(text)
        steps.append((match.group(1).strip(), text[match.start():end]))
    return steps


def workflow_python_block(workflow, marker):
    lines = workflow.splitlines()
    start = next(index for index, line in enumerate(lines) if marker in line)
    body = []
    for line in lines[start + 1:]:
        if line.strip() == "PY":
            break
        body.append(line)
    return textwrap.dedent("\n".join(body)) + "\n"


def make_release_dir(root):
    release = Path(root) / "Release"
    write_pe(release / "Decaid.exe")
    write_pe(release / "flutter_windows.dll")
    write_text(release / "data/flutter_assets/AssetManifest.bin", "fixture asset")
    return release


SMOKE_SCRIPT = """import os
import sys
import time
if sys.argv[1:] != ["--print-storage-paths"]:
    sys.exit(7)
if os.environ.get("FAKE_DECAID_MODE") == "fail":
    sys.exit(3)
if os.environ.get("FAKE_DECAID_MODE") == "sleep":
    time.sleep(10)
print("support: /tmp/decaid/support")
"""


def make_smoke_dir(root, mode="release"):
    extract = Path(root) / "extracted"
    write_pe(extract / "Decaid.exe")
    write_text(extract / "smoke.py", SMOKE_SCRIPT)
    write_pe(extract / "flutter_windows.dll")
    write_text(extract / "data/flutter_assets/AssetManifest.bin", "fixture asset")
    if mode == "release":
        write_pe(extract / "vcruntime140.dll")
        write_pe(extract / "msvcp140.dll")
    return extract


class CandidateTest(unittest.TestCase):
    def assert_rejected(self, marker, action, fail_marker="CRT_UNSAFE_SELECTION_ACCEPTED"):
        try:
            value = action()
        except candidate.PackagingError as error:
            self.assertIn(marker, str(error))
        else:
            self.fail(f"{fail_marker}: expected {marker}, got {value!r}")


class CrtSelectionTest(CandidateTest):
    def test_selects_exact_mapped_runtime_for_toolset_and_alternate_path(self):
        cases = (
            ("VS/2022/BuildTools", ("14.44.35112", "14.44.35207"), "14.44.35112"),
            ("Custom Root/Microsoft Visual Studio/2026/Community",
             ("14.42.34433", "14.44.35207"), "14.44.35207"),
        )
        for relative, toolsets, selected in cases:
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory, relative, toolsets)
                crts = {name: add_redist(instance, name) for name in toolsets}
                metadata = candidate.load_build_metadata(
                    write_build_metadata(Path(directory) / "build", instance, selected)
                )
                with mock.patch.object(candidate, "query_vcvars", return_value=mapping(instance, selected)):
                    self.assertEqual(candidate.select_runtime_crt(metadata), crts[selected])

    def test_selects_mapped_redist_with_distinct_patch(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, toolsets=("14.44.35112", TOOLSET))
            redist = add_redist(instance, "14.44.35112")
            metadata = candidate.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, TOOLSET)
            )
            values = mapping(instance, TOOLSET)
            values["VCToolsRedistDir"] = str(instance / "VC/Redist/MSVC/14.44.35112") + "/"
            with mock.patch.object(candidate, "query_vcvars", return_value=values):
                self.assertEqual(candidate.select_runtime_crt(metadata), redist)

    def test_vcvars_query_uses_selected_instance_and_full_toolset(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            write_text(instance / "VC/Auxiliary/Build/vcvarsall.bat", "@echo off\r\n")
            stdout = (
                "** Visual Studio Developer Command Prompt **\r\n"
                f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}/\r\n"
                f"VCToolsRedistDir={instance}/VC/Redist/MSVC/{TOOLSET}/\r\n"
            )
            completed = subprocess.CompletedProcess([], 0, stdout=stdout, stderr="")
            with mock.patch.dict(
                os.environ,
                {
                    "VCToolsInstallDir": "/inherited-install",
                    "vctoolsredistdir": "/inherited-redist",
                    "KEEP_ENV": "kept",
                },
            ):
                with mock.patch.object(candidate.subprocess, "run", return_value=completed) as run:
                    values = candidate.query_vcvars(instance, TOOLSET)
            command = run.call_args.args[0]
            env = run.call_args.kwargs.get("env")
            self.assertIn(str(instance / "VC/Auxiliary/Build/vcvarsall.bat"), command)
            self.assertIn(f"x64 -vcvars_ver={TOOLSET}", command)
            self.assertNotIn(">nul", command)
            self.assertIsNotNone(env)
            lower_keys = {key.lower() for key in env}
            self.assertNotIn("vctoolsinstalldir", lower_keys)
            self.assertNotIn("vctoolsredistdir", lower_keys)
            self.assertEqual(env.get("KEEP_ENV"), "kept")
            self.assertTrue(values["VCToolsInstallDir"].endswith(f"/MSVC/{TOOLSET}/"))
            failure = subprocess.CompletedProcess([], 1, stdout="vcvars stdout", stderr="failed")
            with mock.patch.object(candidate.subprocess, "run", return_value=failure):
                try:
                    candidate.query_vcvars(instance, TOOLSET)
                except candidate.PackagingError as error:
                    message = str(error)
                else:
                    self.fail("TOOLCHAIN_MAPPING_FAILED expected")
            self.assertIn("TOOLCHAIN_MAPPING_FAILED", message)
            self.assertIn("vcvars stdout", message)
            self.assertIn("failed", message)
            missing_redist = subprocess.CompletedProcess(
                [], 0, stdout=f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}\r\n", stderr=""
            )
            with mock.patch.object(candidate.subprocess, "run", return_value=missing_redist):
                self.assert_rejected(
                    "TOOLCHAIN_MAPPING_MISSING", lambda: candidate.query_vcvars(instance, TOOLSET)
                )
            duplicate = subprocess.CompletedProcess(
                [],
                0,
                stdout=(
                    f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}\r\n"
                    f"VCToolsRedistDir={instance}/VC/Redist/MSVC/{TOOLSET}\r\n"
                    f"VCToolsRedistDir={instance}/VC/Redist/MSVC/14.44.35112\r\n"
                ),
                stderr="",
            )
            with mock.patch.object(candidate.subprocess, "run", return_value=duplicate):
                self.assert_rejected(
                    "TOOLCHAIN_MAPPING_DUPLICATE", lambda: candidate.query_vcvars(instance, TOOLSET)
                )

    def test_rejects_missing_vcvars_mapping(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            metadata = candidate.load_build_metadata(write_build_metadata(Path(directory) / "build", instance))
            self.assert_rejected("TOOLCHAIN_MAPPING_MISSING", lambda: candidate.select_runtime_crt(metadata))

    def test_rejects_mapped_toolset_or_redist_conflict(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, toolsets=("14.44.35112", TOOLSET))
            add_redist(instance, "14.44.35112")
            add_redist(instance, TOOLSET)
            metadata = candidate.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, TOOLSET)
            )
            conflicting = mapping(instance, TOOLSET)
            conflicting["VCToolsInstallDir"] = mapping(instance, "14.44.35112")["VCToolsInstallDir"]
            with mock.patch.object(candidate, "query_vcvars", return_value=conflicting):
                self.assert_rejected("TOOLCHAIN_MISMATCH", lambda: candidate.select_runtime_crt(metadata))

    def test_rejects_unsafe_redist_mappings(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, toolsets=(TOOLSET, "14.43.34433"))
            add_redist(instance, TOOLSET)
            add_redist(instance, "14.43.34433")
            other = make_instance(directory, "VS/Other")
            add_redist(other, "14.44.35112")
            (instance / "VC/Redist/MSVC/latest").mkdir(parents=True)
            (instance / "VC/Redist/MSVC/14.44.35112/nested").mkdir(parents=True)
            metadata = candidate.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, TOOLSET)
            )
            cases = (
                ("relative", "VC/Redist/MSVC/14.44.35207", "TOOLCHAIN_MISMATCH"),
                ("outside-instance", str(other / "VC/Redist/MSVC/14.44.35112"), "TOOLCHAIN_MISMATCH"),
                ("non-immediate", str(instance / "VC/Redist/MSVC/14.44.35112/nested"),
                 "TOOLCHAIN_MISMATCH"),
                ("non-numeric", str(instance / "VC/Redist/MSVC/latest"), "TOOLCHAIN_MISMATCH"),
                ("wrong-minor", str(instance / "VC/Redist/MSVC/14.43.34433"), "TOOLCHAIN_MISMATCH"),
                ("missing-directory", str(instance / "VC/Redist/MSVC/14.44.99999"),
                 "CRT_MISSING"),
            )
            for label, redist_dir, marker in cases:
                values = mapping(instance, TOOLSET)
                values["VCToolsRedistDir"] = redist_dir
                with self.subTest(label=label), mock.patch.object(
                    candidate, "query_vcvars", return_value=values
                ):
                    self.assert_rejected(marker, lambda: candidate.select_runtime_crt(metadata))

    def test_rejects_missing_ambiguous_wrong_arch_and_incomplete_crt(self):
        cases = (
            ("missing", "CRT_MISSING", None),
            ("ambiguous", "CRT_AMBIGUOUS", "ambiguous"),
            ("wrong-arch", "CRT_ARCH_MISMATCH", {"dll_machine": 0x014C}),
            ("missing-dll", "CRT_DLL_MISSING", {"dll_names": ("vcruntime140.dll",)}),
        )
        for label, marker, options in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                if options == "ambiguous":
                    add_redist(instance, crt_name="Microsoft.VC142.CRT")
                    add_redist(instance, crt_name="Microsoft.VC143.CRT")
                elif options:
                    add_redist(instance, **options)
                metadata = candidate.load_build_metadata(write_build_metadata(Path(directory) / "build", instance))
                with mock.patch.object(candidate, "query_vcvars", return_value=mapping(instance)):
                    self.assert_rejected(marker, lambda: candidate.select_runtime_crt(metadata))

    def test_rejects_invalid_build_metadata(self):
        cases = (
            ("missing-cache", None, "BUILD_METADATA_MISSING"),
            ("missing-instance", {"instance_value": ""}, "TOOLCHAIN_METADATA_MISSING"),
            ("generator", {"generator": "Ninja"}, "BUILD_METADATA_INVALID"),
            ("platform", {"platform": "Win32"}, "BUILD_METADATA_INVALID"),
        )
        for label, options, marker in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                build_dir = (
                    Path(directory) / "missing"
                    if options is None
                    else write_build_metadata(Path(directory) / "build", instance, **options)
                )
                self.assert_rejected(marker, lambda: candidate.load_build_metadata(build_dir))
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, "VS/A")
            other = make_instance(directory, "VS/B")
            build_dir = write_build_metadata(
                Path(directory) / "build", instance,
                compiler_path=other / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx64/x64/cl.exe",
            )
            self.assert_rejected("TOOLCHAIN_MISMATCH", lambda: candidate.load_build_metadata(build_dir))

    def test_accepts_official_hostx86_x64_compiler_and_rejects_x86_target(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, host="Hostx86")
            metadata = candidate.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, host="Hostx86")
            )
            self.assertEqual(
                metadata.compiler,
                instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx86/x64/cl.exe",
            )
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            write_pe(instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx86/x86/cl.exe")
            build_dir = write_build_metadata(
                Path(directory) / "build",
                instance,
                compiler_path=instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx86/x86/cl.exe",
            )
            self.assert_rejected(
                "TOOLCHAIN_METADATA_MISSING", lambda: candidate.load_build_metadata(build_dir)
            )


class PrepareTest(CandidateTest):
    def test_release_prepare_copies_mapped_crt_and_development_does_not(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            add_redist(instance)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            release = make_release_dir(directory)
            with mock.patch.object(candidate, "query_vcvars", return_value=mapping(instance)):
                candidate.prepare_candidate("release", build_dir, release)
            self.assertTrue((release / "vcruntime140.dll").is_file())
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            release = make_release_dir(directory)
            with mock.patch.object(candidate, "query_vcvars", side_effect=AssertionError("queried")):
                candidate.prepare_candidate("development", build_dir, release)
            self.assertFalse((release / "vcruntime140.dll").exists())
            result = subprocess.run(
                [sys.executable, str(HELPER), "prepare", "--mode", "development",
                 "--build-dir", str(build_dir), "--release-dir", str(release)],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            for expected in (
                f"CMAKE_GENERATOR_INSTANCE={instance}",
                f"CMAKE_VS_PLATFORM_TOOLSET_VERSION={TOOLSET}",
                "CMAKE_CXX_COMPILER_VERSION=19.44.35207.0",
                "CMAKE_COMMAND=", "CMAKE_VERSION=3.31.6",
            ):
                self.assertIn(expected, result.stdout)
            self.assertNotIn("unavailable", result.stdout)

    def test_prepare_rejects_missing_or_invalid_toolchain_version_evidence(self):
        cases = (
            ("missing-compiler-version", {"compiler_version": ""},
             "COMPILER_VERSION_MISSING"),
            ("malformed-compiler-version", {"compiler_version": "19.44"},
             "COMPILER_VERSION_INVALID"),
            ("missing-cmake-version", {"cache_cmake_version": None},
             "CMAKE_VERSION_MISSING"),
            ("non-numeric-cmake-version", {"cache_cmake_version": ("3", "31", "x")},
             "CMAKE_VERSION_INVALID"),
        )
        for label, options, marker in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                build_dir = write_build_metadata(Path(directory) / "build", instance, **options)
                release = make_release_dir(directory)
                self.assert_rejected(
                    marker,
                    lambda: candidate.prepare_candidate("development", build_dir, release),
                    "VERSION_EVIDENCE_ACCEPTED",
                )

    def test_diagnose_logs_metadata_and_survives_missing_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            result = subprocess.run(
                [sys.executable, str(HELPER), "diagnose", "--build-dir", str(build_dir)],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            for expected in (
                f"CMAKE_GENERATOR_INSTANCE={instance}",
                f"CMAKE_VS_PLATFORM_TOOLSET_VERSION={TOOLSET}",
                "CMAKE_CXX_COMPILER=",
                "CMAKE_VERSION=3.31.6",
            ):
                self.assertIn(expected, result.stdout)
            missing = subprocess.run(
                [sys.executable, str(HELPER), "diagnose", "--build-dir",
                 str(Path(directory) / "missing")],
                capture_output=True, text=True,
            )
            self.assertEqual(missing.returncode, 0, missing.stderr)
            self.assertIn("BUILD_METADATA_DIAGNOSTIC_UNAVAILABLE", missing.stdout)

    def test_prepare_rejects_bad_crt_before_copying(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            add_redist(instance, dll_machine=0x014C)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            release = make_release_dir(directory)
            with mock.patch.object(candidate, "query_vcvars", return_value=mapping(instance)):
                self.assert_rejected(
                    "CRT_ARCH_MISMATCH",
                    lambda: candidate.prepare_candidate("release", build_dir, release),
                )
            self.assertFalse((release / "vcruntime140.dll").exists())


class SmokeTest(CandidateTest):
    def setUp(self):
        real_run = candidate._run_process

        def run_fixture(command, timeout):
            script = Path(command[0]).with_name("smoke.py")
            if script.exists():
                command = [sys.executable, str(script), *command[1:]]
            return real_run(command, timeout)

        patcher = mock.patch.object(candidate, "_run_process", side_effect=run_fixture)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_smoke_passes_on_clean_extraction(self):
        for mode in ("release", "development"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                candidate.verify_extracted(
                    make_smoke_dir(Path(directory) / mode, mode=mode), mode=mode, timeout=5.0
                )

    def test_smoke_rejects_nonzero_exit_and_timeout(self):
        previous = os.environ.get("FAKE_DECAID_MODE")
        try:
            for fixture_mode, timeout, marker in (
                ("fail", 5.0, "SMOKE_FAILED"),
                ("sleep", 0.5, "SMOKE_TIMEOUT"),
            ):
                with self.subTest(marker=marker), tempfile.TemporaryDirectory() as directory:
                    extract = make_smoke_dir(directory)
                    os.environ["FAKE_DECAID_MODE"] = fixture_mode
                    started = time.monotonic()
                    self.assert_rejected(
                        marker, lambda: candidate.verify_extracted(extract, "release", timeout),
                        "SMOKE_FAILURE_IGNORED",
                    )
                    self.assertLess(time.monotonic() - started, 5.0)
        finally:
            if previous is None:
                os.environ.pop("FAKE_DECAID_MODE", None)
            else:
                os.environ["FAKE_DECAID_MODE"] = previous

    def test_smoke_rejects_missing_content_and_wrong_architecture(self):
        with tempfile.TemporaryDirectory() as directory:
            extract = make_smoke_dir(directory)
            (extract / "data/flutter_assets/AssetManifest.bin").unlink()
            (extract / "data/flutter_assets").rmdir()
            (extract / "data").rmdir()
            self.assert_rejected(
                "SMOKE_CONTENT_MISSING", lambda: candidate.verify_extracted(extract, "release", 5.0)
            )
        for label, mutate, marker in (
            ("wrong-arch", lambda path: write_pe(path / "Decaid.exe", 0x014C), "PE_ARCH_MISMATCH"),
            ("missing-dll", lambda path: (path / "vcruntime140.dll").unlink(), "SMOKE_CONTENT_MISSING"),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                extract = make_smoke_dir(directory)
                mutate(extract)
                self.assert_rejected(marker, lambda: candidate.verify_extracted(extract, "release", 5.0))


class WorkflowContractTest(unittest.TestCase):
    def setUp(self):
        self.workflow = WORKFLOW.read_text(encoding="utf-8")
        self.helper = HELPER.read_text(encoding="utf-8")

    def test_workflow_is_manual_read_only_and_non_publishing(self):
        for expected in ("workflow_dispatch:", "permissions:\n  contents: read\n",
                         "runs-on: windows-2025", "persist-credentials: false"):
            self.assertIn(expected, self.workflow)
        for forbidden in ("contents: write", "secrets.", "windows-2022", "windows-latest",
                          "pull_request:", "  push:", "schedule:", "gh release", "git tag",
                          "git push", "action-gh-release", "create-release"):
            self.assertNotIn(forbidden, self.workflow)

    def test_workflow_uses_flutter_action_cache_outputs_without_marker_cache(self):
        for expected in (
            "mode: [development, release]", "setup: [cold, cached]",
            "FLUTTER_VERSION: '3.47.9'",
            "flutter-version: ${{ env.FLUTTER_VERSION }}", "cache: false", "pub-cache: false",
            "decaid-flutter-cold-${{ github.run_id }}-${{ github.run_attempt }}",
            "steps.flutter-cached.outputs.CACHE-HIT",
            "steps.flutter-cached.outputs.PUB-CACHE-HIT",
            'if [[ "$CACHE_HIT" == "true" && "$PUB_CACHE_HIT" == "true" ]]; then',
            "state=hit", "state=warm-up",
        ):
            self.assertIn(expected, self.workflow)
        for forbidden in ("actions/cache", "decaid-flutter-cache-state"):
            self.assertNotIn(forbidden, self.workflow)

    def test_flutter_version_check_compares_parsed_json_without_shell_capture(self):
        steps = workflow_steps(self.workflow)
        matches = [body for name, body in steps if name == "Verify pinned Flutter version"]
        if len(matches) != 1:
            self.fail("FLUTTER_VERSION_CHECK_REGRESSION: expected one verification step")
        body = matches[0]
        if 'python - "$RUNNER_TEMP/decaid-flutter-version.json" <<\'PY\'' not in body:
            self.fail("FLUTTER_VERSION_CHECK_REGRESSION: version JSON is not parsed in Python")
        if "reported=\"$(" in body or "set -euo pipefail" not in body:
            self.fail("FLUTTER_VERSION_CHECK_REGRESSION: shell capture or pipefail regression")
        script = workflow_python_block(
            self.workflow,
            'python - "$RUNNER_TEMP/decaid-flutter-version.json" <<\'PY\'',
        )

        def run(content):
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "flutter-version.json"
                path.write_bytes(content)
                return subprocess.run(
                    [sys.executable, "-", str(path)],
                    input=script,
                    capture_output=True,
                    text=True,
                    env={**os.environ, "FLUTTER_VERSION": "3.47.9",
                         "FLUTTER_ROOT": "/tmp/flutter"},
                )

        ok = run(b'{\r\n  "frameworkVersion": "3.47.9",\r\n  "channel": "stable"\r\n}\r\n')
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertIn("FLUTTER_VERSION=3.47.9", ok.stdout)
        self.assertIn("FLUTTER_ROOT=/tmp/flutter", ok.stdout)
        for label, content in (
            ("wrong-version", b'{\r\n  "frameworkVersion": "3.47.8"\r\n}\r\n'),
            ("cr-in-version", b'{"frameworkVersion": "3.47.9\\r"}\r\n'),
            ("missing-field", b'{"channel": "stable"}\r\n'),
        ):
            with self.subTest(label=label):
                failed = run(content)
                if failed.returncode == 0:
                    self.fail(f"FLUTTER_VERSION_CHECK_ACCEPTED: {label}")
                self.assertIn("FLUTTER_VERSION_MISMATCH", failed.stderr)

    def test_workflow_uses_locked_pub_deps_json_without_custom_parsers(self):
        for expected in (
            "flutter pub get --enforce-lockfile",
            'flutter pub deps --json > "$RUNNER_TEMP/decaid-pub-deps.json"',
            'python - "$RUNNER_TEMP/decaid-pub-deps.json" <<\'PY\'',
            "sys.argv[1]", "LOCKED_NATIVE_PLUGIN_VERSION", "flutter_inappwebview_windows",
            "0.7.0-beta.3", "permission_handler_windows", "0.2.1",
        ):
            self.assertIn(expected, self.workflow)
        for forbidden in ("urlparse", "unquote(", "package_config.json", "pubspec.lock", ".dart_tool"):
            self.assertNotIn(forbidden, self.workflow)
            self.assertNotIn(forbidden, self.helper)
        for forbidden in ("subprocess", '["dart"', "dart pub deps"):
            self.assertNotIn(forbidden, self.workflow)

    def test_locked_pub_deps_checker_reads_passed_file_without_dart(self):
        script = workflow_python_block(
            self.workflow,
            'python - "$RUNNER_TEMP/decaid-pub-deps.json" <<\'PY\'',
        )
        valid = [
            {"name": "flutter_inappwebview_windows", "version": "0.7.0-beta.3",
             "source": "hosted"},
            {"name": "permission_handler_windows", "version": "0.2.1", "source": "hosted"},
        ]

        def run(payload):
            with tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "deps.json"
                path.write_text(json.dumps({"packages": payload}), encoding="utf-8")
                return subprocess.run(
                    [sys.executable, "-", str(path)],
                    input=script,
                    capture_output=True,
                    text=True,
                )

        ok = run(valid)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertIn("LOCKED_NATIVE_PLUGIN=flutter_inappwebview_windows", ok.stdout)
        self.assertIn("LOCKED_NATIVE_PLUGIN=permission_handler_windows", ok.stdout)
        for label, payload, marker in (
            ("missing", valid[:1], "LOCKED_NATIVE_PLUGIN_MISSING"),
            ("version", [valid[0], {**valid[1], "version": "0.2.0"}],
             "LOCKED_NATIVE_PLUGIN_VERSION"),
            ("source", [valid[0], {**valid[1], "source": "path"}],
             "LOCKED_NATIVE_PLUGIN_SOURCE"),
        ):
            with self.subTest(label=label):
                failed = run(payload)
                self.assertNotEqual(failed.returncode, 0)
                self.assertIn(marker, failed.stderr)

    def test_workflow_bootstraps_zip_and_checks_precedence_in_separate_steps(self):
        steps = workflow_steps(self.workflow)
        bootstrap = [(i, body) for i, (_, body) in enumerate(steps)
                     if "scripts/ci/ensure-windows-unzip.sh" in body]
        precedence = [(i, body) for i, (_, body) in enumerate(steps)
                      if "command -v unzip" in body]
        self.assertEqual(len(bootstrap), 1)
        self.assertEqual(len(precedence), 1)
        bootstrap_index, bootstrap_body = bootstrap[0]
        precedence_index, precedence_body = precedence[0]
        self.assertLess(bootstrap_index, precedence_index)
        self.assertEqual(bootstrap_body.count("scripts/ci/ensure-windows-unzip.sh"), 2)
        self.assertIn("bash scripts/ci/ensure-windows-unzip.sh --force", bootstrap_body)
        for forbidden in ("command -v unzip", "test-windows-unzip.sh", "cmp ", "continue-on-error"):
            self.assertNotIn(forbidden, bootstrap_body)
        self.assertIn("set -euo pipefail", bootstrap_body)
        for expected in (
            'expected="$(cygpath -u "$RUNNER_TEMP")/decaid-ci-bin/unzip"',
            'actual="$(command -v unzip)"',
            'cmp "$expected" scripts/ci/windows-unzip',
            "bash scripts/ci/test-windows-unzip.sh",
            "set -euo pipefail",
        ):
            self.assertIn(expected, precedence_body)
        for forbidden in ("ensure-windows-unzip.sh", "continue-on-error", "|| true"):
            self.assertNotIn(forbidden, precedence_body)

    def test_workflow_logs_build_metadata_only_after_failed_build(self):
        steps = workflow_steps(self.workflow)
        build = [(i, body) for i, (_, body) in enumerate(steps)
                 if "./flutter_with_commit.sh build windows --release" in body]
        self.assertEqual(len(build), 1)
        build_index, build_body = build[0]
        self.assertIn("id: build", build_body)
        self.assertNotIn("continue-on-error", build_body)
        self.assertNotIn("|| true", build_body)
        diagnostic = [(i, body) for i, (_, body) in enumerate(steps)
                      if "diagnose --build-dir build/windows/x64" in body]
        self.assertEqual(len(diagnostic), 1)
        diagnostic_index, diagnostic_body = diagnostic[0]
        self.assertGreater(diagnostic_index, build_index)
        self.assertIn("if: failure() && steps.build.outcome == 'failure'", diagnostic_body)
        self.assertIn("CMakeCache.txt", diagnostic_body)
        self.assertNotIn("continue-on-error", diagnostic_body)
        prepare_index = next(
            i for i, (_, body) in enumerate(steps)
            if "package_windows_candidate.py prepare" in body
        )
        self.assertLess(diagnostic_index, prepare_index)

    def test_workflow_uses_wrapper_fetch_chain_once(self):
        for command in (
            "./scripts/fetch_dye2_plugin.sh", "./scripts/fetch_shot_upload_plugin.sh",
            "./scripts/fetch_dcamp_plugin.sh", "./flutter_with_commit.sh build windows --release",
        ):
            self.assertEqual(self.workflow.count(command), 1, command)
        self.assertNotIn("scripts/fetch_auto_flow_cal_plugin.py", self.workflow)
        for expected in ("assets/plugins/auto-flow-cal.reaplugin/manifest.json",
                         "assets/bundled_skins/manifest.json"):
            self.assertIn(expected, self.workflow)

    def test_workflow_archives_verifies_and_hashes_before_upload(self):
        sequence = (
            "python tool/ci/test_windows_candidate.py",
            "package_windows_candidate.py prepare",
            "Compress-Archive -Path build/windows/x64/runner/Release/*",
            "Expand-Archive -Path $zip -DestinationPath $extract",
            "package_windows_candidate.py verify",
            "Get-FileHash -Algorithm SHA256",
            "uses: actions/upload-artifact@v7",
        )
        positions = [self.workflow.index(item) for item in sequence]
        self.assertEqual(positions, sorted(positions))
        self.assertEqual(self.workflow.count("if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }"), 3)
        for expected in (
            "decaid-windows-x64-v0.0.0-dryrun.zip",
            "decaid-candidate-extract-${{ github.run_id }}-${{ github.run_attempt }}-${{ matrix.mode }}-${{ matrix.setup }}",
            "if (Test-Path $extract) { throw",
            "name: windows-2025-candidate-${{ matrix.mode }}-${{ matrix.setup }}",
            "ImageOS", "ImageVersion", "vswhere.exe", "VS_INSTANCE=", "FLUTTER_VERSION=",
            "LOCKED_NATIVE_PLUGIN=", "FETCH_CHAIN=", "CLEAN_EXTRACTION_DIR=",
            "scripts/ci/ensure-windows-unzip.sh --force", "scripts/ci/test-windows-unzip.sh",
            'cmp "$expected" scripts/ci/windows-unzip', "--build-dir build/windows/x64",
            "--release-dir build/windows/x64/runner/Release", "--timeout 60",
        ):
            self.assertIn(expected, self.workflow)
        for forbidden in (
            "Remove-Item", "rmtree", "shutil.rmtree", "clean_extract", "create_archive",
            "zipfile", "extractall", "Visual Studio/2022/Enterprise", "Visual Studio\\\\2022\\\\Enterprise",
        ):
            self.assertNotIn(forbidden, self.workflow)
            self.assertNotIn(forbidden, self.helper)
        steps = workflow_steps(self.workflow)
        upload_index = next(
            index for index, (_, body) in enumerate(steps)
            if "uses: actions/upload-artifact@v7" in body
        )
        for marker in (
            "python scripts/ci/package_windows_candidate.py prepare",
            "Compress-Archive -Path build/windows/x64/runner/Release/*",
            "Expand-Archive -Path $zip -DestinationPath $extract",
            "python scripts/ci/package_windows_candidate.py verify",
            "Get-FileHash -Algorithm SHA256",
            "uses: actions/upload-artifact@v7",
        ):
            matches = [(index, body) for index, (_, body) in enumerate(steps)
                       if marker in body]
            if len(matches) != 1:
                self.fail(f"UPLOAD_GATE_REGRESSION: expected one {marker!r} step")
            index, body = matches[0]
            if index > upload_index:
                self.fail(f"UPLOAD_GATE_REGRESSION: {marker!r} runs after upload")
            for line in body.splitlines():
                if line.strip().startswith(("if:", "continue-on-error:")):
                    self.fail(
                        f"UPLOAD_GATE_REGRESSION: {marker!r} has {line.strip()!r}"
                    )


class DocumentationTest(unittest.TestCase):
    def test_document_describes_candidate_evidence_and_rollback(self):
        document = DOC.read_text(encoding="utf-8")
        for expected in (
            ".github/workflows/windows-2025-candidate.yml", "windows-2022", "rollback",
            "Windows 10", "Windows 11", "SHA-256", "--print-storage-paths", "WebView2",
            "FLUTTER_CACHE_STATE", "warm-up", "CACHE_HIT", "PUB_CACHE_HIT",
            "0.7.0-beta.3", "0.2.1", "default branch", "maintainer",
            "flutter pub deps --json", "diagnose --build-dir", "Hostx86/x64",
            "CMAKE_CACHE_MAJOR_VERSION",
        ):
            self.assertIn(expected, document)


if __name__ == "__main__":
    unittest.main()
