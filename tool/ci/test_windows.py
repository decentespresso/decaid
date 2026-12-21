"""Contract tests for the Windows Server 2025 CI toolchain and packaging path."""

import json
import os
import re
import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_CI = ROOT / "scripts" / "ci"
WORKFLOWS = ROOT / ".github" / "workflows"
DEVELOP_WORKFLOW = WORKFLOWS / "develop-builds.yml"
RELEASE_WORKFLOW = WORKFLOWS / "release.yml"
PR_CHECKS_WORKFLOW = WORKFLOWS / "pr-checks.yml"
CANDIDATE_FILES = (
    WORKFLOWS / "windows-2025-candidate.yml",
    SCRIPTS_CI / "package_windows_candidate.py",
    ROOT / "tool" / "ci" / "test_windows_candidate.py",
)
HELPER = SCRIPTS_CI / "package_windows.py"
RELEASE_DOC = ROOT / "doc" / "RELEASE.md"
PUBSPEC_LOCK = ROOT / "pubspec.lock"
WINDOWS_CMAKE = ROOT / "windows" / "CMakeLists.txt"
TOOLSET = "14.44.35207"
COROUTINE_DEFINE = "_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS"
PERMISSION_WINDOWS_SHA256 = "f411872409a099a7f4826f80cb98cb903317be890cbf8a2e6d062024cd88e4fb"
WEBVIEW_WINDOWS_SHA256 = "902edd6f6326952af822e21aa928f7426d723d45c94c15e6ce3c2d5640d28ad7"

sys.path.insert(0, str(SCRIPTS_CI))
import package_windows as windows


def pe_bytes(machine=0x8664):
    data = bytearray(0x200)
    data[:2] = b"MZ"
    struct.pack_into("<I", data, 0x3C, 0x80)
    data[0x80:0x84] = b"PE\0\0"
    struct.pack_into("<H", data, 0x84, machine)
    return bytes(data)


def write_bytes(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return path


def write_pe(path, machine=0x8664):
    return write_bytes(path, pe_bytes(machine))


def write_text(path, text):
    return write_bytes(path, text.encode("utf-8"))


MSBUILD_NAMESPACE = "http://schemas.microsoft.com/developer/msbuild/2003"


def vcxproj_text(platform_toolset="v143", namespace=MSBUILD_NAMESPACE, configurations=None):
    configurations = configurations or {
        "Debug|x64": platform_toolset,
        "Profile|x64": platform_toolset,
        "Release|x64": platform_toolset,
    }
    xmlns = f' xmlns="{namespace}"' if namespace else ""
    project_configurations = []
    property_groups = []
    for name, toolset in configurations.items():
        configuration, platform = name.split("|")
        project_configurations.append(
            f'    <ProjectConfiguration Include="{name}">\n'
            f"      <Configuration>{configuration}</Configuration>\n"
            f"      <Platform>{platform}</Platform>\n"
            "    </ProjectConfiguration>"
        )
        property_groups.append(
            "  <PropertyGroup "
            f"Condition=\"'$(Configuration)|$(Platform)'=='{name}'\" "
            "Label=\"Configuration\">\n"
            "    <ConfigurationType>Application</ConfigurationType>\n"
            f"    <PlatformToolset>{toolset}</PlatformToolset>\n"
            "  </PropertyGroup>"
        )
    project_configuration_xml = "\n".join(project_configurations)
    property_group_xml = "\n".join(property_groups)
    return (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        f'<Project DefaultTargets="Build" ToolsVersion="17.0"{xmlns}>\n'
        '  <ItemGroup Label="ProjectConfigurations">\n'
        f"{project_configuration_xml}\n"
        "  </ItemGroup>\n"
        '  <PropertyGroup Label="Globals">\n'
        "    <ProjectGuid>{11111111-1111-1111-1111-111111111111}</ProjectGuid>\n"
        "    <RootNamespace>Decaid</RootNamespace>\n"
        "  </PropertyGroup>\n"
        '  <Import Project="$(VCTargetsPath)\\Microsoft.Cpp.Default.props" />\n'
        f"{property_group_xml}\n"
        "</Project>\n"
    )


def write_vcxproj(path, platform_toolset="v143", namespace=MSBUILD_NAMESPACE, configurations=None):
    return write_text(path, vcxproj_text(platform_toolset, namespace, configurations))


def make_instance(root, relative="VS/2022/BuildTools", toolsets=(TOOLSET,), host="Hostx64"):
    instance = Path(root) / relative
    for toolset in toolsets:
        write_pe(instance / "VC/Tools/MSVC" / toolset / f"bin/{host}/x64/cl.exe")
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


def write_compiler_file(path, compiler, compiler_version, platform="x64", platform_toolset="v143"):
    return write_text(path, "\n".join((
        f'set(CMAKE_CXX_COMPILER "{compiler}")',
        f'set(CMAKE_CXX_COMPILER_VERSION "{compiler_version}")',
        'set(CMAKE_CXX_COMPILER_ID "MSVC")',
        f'set(CMAKE_VS_PLATFORM_NAME "{platform}")',
        f'set(CMAKE_VS_PLATFORM_TOOLSET "{platform_toolset}")',
    )))


def write_build_metadata(build_dir, instance, toolset=TOOLSET, compiler_path=None,
                         instance_value=None, generator="Visual Studio 17 2022", platform="x64",
                         host="Hostx64", compiler_version=None, cache_cmake_version=("3", "31", "6"),
                         platform_toolset="v143"):
    build_dir = Path(build_dir)
    compiler = compiler_path or instance / "VC/Tools/MSVC" / toolset / f"bin/{host}/x64/cl.exe"
    _, minor, patch = toolset.split(".")
    cache_lines = [
        "// fixture cache",
        f"CMAKE_GENERATOR:INTERNAL={generator}",
        f"CMAKE_GENERATOR_INSTANCE:INTERNAL={str(instance) if instance_value is None else instance_value}",
        f"CMAKE_GENERATOR_PLATFORM:INTERNAL={platform}",
        "CMAKE_GENERATOR_TOOLSET:INTERNAL=",
    ]
    if cache_cmake_version is not None:
        major, cache_minor, cache_patch = cache_cmake_version
        cache_lines += [
            f"CMAKE_CACHE_MAJOR_VERSION:INTERNAL={major}",
            f"CMAKE_CACHE_MINOR_VERSION:INTERNAL={cache_minor}",
            f"CMAKE_CACHE_PATCH_VERSION:INTERNAL={cache_patch}",
        ]
    write_text(build_dir / "CMakeCache.txt", "\n".join(cache_lines))
    write_compiler_file(
        build_dir / "CMakeFiles/3.31.6-msvc3/CMakeCXXCompiler.cmake", compiler,
        compiler_version if compiler_version is not None else f"19.{minor}.{patch}.0",
        platform=platform, platform_toolset=platform_toolset or "v143",
    )
    if platform_toolset is not None:
        write_vcxproj(build_dir / "runner/Decaid.vcxproj", platform_toolset)
    return build_dir


def make_release_dir(root):
    release = Path(root) / "Release"
    write_pe(release / "Decaid.exe")
    write_pe(release / "flutter_windows.dll")
    write_text(release / "data/flutter_assets/AssetManifest.bin", "fixture asset")
    return release


SMOKE_SCRIPT = (
    "import os, sys, time\n"
    "if sys.argv[1:] != ['--print-storage-paths']: sys.exit(7)\n"
    "mode = os.environ.get('FAKE_DECAID_MODE')\n"
    "if mode == 'fail':\n"
    "    sys.exit(3)\n"
    "elif mode == 'sleep':\n"
    "    time.sleep(10)\n"
    "elif mode == 'flush_hang':\n"
    "    for label in ('support', 'hive', 'drift', 'logs', 'plugins', 'webUi', 'temp'):\n"
    "        print(f'{label}: /tmp/decaid/{label}')\n"
    "    print('stderr: detail', file=sys.stderr)\n"
    "    sys.stdout.flush()\n"
    "    sys.stderr.flush()\n"
    "    time.sleep(10)\n"
    "elif mode == 'stderr_hang':\n"
    "    print('stderr: detail', file=sys.stderr)\n"
    "    sys.stderr.flush()\n"
    "    time.sleep(10)\n"
    "else:\n"
    "    print('support: /tmp/decaid/support')\n"
)

TIMEOUT_SUMMARY_RE = re.compile(
    r"SMOKE_TIMEOUT: (?P<command>.+?) bounded (?P<timeout>[0-9.]+)s wait did not finish; "
    r"stdout=(?P<stdout>unavailable|empty|present) "
    r"storage_path_markers=(?P<markers>[0-7])/7 "
    r"stderr=(?P<stderr>unavailable|empty|present)"
)


def parse_timeout_summary(case, message):
    match = TIMEOUT_SUMMARY_RE.fullmatch(message)
    if match is None:
        case.fail(
            "SMOKE_TIMEOUT_DIAGNOSTIC_MISSING: expected bounded wait summary with "
            f"stdout/markers/stderr fields, got {message!r}"
        )
    return match.groupdict()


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


def workflow_job_block(text, job_name, required=True):
    match = re.search(rf"(?m)^  {re.escape(job_name)}:\n", text)
    if match is None:
        if required:
            raise AssertionError(f"job {job_name!r} not found")
        return ""
    next_job = re.search(r"(?m)^  [A-Za-z0-9_-]+:\n", text[match.end():])
    end = match.end() + next_job.start() if next_job else len(text)
    return text[match.start():end]


def workflow_steps(block):
    matches = list(re.finditer(r"(?m)^      - name: (.+)$", block))
    ends = [match.start() for match in matches[1:]] + [len(block)]
    return [
        (match.group(1).strip(), block[match.start():end])
        for match, end in zip(matches, ends)
    ]


def workflow_step_body(block, label, step_name):
    matches = [body for name, body in workflow_steps(block) if name == step_name]
    if len(matches) != 1:
        raise AssertionError(f"WORKFLOW_STEP_MISSING: {label} expected one {step_name!r} step")
    return matches[0]


def workflow_git_diff_pathspecs(step_body, label):
    lines = step_body.splitlines()
    for index, line in enumerate(lines):
        if "git diff --quiet" not in line:
            continue
        command = line.strip()
        while command.endswith("\\"):
            index += 1
            if index >= len(lines):
                raise AssertionError(f"PATH_FILTER_INVALID: {label} unterminated git diff command")
            command = f"{command[:-1]} {lines[index].strip()}"
        match = re.search(r"--\s+(.+?)\s*;\s*then$", command)
        if match is None:
            raise AssertionError(f"PATH_FILTER_INVALID: {label} has no -- pathspec list")
        return shlex.split(match.group(1))
    raise AssertionError(f"PATH_FILTER_MISSING: {label} has no git diff --quiet command")


def assert_flutter_bootstrap_warmup(case, label, workflow_text):
    block = workflow_job_block(workflow_text, "build-windows")
    steps = [body for name, body in workflow_steps(block) if name == "Report Flutter setup"]
    if len(steps) != 1:
        case.fail(f"FLUTTER_BOOTSTRAP_WARMUP_MISSING: {label} has no single Report Flutter setup step")
    lines = [line.strip() for line in steps[0].splitlines()]
    warmups = [index for index, line in enumerate(lines) if line == "flutter --version"]
    captures = [
        index for index, line in enumerate(lines)
        if line.startswith("flutter --version --machine")
    ]
    if len(warmups) != 1 or len(captures) != 1 or warmups[0] > captures[0]:
        case.fail(
            f"FLUTTER_BOOTSTRAP_WARMUP_MISSING: {label} must run standalone "
            "flutter --version before flutter --version --machine"
        )


COROUTINE_PROBE = """foreach(target flutter_inappwebview_windows_plugin permission_handler_windows_plugin Decaid)
  if(TARGET ${target})
    get_target_property(defs ${target} COMPILE_DEFINITIONS)
    get_target_property(interface ${target} INTERFACE_COMPILE_DEFINITIONS)
    message(STATUS "FIXTURE_TARGET|${target}|${defs}|${interface}")
  endif()
endforeach()
"""


class WindowsTestBase(unittest.TestCase):
    def assert_rejected(self, marker, action, fail_marker="UNSAFE_SELECTION_ACCEPTED"):
        try:
            value = action()
        except windows.PackagingError as error:
            self.assertIn(marker, str(error))
        else:
            self.fail(f"{fail_marker}: expected {marker}, got {value!r}")

    def prepare_package(self, *args):
        function = getattr(windows, "prepare_package", None)
        if function is None:
            self.fail("PACKAGE_HELPER_RENAME_INCOMPLETE: package_windows.prepare_package missing")
        return function(*args)


class CrtSelectionTest(WindowsTestBase):
    def test_selects_mapped_runtime_for_toolset_alternate_path_and_distinct_patch(self):
        cases = (
            ("VS/2022/BuildTools", ("14.44.35112", "14.44.35207"), "14.44.35112"),
            ("Custom Root/Microsoft Visual Studio/2026/Community",
             ("14.42.34433", "14.44.35207"), "14.44.35207"),
        )
        for relative, toolsets, selected in cases:
            with self.subTest(relative=relative), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory, relative, toolsets)
                crts = {name: add_redist(instance, name) for name in toolsets}
                metadata = windows.load_build_metadata(
                    write_build_metadata(Path(directory) / "build", instance, selected)
                )
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance, selected)):
                    self.assertEqual(windows.select_runtime_crt(metadata), crts[selected])
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, toolsets=("14.44.35112", TOOLSET))
            redist = add_redist(instance, "14.44.35112")
            metadata = windows.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, TOOLSET)
            )
            values = mapping(instance, TOOLSET)
            values["VCToolsRedistDir"] = str(instance / "VC/Redist/MSVC/14.44.35112") + "/"
            with mock.patch.object(windows, "query_vcvars", return_value=values):
                self.assertEqual(windows.select_runtime_crt(metadata), redist)

    def test_release_crt_family_must_match_generated_project_platform_toolset(self):
        cases = (
            ("matching-v143", "v143", TOOLSET, "Microsoft.VC143.CRT", None),
            ("matching-v142", "v142", "14.29.30133", "Microsoft.VC142.CRT", None),
            ("sole-wrong-family-v143", "v143", TOOLSET, "Microsoft.VC142.CRT",
             "CRT_FAMILY_MISMATCH"),
            ("sole-wrong-family-v142", "v142", "14.29.30133", "Microsoft.VC143.CRT",
             "CRT_FAMILY_MISMATCH"),
        )
        for label, platform_toolset, toolset, crt_name, marker in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory, toolsets=(toolset,))
                crt = add_redist(instance, toolset=toolset, crt_name=crt_name)
                build_dir = write_build_metadata(
                    Path(directory) / "build", instance, toolset,
                    platform_toolset=platform_toolset,
                )
                metadata = windows.load_build_metadata(build_dir)
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance, toolset)):
                    if marker is None:
                        self.assertEqual(windows.select_runtime_crt(metadata), crt)
                    else:
                        self.assert_rejected(
                            marker, lambda: windows.select_runtime_crt(metadata),
                            "WRONG_CRT_FAMILY_ACCEPTED",
                        )

    def test_release_crt_reads_release_x64_platform_toolset_and_fails_closed(self):
        cases = (
            ("namespace-and-release-x64", MSBUILD_NAMESPACE,
             {"Debug|x64": "v142", "Profile|x64": "v142", "Release|x64": "v143"}),
            ("no-namespace", None, {"Release|x64": "v143"}),
            ("ignore-debug-and-win32", MSBUILD_NAMESPACE,
             {"Debug|x64": "v142", "Release|Win32": "v142", "Release|x64": "v143"}),
        )
        for label, namespace, configurations in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                crt = add_redist(instance)
                build_dir = write_build_metadata(
                    Path(directory) / "build", instance, platform_toolset=None
                )
                write_vcxproj(
                    build_dir / "runner/Decaid.vcxproj",
                    namespace=namespace, configurations=configurations,
                )
                write_vcxproj(build_dir / "runner/scratch/Decaid.vcxproj")
                metadata = windows.load_build_metadata(build_dir)
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                    self.assertEqual(windows.select_runtime_crt(metadata), crt)
        conflicting = f'''<?xml version="1.0" encoding="utf-8"?>
<Project xmlns="{MSBUILD_NAMESPACE}">
  <PropertyGroup Condition="'$(Configuration)|$(Platform)'=='Release|x64'">
    <PlatformToolset>v143</PlatformToolset>
  </PropertyGroup>
  <PropertyGroup Condition="'$(Configuration)|$(Platform)'=='Release|x64'">
    <PlatformToolset>v142</PlatformToolset>
  </PropertyGroup>
</Project>
'''
        unknown_condition = f'''<?xml version="1.0" encoding="utf-8"?>
<Project xmlns="{MSBUILD_NAMESPACE}">
  <PropertyGroup Condition="'$(Configuration)'=='Release'">
    <PlatformToolset>v143</PlatformToolset>
  </PropertyGroup>
</Project>
'''
        failure_cases = (
            ("missing-project", None, "BUILD_PROJECT_MISSING"),
            ("missing-release-toolset", vcxproj_text(configurations={"Debug|x64": "v143"}),
             "PLATFORM_TOOLSET_MISSING"),
            ("conflicting-toolset", conflicting, "PLATFORM_TOOLSET_CONFLICT"),
            ("unsupported-toolset", vcxproj_text(configurations={"Release|x64": "ClangCL"}),
             "PLATFORM_TOOLSET_UNSUPPORTED"),
            ("empty-toolset", vcxproj_text(configurations={"Release|x64": ""}),
             "PLATFORM_TOOLSET_UNSUPPORTED"),
            ("unknown-condition", unknown_condition, "PLATFORM_TOOLSET_UNSUPPORTED"),
            ("malformed-project", f'<Project xmlns="{MSBUILD_NAMESPACE}">',
             "BUILD_PROJECT_INVALID"),
        )
        for label, project_text, marker in failure_cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                add_redist(instance)
                build_dir = write_build_metadata(
                    Path(directory) / "build", instance, platform_toolset=None
                )
                if project_text is not None:
                    write_text(build_dir / "runner/Decaid.vcxproj", project_text)
                metadata = windows.load_build_metadata(build_dir)
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                    self.assert_rejected(
                        marker, lambda: windows.select_runtime_crt(metadata),
                        "UNSAFE_CRT_PROJECT_ACCEPTED",
                    )
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            add_redist(instance)
            build_dir = write_build_metadata(
                Path(directory) / "build", instance, platform_toolset=None
            )
            write_vcxproj(build_dir / "runner/scratch/Decaid.vcxproj")
            metadata = windows.load_build_metadata(build_dir)
            with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                self.assert_rejected(
                    "BUILD_PROJECT_MISSING", lambda: windows.select_runtime_crt(metadata),
                    "NESTED_PROJECT_SUBSTITUTED",
                )

    def test_exact_runner_project_ignores_conflicting_sibling_projects(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            crt = add_redist(instance)
            build_dir = write_build_metadata(
                Path(directory) / "build", instance, platform_toolset=None
            )
            write_vcxproj(build_dir / "runner/Decaid.vcxproj", "v143")
            write_vcxproj(build_dir / "runner/ALL_BUILD.vcxproj", "v142")
            write_vcxproj(build_dir / "runner/ZERO_CHECK.vcxproj", "v142")
            metadata = windows.load_build_metadata(build_dir)
            with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                self.assertEqual(windows.select_runtime_crt(metadata), crt)

    def test_missing_runner_project_fails_with_only_utility_sibling_projects(self):
        for label, siblings in (
            ("lone-utility", ("ALL_BUILD.vcxproj",)),
            ("multiple-utilities", ("ALL_BUILD.vcxproj", "ZERO_CHECK.vcxproj")),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                add_redist(instance)
                build_dir = write_build_metadata(
                    Path(directory) / "build", instance, platform_toolset=None
                )
                for name in siblings:
                    write_vcxproj(build_dir / "runner" / name, "v143")
                metadata = windows.load_build_metadata(build_dir)
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                    self.assert_rejected(
                        "BUILD_PROJECT_MISSING",
                        lambda: windows.select_runtime_crt(metadata),
                        "UTILITY_PROJECT_SUBSTITUTED",
                    )

    def test_vcvars_command_env_and_mapping_rejections(self):
        builder = getattr(windows, "_vcvars_command", None)
        if builder is None:
            self.fail("VCVARS_COMMAND_HELPER_MISSING: package_windows has no _vcvars_command")
        windows_path = (
            r"C:\Program Files\Microsoft Visual Studio\2022\Enterprise"
            r"\VC\Auxiliary\Build\vcvarsall.bat"
        )
        self.assertEqual(
            builder(windows_path, TOOLSET),
            'cmd.exe /d /s /c ""C:\\Program Files\\Microsoft Visual Studio\\2022\\Enterprise'
            '\\VC\\Auxiliary\\Build\\vcvarsall.bat" x64 -vcvars_ver=14.44.35207 '
            '&& set VCToolsInstallDir && set VCToolsRedistDir"',
        )
        for unsafe in (r"C:\VS %TEMP%\vcvarsall.bat", 'C:\\VS "quoted"\\vcvarsall.bat',
                       "C:\\VS\nvcvarsall.bat", "C:\\VS\rvcvarsall.bat"):
            with self.subTest(unsafe=unsafe), self.assertRaises(windows.PackagingError) as raised:
                builder(unsafe, TOOLSET)
            self.assertIn("TOOLCHAIN_PATH_UNSUPPORTED", str(raised.exception))
        with self.assertRaises(windows.PackagingError) as raised:
            builder(windows_path, "14.44")
        self.assertIn("TOOLSET_VERSION_INVALID", str(raised.exception))
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            unsafe_instance = make_instance(directory, "VS %TEMP% Build Tools")
            for candidate in (instance, unsafe_instance):
                write_text(candidate / "VC/Auxiliary/Build/vcvarsall.bat", "@echo off\r\n")
            stdout = (
                "** Visual Studio Developer Command Prompt **\r\n"
                f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}/\r\n"
                f"VCToolsRedistDir={instance}/VC/Redist/MSVC/{TOOLSET}/\r\n"
            )
            completed = subprocess.CompletedProcess([], 0, stdout=stdout, stderr="")
            with mock.patch.dict(
                os.environ,
                {"VCToolsInstallDir": "/inherited", "vctoolsredistdir": "/inherited",
                 "KEEP_ENV": "kept"},
            ):
                with mock.patch.object(windows.subprocess, "run", return_value=completed) as run:
                    values = windows.query_vcvars(instance, TOOLSET)
            command = run.call_args.args[0]
            env = run.call_args.kwargs.get("env") or {}
            self.assertIn(str(instance / "VC/Auxiliary/Build/vcvarsall.bat"), command)
            self.assertIn(f"x64 -vcvars_ver={TOOLSET}", command)
            self.assertIn('cmd.exe /d /s /c ""', command)
            self.assertEqual(env.get("KEEP_ENV"), "kept")
            self.assertFalse({"vctoolsinstalldir", "vctoolsredistdir"} & {key.lower() for key in env})
            self.assertTrue(values["VCToolsInstallDir"].endswith(f"/MSVC/{TOOLSET}/"))
            failure = subprocess.CompletedProcess([], 1, stdout="vcvars stdout", stderr="failed")
            with mock.patch.object(windows.subprocess, "run", return_value=failure):
                try:
                    windows.query_vcvars(instance, TOOLSET)
                except windows.PackagingError as error:
                    message = str(error)
                else:
                    self.fail("TOOLCHAIN_MAPPING_FAILED expected")
            self.assertIn("vcvars stdout", message)
            self.assertIn("failed", message)
            for bad_stdout, marker in (
                (f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}\r\n",
                 "TOOLCHAIN_MAPPING_MISSING"),
                (f"VCToolsInstallDir={instance}/VC/Tools/MSVC/{TOOLSET}\r\n"
                 f"VCToolsRedistDir={instance}/VC/Redist/MSVC/{TOOLSET}\r\n"
                 f"VCToolsRedistDir={instance}/VC/Redist/MSVC/14.44.35112\r\n",
                 "TOOLCHAIN_MAPPING_DUPLICATE"),
            ):
                completed = subprocess.CompletedProcess([], 0, stdout=bad_stdout, stderr="")
                with mock.patch.object(windows.subprocess, "run", return_value=completed):
                    self.assert_rejected(marker, lambda: windows.query_vcvars(instance, TOOLSET))
            with mock.patch.object(windows.subprocess, "run") as run:
                self.assert_rejected(
                    "TOOLCHAIN_PATH_UNSUPPORTED",
                    lambda: windows.query_vcvars(unsafe_instance, TOOLSET),
                    "UNSAFE_VCVARS_PATH_ACCEPTED",
                )
            run.assert_not_called()

    def test_rejects_missing_mismatched_and_unsafe_crt_selection(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            metadata = windows.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance)
            )
            self.assert_rejected("TOOLCHAIN_MAPPING_MISSING", lambda: windows.select_runtime_crt(metadata))
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, toolsets=("14.44.35112", TOOLSET, "14.43.34433"))
            for toolset in ("14.44.35112", TOOLSET, "14.43.34433"):
                add_redist(instance, toolset)
            other = make_instance(directory, "VS/Other")
            add_redist(other, "14.44.35112")
            (instance / "VC/Redist/MSVC/latest").mkdir(parents=True)
            (instance / "VC/Redist/MSVC/14.44.35112/nested").mkdir(parents=True)
            metadata = windows.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, TOOLSET)
            )
            for label, redist_dir, marker in (
                ("relative", "VC/Redist/MSVC/14.44.35207", "TOOLCHAIN_MISMATCH"),
                ("outside-instance", str(other / "VC/Redist/MSVC/14.44.35112"), "TOOLCHAIN_MISMATCH"),
                ("non-immediate", str(instance / "VC/Redist/MSVC/14.44.35112/nested"),
                 "TOOLCHAIN_MISMATCH"),
                ("non-numeric", str(instance / "VC/Redist/MSVC/latest"), "TOOLCHAIN_MISMATCH"),
                ("wrong-minor", str(instance / "VC/Redist/MSVC/14.43.34433"), "TOOLCHAIN_MISMATCH"),
                ("missing-directory", str(instance / "VC/Redist/MSVC/14.44.99999"), "CRT_MISSING"),
            ):
                values = mapping(instance, TOOLSET)
                values["VCToolsRedistDir"] = redist_dir
                with self.subTest(label=label), mock.patch.object(
                    windows, "query_vcvars", return_value=values
                ):
                    self.assert_rejected(marker, lambda: windows.select_runtime_crt(metadata))
            conflicting = mapping(instance, TOOLSET)
            conflicting["VCToolsInstallDir"] = mapping(instance, "14.44.35112")["VCToolsInstallDir"]
            with self.subTest(label="mismatched-toolset"), mock.patch.object(
                windows, "query_vcvars", return_value=conflicting
            ):
                self.assert_rejected("TOOLCHAIN_MISMATCH", lambda: windows.select_runtime_crt(metadata))
        for label, marker, options in (
            ("missing", "CRT_MISSING", None),
            ("ambiguous", "CRT_AMBIGUOUS", "ambiguous"),
            ("wrong-arch", "CRT_ARCH_MISMATCH", {"dll_machine": 0x014C}),
            ("missing-dll", "CRT_DLL_MISSING", {"dll_names": ("vcruntime140.dll",)}),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                if options == "ambiguous":
                    add_redist(instance, crt_name="Microsoft.VC142.CRT")
                    add_redist(instance, crt_name="Microsoft.VC143.CRT")
                elif options:
                    add_redist(instance, **options)
                metadata = windows.load_build_metadata(
                    write_build_metadata(Path(directory) / "build", instance)
                )
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                    self.assert_rejected(marker, lambda: windows.select_runtime_crt(metadata))

    def test_metadata_scope_and_rejects_invalid_build_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            for relative in (
                "plugins/auto_flow/CMakeFiles/3.31.6-msvc3/CMakeCXXCompiler.cmake",
                "CMakeFiles/3.31.6-msvc3/scratch/CMakeCXXCompiler.cmake",
                "CMakeFiles/scratch/deep/CMakeCXXCompiler.cmake",
            ):
                write_compiler_file(
                    build_dir / relative,
                    instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx64/x64/cl.exe",
                    "19.44.35207.0",
                )
            try:
                self.assertEqual(windows.load_build_metadata(build_dir).toolset_version, TOOLSET)
            except windows.PackagingError as error:
                self.fail(
                    "CMAKE_METADATA_SCOPE_REGRESSION: nested plugin or scratch metadata made "
                    f"root metadata ambiguous: {error}"
                )
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            write_compiler_file(
                build_dir / "CMakeFiles/3.30.0-msvc3/CMakeCXXCompiler.cmake",
                instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx64/x64/cl.exe",
                "19.44.35207.0",
            )
            self.assert_rejected(
                "BUILD_METADATA_AMBIGUOUS", lambda: windows.load_build_metadata(build_dir)
            )
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            (build_dir / "CMakeFiles/3.31.6-msvc3/CMakeCXXCompiler.cmake").unlink()
            write_compiler_file(
                build_dir / "CMakeFiles/scratch/deep/CMakeCXXCompiler.cmake",
                instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx64/x64/cl.exe",
                "19.44.35207.0",
            )
            self.assert_rejected(
                "TOOLCHAIN_METADATA_MISSING", lambda: windows.load_build_metadata(build_dir)
            )
        for label, options, marker in (
            ("missing-cache", None, "BUILD_METADATA_MISSING"),
            ("missing-instance", {"instance_value": ""}, "TOOLCHAIN_METADATA_MISSING"),
            ("generator", {"generator": "Ninja"}, "BUILD_METADATA_INVALID"),
            ("platform", {"platform": "Win32"}, "BUILD_METADATA_INVALID"),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                build_dir = (
                    Path(directory) / "missing"
                    if options is None
                    else write_build_metadata(Path(directory) / "build", instance, **options)
                )
                self.assert_rejected(marker, lambda: windows.load_build_metadata(build_dir))
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, "VS/A")
            other = make_instance(directory, "VS/B")
            build_dir = write_build_metadata(
                Path(directory) / "build", instance,
                compiler_path=other / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx64/x64/cl.exe",
            )
            self.assert_rejected("TOOLCHAIN_MISMATCH", lambda: windows.load_build_metadata(build_dir))

    def test_accepts_hostx86_x64_and_rejects_x86_target(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory, host="Hostx86")
            metadata = windows.load_build_metadata(
                write_build_metadata(Path(directory) / "build", instance, host="Hostx86")
            )
            self.assertEqual(
                metadata.compiler, instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx86/x64/cl.exe"
            )
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            compiler = instance / "VC/Tools/MSVC" / TOOLSET / "bin/Hostx86/x86/cl.exe"
            write_pe(compiler)
            build_dir = write_build_metadata(
                Path(directory) / "build", instance, compiler_path=compiler
            )
            self.assert_rejected(
                "TOOLCHAIN_METADATA_MISSING", lambda: windows.load_build_metadata(build_dir)
            )

    @unittest.skipUnless(os.name == "nt", "Windows path semantics")
    def test_windows_paths_normalize_case_and_separators(self):
        self.assertTrue(
            windows._same_path(
                r"C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Redist\MSVC\14.44.35207",
                "c:/program files/microsoft visual studio/2022/enterprise/vc/redist/msvc/14.44.35207/",
            )
        )

    @unittest.skipUnless(os.name == "nt", "requires Windows cmd.exe")
    def test_query_vcvars_runs_real_cmd_fixture_in_path_with_spaces(self):
        with tempfile.TemporaryDirectory(prefix="decaid vs ") as directory:
            instance = Path(directory) / "Visual Studio Build Tools"
            write_bytes(
                instance / "VC/Auxiliary/Build/vcvarsall.bat",
                "\r\n".join((
                    "@echo off",
                    'if not "%1"=="x64" exit /b 7',
                    f'if not "%*"=="x64 -vcvars_ver={TOOLSET}" exit /b 8',
                    r'set "VCToolsInstallDir=%~dp0..\..\Tools\MSVC\14.44.35207"',
                    r'set "VCToolsRedistDir=%~dp0..\..\Redist\MSVC\14.44.35207"',
                    "",
                )).encode("utf-8"),
            )
            values = windows.query_vcvars(instance, TOOLSET)
            self.assertTrue(
                windows._same_path(values["VCToolsInstallDir"], instance / "VC/Tools/MSVC" / TOOLSET)
            )
            self.assertTrue(
                windows._same_path(values["VCToolsRedistDir"], instance / "VC/Redist/MSVC" / TOOLSET)
            )


class PrepareTest(WindowsTestBase):
    def test_release_prepare_copies_mapped_crt_and_development_logs_only(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            add_redist(instance)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            release = make_release_dir(directory)
            with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                self.prepare_package("release", build_dir, release)
            self.assertTrue((release / "vcruntime140.dll").is_file())
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(Path(directory) / "build", instance)
            with mock.patch.object(windows, "query_vcvars", side_effect=AssertionError("queried")):
                self.prepare_package("development", build_dir)
            result = subprocess.run(
                [sys.executable, str(HELPER), "prepare", "--mode", "development",
                 "--build-dir", str(build_dir)],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            for expected in (
                f"CMAKE_GENERATOR_INSTANCE={instance}",
                f"CMAKE_VS_PLATFORM_TOOLSET_VERSION={TOOLSET}",
                "CMAKE_CXX_COMPILER_VERSION=19.44.35207.0",
                "CMAKE_VERSION=3.31.6",
            ):
                self.assertIn(expected, result.stdout)
            self.assertNotIn("unavailable", result.stdout)
            missing = subprocess.run(
                [sys.executable, str(HELPER), "prepare", "--mode", "release",
                 "--build-dir", str(build_dir)],
                capture_output=True, text=True,
            )
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("PACKAGE_CONTENT_MISSING", missing.stderr)

    def test_prepare_rejects_missing_or_invalid_version_evidence(self):
        cases = (
            ("missing-compiler-version", {"compiler_version": ""}, "COMPILER_VERSION_MISSING"),
            ("malformed-compiler-version", {"compiler_version": "19.44"}, "COMPILER_VERSION_INVALID"),
            ("missing-cmake-version", {"cache_cmake_version": None}, "CMAKE_VERSION_MISSING"),
            ("non-numeric-cmake-version", {"cache_cmake_version": ("3", "31", "x")},
             "CMAKE_VERSION_INVALID"),
        )
        for label, options, marker in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                build_dir = write_build_metadata(Path(directory) / "build", instance, **options)
                self.assert_rejected(
                    marker,
                    lambda: self.prepare_package("development", build_dir),
                    "VERSION_EVIDENCE_ACCEPTED",
                )

    def test_prepare_rejects_bad_crt_before_copying(self):
        cases = (
            ("wrong-arch", {"dll_machine": 0x014C}, "CRT_ARCH_MISMATCH"),
            ("wrong-family", {"crt_name": "Microsoft.VC142.CRT"}, "CRT_FAMILY_MISMATCH"),
        )
        for label, options, marker in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                instance = make_instance(directory)
                add_redist(instance, **options)
                build_dir = write_build_metadata(Path(directory) / "build", instance)
                release = make_release_dir(directory)
                with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                    self.assert_rejected(
                        marker,
                        lambda: self.prepare_package("release", build_dir, release),
                    )
                self.assertFalse((release / "vcruntime140.dll").exists())

    def test_diagnose_and_development_do_not_require_generated_project(self):
        with tempfile.TemporaryDirectory() as directory:
            instance = make_instance(directory)
            build_dir = write_build_metadata(
                Path(directory) / "build", instance, platform_toolset=None
            )
            metadata = windows.load_build_metadata(build_dir)
            self.assertEqual(metadata.toolset_version, TOOLSET)
            self.prepare_package("development", build_dir)
            result = subprocess.run(
                [sys.executable, str(HELPER), "diagnose", "--build-dir", str(build_dir)],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("BUILD_METADATA_DIAGNOSTIC_UNAVAILABLE", result.stdout)
            release = make_release_dir(directory)
            with mock.patch.object(windows, "query_vcvars", return_value=mapping(instance)):
                self.assert_rejected(
                    "BUILD_PROJECT_MISSING",
                    lambda: self.prepare_package("release", build_dir, release),
                    "RELEASE_ACCEPTED_WITHOUT_PROJECT_METADATA",
                )
            self.assertFalse((release / "vcruntime140.dll").exists())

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


class PluginAndFlutterCheckTest(WindowsTestBase):
    def run_helper(self, *arguments, env=None):
        return subprocess.run(
            [sys.executable, str(HELPER), *arguments], capture_output=True, text=True,
            env=None if env is None else {**os.environ, **env},
        )

    def test_check_flutter_version_logs_and_rejects_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "flutter-version.json"
            path.write_bytes(b'{\r\n  "frameworkVersion": "3.47.9",\r\n  "channel": "stable"\r\n}\r\n')
            ok = self.run_helper(
                "check-flutter", "--json", str(path), "--expected", "3.47.9",
                env={"FLUTTER_ROOT": "/tmp/flutter"},
            )
            if ok.returncode != 0:
                self.fail(f"FLUTTER_VERSION_CHECK_REGRESSION: {ok.stderr.strip()}")
            self.assertIn("FLUTTER_VERSION=3.47.9", ok.stdout)
            self.assertIn("FLUTTER_ROOT=/tmp/flutter", ok.stdout)
            for label, content, marker in (
                ("wrong-version", b'{\r\n  "frameworkVersion": "3.47.8"\r\n}\r\n', "FLUTTER_VERSION_MISMATCH"),
                ("cr-in-version", b'{"frameworkVersion": "3.47.9\\r"}\r\n', "FLUTTER_VERSION_MISMATCH"),
                ("missing-field", b'{"channel": "stable"}\r\n', "FLUTTER_VERSION_MISMATCH"),
                ("malformed-json", b"{not json", "FLUTTER_VERSION_INVALID"),
            ):
                with self.subTest(label=label):
                    path.write_bytes(content)
                    failed = self.run_helper("check-flutter", "--json", str(path), "--expected", "3.47.9")
                    if failed.returncode == 0:
                        self.fail(f"FLUTTER_VERSION_CHECK_ACCEPTED: {label}")
                    self.assertIn(marker, failed.stderr)

    def test_check_plugins_logs_resolved_native_plugins(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "deps.json"

            def run(payload):
                path.write_text(json.dumps({"packages": payload}), encoding="utf-8")
                return self.run_helper("check-plugins", "--json", str(path))

            base = [
                {"name": "flutter_inappwebview_windows", "version": "0.7.0-beta.3", "source": "hosted"},
                {"name": "permission_handler_windows", "version": "0.2.1", "source": "hosted"},
            ]
            ok = run(base)
            if ok.returncode != 0:
                self.fail(f"NATIVE_PLUGIN_LOG_REGRESSION: {ok.stderr.strip()}")
            self.assertIn(
                "NATIVE_PLUGIN=flutter_inappwebview_windows version=0.7.0-beta.3 source=hosted",
                ok.stdout,
            )
            self.assertIn(
                "NATIVE_PLUGIN=permission_handler_windows version=0.2.1 source=hosted", ok.stdout
            )
            changed = run([base[0], {**base[1], "version": "0.2.2"}])
            self.assertEqual(changed.returncode, 0, changed.stderr)
            self.assertIn("NATIVE_PLUGIN=permission_handler_windows version=0.2.2", changed.stdout)
            for label, payload, marker in (
                ("missing", base[:1], "NATIVE_PLUGIN_MISSING"),
                ("source", [base[0], {**base[1], "source": "path"}], "NATIVE_PLUGIN_SOURCE"),
                ("no-packages", {}, "PLUGIN_DEPS_INVALID"),
                ("missing-version", [base[0], {"name": base[1]["name"], "source": "hosted"}],
                 "NATIVE_PLUGIN_VERSION_MISSING"),
                ("null-version", [base[0], {**base[1], "version": None}],
                 "NATIVE_PLUGIN_VERSION_MISSING"),
                ("empty-version", [base[0], {**base[1], "version": ""}],
                 "NATIVE_PLUGIN_VERSION_MISSING"),
                ("blank-version", [base[0], {**base[1], "version": "  "}],
                 "NATIVE_PLUGIN_VERSION_MISSING"),
            ):
                with self.subTest(label=label):
                    failed = run(payload)
                    if failed.returncode == 0:
                        self.fail(f"NATIVE_PLUGIN_ACCEPTED: {label}")
                    self.assertIn(marker, failed.stderr)


class SmokeTest(WindowsTestBase):
    def setUp(self):
        real_run = windows._run_process

        def run_fixture(command, timeout):
            script = Path(command[0]).with_name("smoke.py")
            if script.exists():
                command = [sys.executable, str(script), *command[1:]]
            return real_run(command, timeout)

        patcher = mock.patch.object(windows, "_run_process", side_effect=run_fixture)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_smoke_passes_on_clean_extraction(self):
        for mode in ("release", "development"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                windows.verify_extracted(
                    make_smoke_dir(Path(directory) / mode, mode=mode), mode=mode, timeout=5.0
                )

    def test_smoke_rejects_nonzero_exit_and_timeout(self):
        for fixture_mode, timeout, marker in (
            ("fail", 5.0, "SMOKE_FAILED"),
            ("sleep", 0.5, "SMOKE_TIMEOUT"),
        ):
            with self.subTest(marker=marker), tempfile.TemporaryDirectory() as directory, \
                    mock.patch.dict(os.environ, {"FAKE_DECAID_MODE": fixture_mode}):
                extract = make_smoke_dir(directory)
                started = time.monotonic()
                self.assert_rejected(
                    marker, lambda: windows.verify_extracted(extract, "release", timeout),
                    "SMOKE_FAILURE_IGNORED",
                )
                self.assertLess(time.monotonic() - started, 5.0)

    def test_timeout_distinguishes_real_flushed_and_silent_fixtures(self):
        cases = (
            ("sleep", {"unavailable", "empty"}, "0", {"unavailable", "empty"}),
            ("flush_hang", {"present"}, "7", {"present"}),
            ("stderr_hang", {"unavailable", "empty"}, "0", {"present"}),
        )
        for fixture_mode, stdout_states, markers, stderr_states in cases:
            with self.subTest(fixture_mode=fixture_mode), tempfile.TemporaryDirectory() as directory, \
                    mock.patch.dict(os.environ, {"FAKE_DECAID_MODE": fixture_mode}):
                extract = make_smoke_dir(directory)
                started = time.monotonic()
                with self.assertRaises(windows.PackagingError) as raised:
                    windows.verify_extracted(extract, "release", timeout=2.0)
                elapsed = time.monotonic() - started
                if elapsed >= 6.0:
                    self.fail(
                        f"SMOKE_TIMEOUT_BOUND_REGRESSION: {fixture_mode} took {elapsed:.2f}s"
                    )
                error = raised.exception
                if "SMOKE_TIMEOUT" not in str(error):
                    self.fail(f"SMOKE_TIMEOUT_MARKER_REGRESSION: {fixture_mode} {error}")
                if not isinstance(error.__cause__, subprocess.TimeoutExpired):
                    self.fail(
                        f"SMOKE_TIMEOUT_CHAINING_REGRESSION: {fixture_mode} lost TimeoutExpired"
                    )
                fields = parse_timeout_summary(self, str(error))
                if fields["stdout"] not in stdout_states:
                    self.fail(
                        f"SMOKE_TIMEOUT_STDOUT_REGRESSION: {fixture_mode} stdout="
                        f"{fields['stdout']!r}, expected one of {sorted(stdout_states)}"
                    )
                if fields["markers"] != markers:
                    self.fail(
                        f"SMOKE_TIMEOUT_MARKERS_REGRESSION: {fixture_mode} markers="
                        f"{fields['markers']!r}, expected {markers!r}"
                    )
                if fields["stderr"] not in stderr_states:
                    self.fail(
                        f"SMOKE_TIMEOUT_STDERR_REGRESSION: {fixture_mode} stderr="
                        f"{fields['stderr']!r}, expected one of {sorted(stderr_states)}"
                    )

    def test_timeout_summary_reports_synthetic_captures_without_raw_output(self):
        command = ["/fixture/Decaid.exe", "--print-storage-paths"]
        all_markers = "\r\n".join(
            f"{label}: /tmp/{label}"
            for label in ("support", "hive", "drift", "logs", "plugins", "webUi", "temp")
        ) + "\r\n"
        cases = (
            ("unavailable", None, None, "unavailable", "0", "unavailable", ()),
            ("empty-bytes", b"", b"", "empty", "0", "empty", ()),
            ("empty-text", "", "", "empty", "0", "empty", ()),
            ("bytes-crlf",
             b"support: C:\\Users\\alice\\secret\\a\r\nhive: C:\\Users\\alice\\secret\\b\r\n",
             None, "present", "2", "unavailable", ("alice", "secret", "C:\\Users")),
            ("text-crlf-all", all_markers, "stderr detail",
             "present", "7", "present", ("/tmp", "stderr detail")),
            ("non-text-bytes", b"\xff\xfe support: /midline\nsupport: /kept\n\xff\n", None,
             "present", "1", "unavailable", ("/kept", "/midline")),
            ("duplicate-midline-unknown",
             "support: /a\nsupport: /b\nprefix support: /c\nSupport: /d\n"
             "unknown: /e\nwebUi: /f\n",
             None, "present", "2", "unavailable", ("/a", "/c", "/e", "unknown:")),
            ("stderr-only", None, "fatal: /secret/stderr\n",
             "unavailable", "0", "present", ("/secret", "fatal")),
            ("sensitive-workflow-lines",
             "support: C:\\Users\\alice\\secret\n::add-mask::TOKEN123\n::warning::boom\n",
             "SECRET_STDERR", "present", "1", "present",
             ("alice", "secret", "TOKEN123", "add-mask", "warning", "boom", "SECRET_STDERR",
              "::")),
        )
        for label, stdout, stderr, stdout_state, markers, stderr_state, forbidden in cases:
            expired = subprocess.TimeoutExpired(
                command, windows.SMOKE_TIMEOUT_SECONDS, output=stdout, stderr=stderr
            )
            with self.subTest(label=label):
                with mock.patch.object(
                    windows.subprocess, "run", side_effect=expired
                ) as run:
                    with self.assertRaises(windows.PackagingError) as raised:
                        windows._run_process(command, windows.SMOKE_TIMEOUT_SECONDS)
                    run.assert_called_once_with(
                        command, capture_output=True, text=True, errors="replace",
                        timeout=windows.SMOKE_TIMEOUT_SECONDS,
                    )
                error = raised.exception
                message = str(error)
                if error.__cause__ is not expired:
                    self.fail(
                        f"SMOKE_TIMEOUT_CHAINING_REGRESSION: {label} lost TimeoutExpired cause"
                    )
                fields = parse_timeout_summary(self, message)
                for field, expected in (("timeout", "60"), ("stdout", stdout_state),
                                        ("markers", markers), ("stderr", stderr_state)):
                    if fields[field] != expected:
                        self.fail(
                            f"SMOKE_TIMEOUT_DIAGNOSTIC_REGRESSION: {label} {field}="
                            f"{fields[field]!r}, expected {expected!r}"
                        )
                for fragment in (*forbidden, "did not exit", "startup", "runner", "process",
                                 "silent", "hung"):
                    if fragment in message:
                        self.fail(
                            f"SMOKE_TIMEOUT_RAW_OUTPUT_LEAKED: {label} contains {fragment!r}: "
                            f"{message!r}"
                        )

    def test_smoke_rejects_missing_content_and_wrong_architecture(self):
        with tempfile.TemporaryDirectory() as directory:
            extract = make_smoke_dir(directory)
            (extract / "data/flutter_assets/AssetManifest.bin").unlink()
            (extract / "data/flutter_assets").rmdir()
            (extract / "data").rmdir()
            self.assert_rejected(
                "SMOKE_CONTENT_MISSING", lambda: windows.verify_extracted(extract, "release", 5.0)
            )
        for label, mutate, marker in (
            ("wrong-arch", lambda path: write_pe(path / "Decaid.exe", 0x014C), "PE_ARCH_MISMATCH"),
            ("missing-dll", lambda path: (path / "vcruntime140.dll").unlink(), "SMOKE_CONTENT_MISSING"),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                extract = make_smoke_dir(directory)
                mutate(extract)
                self.assert_rejected(marker, lambda: windows.verify_extracted(extract, "release", 5.0))


class NativePluginLockPinTest(unittest.TestCase):
    def test_lock_pins_native_plugins(self):
        lock = PUBSPEC_LOCK.read_text(encoding="utf-8")
        for name, version, sha256 in (
            ("permission_handler_windows", "0.2.3", PERMISSION_WINDOWS_SHA256),
            ("flutter_inappwebview_windows", "0.7.0-beta.3", WEBVIEW_WINDOWS_SHA256),
        ):
            entry = (
                f'    description:\n      name: {name}\n      sha256: "{sha256}"\n'
                f'      url: "https://pub.dev"\n    source: hosted\n    version: "{version}"\n'
            )
            if entry not in lock:
                self.fail(f"LOCK_PIN_REGRESSION: {name} {version} {sha256}")


class CoroutineCompatibilityTest(unittest.TestCase):
    def configure_fixture(self, directory, compiler_id, msvc_version, webview_target=True,
                          failure_marker="COROUTINE_FIXTURE_CONFIGURE_FAILED"):
        cmake = shutil.which("cmake")
        if cmake is None:
            self.fail("CMAKE_REQUIRED_MISSING: CMake is required to configure the coroutine fixture")
        root = Path(directory)
        (root / "flutter").mkdir()
        (root / "runner").mkdir()
        write_text(root / "CMakeLists.txt", WINDOWS_CMAKE.read_text(encoding="utf-8") + COROUTINE_PROBE)
        msvc = "OFF" if msvc_version is None else "ON"
        version = "unset(MSVC_VERSION)" if msvc_version is None else f"set(MSVC_VERSION {msvc_version})"
        override = write_text(root / "override.cmake", "\n".join((
            f'set(CMAKE_CXX_COMPILER_ID "{compiler_id}")', f"set(MSVC {msvc})", version, "",
        )))
        write_text(root / "dummy.cpp", "int decaid_fixture() { return 0; }\n")
        write_text(root / "flutter/CMakeLists.txt", "\n".join((
            'set(FLUTTER_ICU_DATA_FILE "icudtl.dat" PARENT_SCOPE)',
            'set(FLUTTER_LIBRARY "flutter_windows.dll" PARENT_SCOPE)',
            'set(PROJECT_BUILD_DIR "${CMAKE_BINARY_DIR}/" PARENT_SCOPE)',
            'set(AOT_LIBRARY "app.so" PARENT_SCOPE)',
            "",
        )))
        write_text(root / "flutter/generated_plugins.cmake", "\n".join((
            'add_library(permission_handler_windows_plugin SHARED "${CMAKE_SOURCE_DIR}/dummy.cpp")',
            "if(FIXTURE_WEBVIEW_TARGET)",
            '  add_library(flutter_inappwebview_windows_plugin SHARED "${CMAKE_SOURCE_DIR}/dummy.cpp")',
            "endif()",
            "",
        )))
        write_text(root / "runner/CMakeLists.txt", 'add_executable(Decaid "${CMAKE_SOURCE_DIR}/dummy.cpp")\n')
        completed = subprocess.run([
            cmake, "-S", str(root), "-B", str(root / "build"),
            f"-DCMAKE_PROJECT_decent_INCLUDE={override.as_posix()}",
            f"-DFIXTURE_WEBVIEW_TARGET={'ON' if webview_target else 'OFF'}",
        ], capture_output=True, text=True, timeout=120)
        if completed.returncode != 0:
            self.fail(f"{failure_marker}: cmake exited {completed.returncode}: "
                      f"{completed.stdout}\n{completed.stderr}")
        return {
            fields[1]: (fields[2], fields[3])
            for line in completed.stdout.splitlines()
            if line.startswith("-- FIXTURE_TARGET|")
            for fields in [line.split("|", 3)]
        }

    def test_workaround_is_private_to_webview_target_on_msvc_14_51_plus(self):
        cases = (
            ("msvc-14.52", "MSVC", 1952, True),
            ("msvc-14.51", "MSVC", 1951, True),
            ("msvc-14.50", "MSVC", 1950, False),
            ("clang-cl-msvc-14.52", "Clang", 1952, False),
            ("non-msvc", "GNU", None, False),
        )
        for label, compiler_id, version, expected in cases:
            with self.subTest(label=label), tempfile.TemporaryDirectory() as directory:
                targets = self.configure_fixture(directory, compiler_id, version)
                self.assertEqual(set(targets), {
                    "flutter_inappwebview_windows_plugin", "permission_handler_windows_plugin", "Decaid"
                })
                defs, _ = targets["flutter_inappwebview_windows_plugin"]
                if (COROUTINE_DEFINE in defs) != expected:
                    marker = ("COROUTINE_WORKAROUND_MISSING" if expected
                              else "COROUTINE_GUARD_REGRESSION")
                    self.fail(f"{marker}: {label} COMPILE_DEFINITIONS={defs!r}")
                for target, (target_defs, target_interface) in targets.items():
                    if COROUTINE_DEFINE in target_interface or (
                        target != "flutter_inappwebview_windows_plugin"
                        and COROUTINE_DEFINE in target_defs
                    ):
                        self.fail(f"COROUTINE_SCOPE_REGRESSION: {label} {target}={targets[target]!r}")

    def test_workaround_tolerates_absent_webview_target(self):
        with tempfile.TemporaryDirectory() as directory:
            targets = self.configure_fixture(
                directory, "MSVC", 1952, webview_target=False,
                failure_marker="COROUTINE_TARGET_ABSENT_REGRESSION",
            )
            self.assertEqual(set(targets), {"permission_handler_windows_plugin", "Decaid"})
            for target, (defs, interface) in targets.items():
                if COROUTINE_DEFINE in defs or COROUTINE_DEFINE in interface:
                    self.fail(f"COROUTINE_SCOPE_REGRESSION: absent {target}={targets[target]!r}")


class WorkflowContractTest(unittest.TestCase):
    def setUp(self):
        self.develop = DEVELOP_WORKFLOW.read_text(encoding="utf-8")
        self.release = RELEASE_WORKFLOW.read_text(encoding="utf-8")
        self.pr_checks = PR_CHECKS_WORKFLOW.read_text(encoding="utf-8")
        self.develop_windows = workflow_job_block(self.develop, "build-windows")
        self.release_windows = workflow_job_block(self.release, "build-windows")
        self.pr_bootstrap = workflow_job_block(self.pr_checks, "windows-bootstrap")
        self.pr_tools = workflow_job_block(self.pr_checks, "tools", required=False)

    def test_candidate_only_files_are_removed(self):
        for path in CANDIDATE_FILES:
            if path.exists():
                self.fail(f"CANDIDATE_ONLY_FILE_RETAINED: {path.relative_to(ROOT)}")

    def test_windows_jobs_use_explicit_windows_2025(self):
        for label, block in (
            ("develop/build-windows", self.develop_windows),
            ("release/build-windows", self.release_windows),
            ("pr-checks/windows-bootstrap", self.pr_bootstrap),
        ):
            with self.subTest(job=label):
                if "runs-on: windows-2025" not in block:
                    self.fail(f"WINDOWS_RUNNER_REGRESSION: {label} must use runs-on: windows-2025")
                for forbidden in ("windows-2022", "windows-latest"):
                    if forbidden in block:
                        self.fail(f"WINDOWS_RUNNER_REGRESSION: {label} still references {forbidden}")
        if "windows-python" in self.pr_checks:
            self.fail("WINDOWS_RUNNER_REGRESSION: separate windows-python job returned")

    def test_workflow_triggers_publish_guards_and_non_windows_runners(self):
        for expected in (
            "workflow_dispatch:", "default: 'all'", "- windows",
            "github.event_name != 'workflow_dispatch' || inputs.platform == 'all' "
            "|| inputs.platform == 'windows'",
        ):
            self.assertIn(expected, self.develop)
        for expected in (
            "workflow_dispatch:", "default: '0.0.0-dryrun'", "if: github.event_name == 'push'",
        ):
            self.assertIn(expected, self.release)
        self.assertGreaterEqual(self.release.count("if: github.event_name == 'push'"), 2)
        for text, job_name, runner in (
            (self.develop, "build-android", "ubuntu-latest"),
            (self.develop, "build-macos", "macos-latest"),
            (self.develop, "build-linux", "ubuntu-latest"),
            (self.develop, "build-raspberrypi", "ubuntu-22.04-arm"),
            (self.develop, "build-ios", "macos-latest"),
            (self.release, "build-android", "ubuntu-latest"),
            (self.release, "build-macos", "macos-latest"),
            (self.release, "build-linux", "ubuntu-22.04"),
            (self.release, "build-raspberrypi", "ubuntu-22.04-arm"),
            (self.release, "build-ios", "macos-latest"),
            (self.release, "create-release", "ubuntu-latest"),
            (self.release, "publish-appcast", "macos-latest"),
        ):
            with self.subTest(job=job_name, runner=runner):
                self.assertIn(f"runs-on: {runner}", workflow_job_block(text, job_name))

    def test_windows_jobs_preserve_packaging_artifacts_and_dynamic_crt(self):
        for expected in (
            "python scripts/ci/package_windows.py prepare --mode development "
            "--build-dir build/windows/x64",
            "Compress-Archive -Path build/windows/x64/runner/Release/* -DestinationPath "
            "decaid-windows-x64-develop-",
            'python scripts/ci/package_windows.py verify --mode development --extracted-dir "$extract"',
            "uses: actions/upload-artifact@v7",
            "name: decaid-windows-x64-develop",
            "path: decaid-windows-x64-develop-${{ steps.build-id.outputs.short_sha }}.zip",
        ):
            self.assertIn(expected, self.develop_windows)
        for forbidden in ("--mode release", "Microsoft.VC", "Copy-Item", "Visual Studio/2022/Enterprise"):
            if forbidden in self.develop_windows:
                self.fail(f"DEVELOPMENT_CRT_SEMANTICS_REGRESSION: found {forbidden!r}")
        for expected in (
            "python scripts/ci/package_windows.py prepare --mode release "
            "--build-dir build/windows/x64 --release-dir build/windows/x64/runner/Release",
            "Compress-Archive -Path build/windows/x64/runner/Release/* -DestinationPath "
            "decaid-windows-x64-${{ needs.release-metadata.outputs.tag }}.zip",
            "windows-release-extract-${{ github.run_id }}-${{ github.run_attempt }}",
            "if (Test-Path $extract) { throw",
            'python scripts/ci/package_windows.py verify --mode release --extracted-dir "$extract"',
            "WINDOWS_ARCHIVE_SHA256=",
            "name: windows-app",
        ):
            self.assertIn(expected, self.release_windows)
        for forbidden in (
            "Visual Studio/2022/Enterprise",
            "Microsoft Visual Studio\\2022\\Enterprise",
            "Sort-Object FullName -Descending",
            "Get-ChildItem 'C:\\Program Files\\Microsoft Visual Studio",
        ):
            if forbidden in self.release_windows:
                self.fail(f"DYNAMIC_CRT_REGRESSION: release still contains {forbidden!r}")

    def test_change_filters_select_their_own_inputs(self):
        changes = workflow_job_block(self.pr_checks, "changes")
        windows_paths = workflow_git_diff_pathspecs(
            workflow_step_body(changes, "windows-paths", "Detect Windows bootstrap changes"),
            "windows-paths",
        )
        python_paths = workflow_git_diff_pathspecs(
            workflow_step_body(changes, "paths", "Detect Python tool changes"),
            "paths",
        )
        windows_cases = {
            "windows/CMakeLists.txt": True,
            "windows/runner/flutter_window.cpp": True,
            "pubspec.yaml": True,
            "pubspec.lock": True,
            "flutter_with_commit.sh": True,
            "bundle_skins.sh": True,
            "skin_sources.json": True,
            "scripts/fetch_dye2_plugin.sh": True,
            "scripts/fetch_shot_upload_plugin.sh": True,
            "scripts/fetch_dcamp_plugin.sh": True,
            "scripts/fetch_auto_flow_cal_plugin.py": True,
            "scripts/ci/ensure-windows-unzip.sh": True,
            "scripts/ci/windows-unzip": True,
            "scripts/ci/test-windows-unzip.sh": True,
            "scripts/ci/package_windows.py": True,
            "tool/ci/test_windows.py": True,
            ".github/workflows/pr-checks.yml": True,
            ".github/workflows/develop-builds.yml": True,
            ".github/workflows/release.yml": True,
            "doc/RELEASE.md": False,
            "README.md": False,
            "lib/main.dart": False,
            "test/widget_test.dart": False,
        }
        python_cases = {
            "doc/RELEASE.md": True,
            "tools/analyze_weight_flow_test.py": True,
            "tool/ci/test_windows.py": True,
            "scripts/fetch_dye2_plugin.sh": True,
            ".github/workflows/pr-checks.yml": True,
            "windows/CMakeLists.txt": False,
            "windows/runner/flutter_window.cpp": False,
            "pubspec.yaml": False,
            "pubspec.lock": False,
            "flutter_with_commit.sh": False,
            "bundle_skins.sh": False,
            "skin_sources.json": False,
            "README.md": False,
            "lib/main.dart": False,
            "test/widget_test.dart": False,
        }
        mismatches = []
        env = {key: value for key, value in os.environ.items()
               if not key.upper().startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        with tempfile.TemporaryDirectory() as directory:
            repo = Path(directory)

            def git(*args, check=True):
                return subprocess.run(
                    ["git", "-C", str(repo), *args],
                    check=check, capture_output=True, text=True, env=env,
                )

            git("init", "-q", "--template=")
            for index, path in enumerate(dict.fromkeys([*windows_cases, *python_cases])):
                write_text(repo / path, f"change {index}\n")
                git("add", "--", path)
                for label, pathspecs, cases in (
                    ("windows-paths", windows_paths, windows_cases),
                    ("python", python_paths, python_cases),
                ):
                    if path not in cases:
                        continue
                    result = git(
                        "diff", "--cached", "--quiet", "--", *pathspecs,
                        check=False,
                    )
                    if result.returncode not in (0, 1):
                        self.fail(f"PATH_FILTER_GIT_ERROR: {label} {path}: {result.stderr.strip()}")
                    selected = result.returncode == 1
                    if selected != cases[path]:
                        mismatches.append(
                            f"{path}: expected {label} selection {cases[path]}, got {selected}"
                        )
                git("rm", "--cached", "-q", "--", path)
        if mismatches:
            self.fail("CHANGE_FILTER_REGRESSION: " + "; ".join(mismatches))

    def test_pr_bootstrap_cold_setup_windows_fixtures_and_path_filter(self):
        for expected in (
            "bash scripts/ci/ensure-windows-unzip.sh --force",
            'cmp "$expected" scripts/ci/windows-unzip',
            "bash scripts/ci/test-windows-unzip.sh",
            "cache: false", "pub-cache: false",
            "cache-path: ${{ runner.temp }}/decaid-flutter-cold-${{ github.run_id }}-${{ github.run_attempt }}",
            "Resolve-Path $env:FLUTTER_ROOT",
            "name: Windows ZIP and cold Flutter setup",
            "WINDOWS_FLUTTER_SETUP=cold",
            "python -m unittest -v tool/ci/test_windows.py",
            "timeout-minutes: 60",
        ):
            self.assertIn(expected, self.pr_bootstrap)
        if "continue-on-error" in self.pr_bootstrap:
            self.fail("PR_BOOTSTRAP_GATE_REGRESSION: bootstrap step ignores failures")
        changes = workflow_job_block(self.pr_checks, "changes")
        for path in ("scripts/ci/package_windows.py", "tool/ci/test_windows.py",
                     ".github/workflows/develop-builds.yml"):
            self.assertIn(path, changes)
        self.assertIn("python3 -m unittest tool/ci/test_windows.py", self.pr_tools)
        self.assertEqual(self.pr_checks.count("python3 scripts/fetch_auto_flow_cal_plugin.py"), 5)

    def test_windows_jobs_log_metadata_cache_plugins_and_diagnostics(self):
        common = (
            "BUILD_SHA=$GITHUB_SHA", "PR_HEAD_SHA=$PR_HEAD_SHA",
            "RUNNER_IMAGE_OS=$ImageOS", "RUNNER_IMAGE_VERSION=$ImageVersion",
            "FETCH_CHAIN=", "assets/plugins/auto-flow-cal.reaplugin/manifest.json",
            "assets/bundled_skins/manifest.json", "flutter pub get --enforce-lockfile",
            'flutter pub deps --json > "$RUNNER_TEMP/decaid-pub-deps.json"',
            'python scripts/ci/package_windows.py check-plugins --json "$RUNNER_TEMP/decaid-pub-deps.json"',
            "./scripts/fetch_dye2_plugin.sh", "./scripts/fetch_shot_upload_plugin.sh",
            "./scripts/fetch_dcamp_plugin.sh", "./flutter_with_commit.sh build windows --release",
            "diagnose --build-dir build/windows/x64",
            "if: failure() && steps.build.outcome == 'failure'",
            "BUILD_METADATA_DIAGNOSTIC_SKIPPED", "        id: build\n",
        )
        for label, block in (
            ("develop", self.develop_windows), ("release", self.release_windows),
            ("pr-bootstrap", self.pr_bootstrap),
        ):
            with self.subTest(job=label):
                for expected in common:
                    self.assertIn(expected, block)
                if "scripts/fetch_auto_flow_cal_plugin.py" in block:
                    self.fail(f"PLUGIN_FETCH_REGRESSION: {label} uses direct Auto Flow fetch")
        cached = (
            "FLUTTER_VERSION: '3.47.9'", "flutter-version: ${{ env.FLUTTER_VERSION }}",
            "id: flutter", "cache: true", "pub-cache: true",
            "steps.flutter.outputs.CACHE-HIT", "steps.flutter.outputs.PUB-CACHE-HIT",
            'if [[ "$CACHE_HIT" == "true" && "$PUB_CACHE_HIT" == "true" ]]',
            "state=hit", "state=warm-up", "FLUTTER_CACHE_STATE=$state", "check-flutter",
        )
        for label, block in (("develop", self.develop_windows), ("release", self.release_windows)):
            with self.subTest(job=label):
                for expected in cached:
                    self.assertIn(expected, block)
                for forbidden in ("actions/cache", "decaid-flutter-cache-state"):
                    if forbidden in block:
                        self.fail(f"FLUTTER_CACHE_REGRESSION: {label} contains {forbidden}")
        steps = workflow_steps(self.develop_windows)

        def only(marker):
            matches = [index for index, (_, body) in enumerate(steps) if marker in body]
            if len(matches) != 1:
                self.fail(f"METADATA_DIAGNOSTIC_REGRESSION: expected one {marker!r} step")
            return matches[0]

        build_index = only("        id: build\n")
        diagnostic_index = only("diagnose --build-dir build/windows/x64")
        prepare_index = only("package_windows.py prepare")
        self.assertLess(build_index, diagnostic_index)
        self.assertLess(diagnostic_index, prepare_index)
        self.assertNotIn("continue-on-error", steps[build_index][1])

    def test_flutter_report_step_warms_up_sdk_before_machine_version(self):
        for label, text in (
            ("develop/build-windows", self.develop),
            ("release/build-windows", self.release),
        ):
            with self.subTest(job=label):
                assert_flutter_bootstrap_warmup(self, label, text)

    def test_archive_prepare_verify_and_hash_run_before_upload(self):
        markers = (
            "python scripts/ci/package_windows.py prepare",
            "Compress-Archive -Path build/windows/x64/runner/Release/*",
            "Expand-Archive -Path $zip -DestinationPath $extract",
            "python scripts/ci/package_windows.py verify",
            "Get-FileHash -Algorithm SHA256",
        )
        for label, block in (("develop", self.develop_windows), ("release", self.release_windows)):
            with self.subTest(job=label):
                steps = workflow_steps(block)
                uploads = [
                    (index, body) for index, (_, body) in enumerate(steps)
                    if "uses: actions/upload-artifact@v7" in body
                ]
                if len(uploads) != 1:
                    self.fail(f"UPLOAD_GATE_REGRESSION: expected one artifact upload step in {label}")
                upload_index, upload_body = uploads[0]
                for line in upload_body.splitlines():
                    stripped = line.strip()
                    if stripped.startswith(("if:", "continue-on-error:")) or "|| true" in stripped:
                        self.fail(
                            f"UPLOAD_GATE_REGRESSION: artifact upload has {stripped!r} in {label}"
                        )
                order = []
                for marker in markers:
                    matches = [(index, body) for index, (_, body) in enumerate(steps) if marker in body]
                    if len(matches) != 1:
                        self.fail(f"UPLOAD_GATE_REGRESSION: expected one {marker!r} step in {label}")
                    index, body = matches[0]
                    if index > upload_index:
                        self.fail(f"UPLOAD_GATE_REGRESSION: {marker!r} runs after upload in {label}")
                    for line in body.splitlines():
                        stripped = line.strip()
                        if stripped.startswith(("if:", "continue-on-error:")) or "|| true" in stripped:
                            self.fail(
                                f"UPLOAD_GATE_REGRESSION: {marker!r} has {stripped!r} in {label}"
                            )
                    order.append(index)
                self.assertEqual(order, sorted(order))


class DocumentationContractTest(unittest.TestCase):
    def test_release_notes_scope_cold_build_to_pr_bootstrap(self):
        document = RELEASE_DOC.read_text(encoding="utf-8")
        self.assertIn("windows-bootstrap", document)
        self.assertIn("windows-2022", document)
        if "windows-python" in document:
            self.fail("WINDOWS_DOC_REGRESSION: release notes still describe the removed job")
        if (
            "cold and cached Windows 2025 execution of the development and build-only release jobs"
            in document
        ):
            self.fail("WINDOWS_DOC_REGRESSION: release notes claim a cold dispatch that does not exist")


if __name__ == "__main__":
    unittest.main()
