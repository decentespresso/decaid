import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
FAILURE_MARKER = "APPLE_SPM_ONLY_INVARIANT"
POD_ARTIFACT_FILES = ("ios/Podfile", "ios/Podfile.lock", "macos/Podfile", "macos/Podfile.lock")
FORBIDDEN_POD_PATTERNS = [re.compile(p, re.I) for p in (r"\bpods?\b", r"cocoapods", r"PODS_[A-Z_]+", r"\[CP\]", r"Pods[-_]", r"Target Support Files")]
HOST_CONFIG_FILES = (
    "ios/Flutter/Debug.xcconfig", "ios/Flutter/Release.xcconfig",
    "macos/Flutter/Flutter-Debug.xcconfig", "macos/Flutter/Flutter-Release.xcconfig",
    "ios/Runner.xcworkspace/contents.xcworkspacedata", "macos/Runner.xcworkspace/contents.xcworkspacedata",
    "ios/Runner.xcodeproj/project.pbxproj", "macos/Runner.xcodeproj/project.pbxproj",
)
AUTOMATION_FILES = (
    "scripts/upload_crashlytics_symbols.sh", ".github/workflows/release.yml",
    ".github/workflows/pr-checks.yml",
)
SPM_PACKAGE_TOKENS = ("relativePath = Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage;", "productName = FlutterGeneratedPluginSwiftPackage;")
REQUIRED_SNIPPETS = {
    **{f"ios/Flutter/{name}.xcconfig": ('#include "Generated.xcconfig"',) for name in ("Debug", "Release")},
    **{f"macos/Flutter/Flutter-{name}.xcconfig": ('#include "ephemeral/Flutter-Generated.xcconfig"',) for name in ("Debug", "Release")},
    **{f"{platform}/Runner.xcworkspace/contents.xcworkspacedata": ('location = "group:Runner.xcodeproj"',) for platform in ("ios", "macos")},
    "ios/Runner.xcodeproj/project.pbxproj": SPM_PACKAGE_TOKENS + ("xcode_backend.sh", 'upload_crashlytics_symbols.sh\\" ios'),
    "macos/Runner.xcodeproj/project.pbxproj": SPM_PACKAGE_TOKENS + ('repositoryURL = "https://github.com/sparkle-project/Sparkle";', "macos_assemble.sh", 'upload_crashlytics_symbols.sh\\" macos'),
    "scripts/upload_crashlytics_symbols.sh": ("SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run", "flutterfire upload-crashlytics-symbols"),
    ".github/workflows/release.yml": ("build/ios/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/upload-symbols", "flutterfire upload-crashlytics-symbols", "DSYM_PATH"),
    ".github/workflows/pr-checks.yml": ("python3 tool/ci/check_apple_spm_test.py",),
}


def validate_apple_spm_root(root):
    root, violations = Path(root), []
    for rel in POD_ARTIFACT_FILES:
        if (root / rel).exists():
            violations.append(f"{FAILURE_MARKER}: CocoaPods artifact still exists: {rel}")
    for rel in HOST_CONFIG_FILES + AUTOMATION_FILES:
        path = root / rel
        if not path.is_file():
            violations.append(f"{FAILURE_MARKER}: missing required file: {rel}")
            continue
        text = path.read_text(encoding="utf-8")
        for number, line in enumerate(text.splitlines(), start=1):
            if any(pattern.search(line) for pattern in FORBIDDEN_POD_PATTERNS):
                violations.append(f"{FAILURE_MARKER}: {rel}:{number} retains CocoaPods reference: {line.strip()}")
        violations += [f"{FAILURE_MARKER}: {rel} is missing required SPM-only token: {s}" for s in REQUIRED_SNIPPETS.get(rel, ()) if s not in text]
    return violations


def clone_host_tree(root):
    for rel in HOST_CONFIG_FILES + AUTOMATION_FILES:
        path = Path(root) / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text((ROOT / rel).read_text(encoding="utf-8"), encoding="utf-8")


def upload_script_env(root, platform, pods_fixture=False, spm_fixture=True):
    root = Path(root)
    bin_dir, home = root / "bin", root / "home"
    bin_dir.mkdir(parents=True, exist_ok=True)
    dispatch_log, stub = root / "dispatch.log", bin_dir / "flutterfire"
    stub.write_text(f"#!/bin/bash\nset -e\nprintf 'CALL\\n' >> '{dispatch_log}'\nprintf '%s\\n' \"$@\" >> '{dispatch_log}'\nexit 0\n", encoding="utf-8")
    stub.chmod(0o755)
    spm_script, pods_script = root / "SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run", root / "Pods/FirebaseCrashlytics/run"
    for script, enabled in ((spm_script, spm_fixture), (pods_script, pods_fixture)):
        if enabled:
            script.parent.mkdir(parents=True, exist_ok=True)
            script.write_text("#!/bin/bash\nexit 0\n", encoding="utf-8")
            script.chmod(0o755)
    project_dir = root / "source" / platform
    env = {
        "PATH": f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home), "CONFIGURATION": "Release", "PLATFORM_NAME": "macosx" if platform == "macos" else "iphoneos", "BUILD_DIR": str(root / "Build/Products/Release-iphoneos"), "BUILD_ROOT": str(root),
        "SRCROOT": str(project_dir), "PROJECT_DIR": str(project_dir), "BUILT_PRODUCTS_DIR": str(root / "products"), "DWARF_DSYM_FOLDER_PATH": str(root / "dSYMs"), "DWARF_DSYM_FILE_NAME": "Runner.app.dSYM",
        "INFOPLIST_PATH": "Runner.app/Info.plist", "FLUTTER_ROOT": str(root / "flutter"), "PUB_CACHE": str(root / "pub-cache"),
    }
    if pods_fixture:
        env["PODS_ROOT"] = str(root / "Pods")
    return env, dispatch_log, spm_script, pods_script


class AppleSpmOnlyInvariantTest(unittest.TestCase):
    def setUp(self):
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.root = Path(self._temp.name)
        clone_host_tree(self.root)

    def test_repository_and_clone_are_spm_only(self):
        self.assertEqual([], validate_apple_spm_root(ROOT))
        self.assertEqual([], validate_apple_spm_root(self.root))

    def test_podfiles_and_host_automation_mutations_are_rejected(self):
        for rel in POD_ARTIFACT_FILES:
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("platform :ios, '15.0'\n")
            self.assertTrue(any(rel in item for item in validate_apple_spm_root(self.root)), rel)
            path.unlink()
        cases = (
            ("ios/Flutter/Debug.xcconfig", '#include "Generated.xcconfig"', '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"', "retains CocoaPods reference"),
            ("macos/Runner.xcworkspace/contents.xcworkspacedata", 'location = "group:Runner.xcodeproj"', 'location = "group:Pods/Pods.xcodeproj"', "retains CocoaPods reference"),
            ("ios/Runner.xcodeproj/project.pbxproj", "objects = {", "objects = { /* Pods_Runner.framework in Frameworks */", "retains CocoaPods reference"),
            ("macos/Runner.xcodeproj/project.pbxproj", "objects = {", "objects = { /* [CP] Check Pods Manifest.lock */", "retains CocoaPods reference"),
            ("scripts/upload_crashlytics_symbols.sh", 'PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT=""', 'PATH_TO_CRASHLYTICS_UPLOAD_SCRIPT="$PODS_ROOT/FirebaseCrashlytics/run"', "retains CocoaPods reference"),
            (".github/workflows/release.yml", 'UPLOAD_SYMBOLS="build/ios/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/upload-symbols"', 'UPLOAD_SYMBOLS="ios/Pods/FirebaseCrashlytics/upload-symbols"', "retains CocoaPods reference"),
            ("ios/Flutter/Debug.xcconfig", '#include "Generated.xcconfig"', "// removed", "missing required SPM-only token"),
            ("macos/Flutter/Flutter-Debug.xcconfig", '#include "ephemeral/Flutter-Generated.xcconfig"', "// removed", "missing required SPM-only token"),
            ("macos/Runner.xcworkspace/contents.xcworkspacedata", 'location = "group:Runner.xcodeproj"', 'location = "group:Other.xcodeproj"', "missing required SPM-only token"),
            ("ios/Runner.xcodeproj/project.pbxproj", "relativePath = Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage;", "relativePath = Removed;", "missing required SPM-only token"),
            ("scripts/upload_crashlytics_symbols.sh", "flutterfire upload-crashlytics-symbols", "removed", "missing required SPM-only token"),
            (".github/workflows/release.yml", "flutterfire upload-crashlytics-symbols", "removed", "missing required SPM-only token"),
            (".github/workflows/pr-checks.yml", "python3 tool/ci/check_apple_spm_test.py", "python3 tool/ci/removed.py", "missing required SPM-only token"),
        )
        for rel, old, new, marker in cases:
            clone_host_tree(self.root)
            path = self.root / rel
            text = path.read_text(encoding="utf-8")
            self.assertIn(old, text, rel)
            path.write_text(text.replace(old, new, 1), encoding="utf-8")
            self.assertTrue(any(rel in item and marker in item for item in validate_apple_spm_root(self.root)), (rel, marker))


class CrashlyticsSymbolUploadScriptTest(unittest.TestCase):
    def run_script(self, root, platform, configuration="Release", **options):
        env, dispatch_log, spm_script, pods_script = upload_script_env(root, platform, **options)
        env["CONFIGURATION"] = configuration
        result = subprocess.run(["/bin/bash", str(ROOT / "scripts/upload_crashlytics_symbols.sh"), platform], env=env, capture_output=True, text=True, timeout=20)
        dispatched = dispatch_log.read_text(encoding="utf-8").splitlines() if dispatch_log.exists() else []
        return result, dispatched, spm_script, pods_script

    def write_spm_run(self, root, path):
        path = Path(root) / path / "SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/bash\nexit 0\n", encoding="utf-8")
        path.chmod(0o755)
        return path

    def run_layout(self, root, platform, build_dir, build_root):
        env, log, _, _ = upload_script_env(root, platform, spm_fixture=False)
        project = str(root / "repo" / platform)
        env.update(BUILD_DIR=str(build_dir), BUILD_ROOT=str(build_root),
                   SRCROOT=project, PROJECT_DIR=project)
        result = subprocess.run(
            ["/bin/bash", str(ROOT / "scripts/upload_crashlytics_symbols.sh"), platform],
            env=env, capture_output=True, text=True, timeout=20,
        )
        return result, log.read_text().splitlines() if log.exists() else []

    def assert_single_spm_dispatch(self, result, dispatched, platform, expected_script):
        self.assertEqual(0, result.returncode, result.stderr)
        self.assertEqual(1, dispatched.count("CALL"))
        self.assertEqual(["CALL", "upload-crashlytics-symbols"], dispatched[:2])
        self.assertIn(f"--upload-symbols-script-path={expected_script}", dispatched)
        self.assertIn(f"--platform={platform}", dispatched)

    def test_sibling_platform_only_checkout_fails_closed(self):
        for platform, sibling in (("ios", "macos"), ("macos", "ios")):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as directory:
                root = Path(directory) / "fixture"
                repo = root / "repo"
                sibling_run = self.write_spm_run(repo, f"build/{sibling}")
                build_dir = repo / ("build/macos/Build/Products" if platform == "macos" else "build/ios")
                build_dir.mkdir(parents=True, exist_ok=True)
                result, dispatched = self.run_layout(root, platform, build_dir, build_dir)
                self.assertNotEqual(0, result.returncode, result.stdout)
                self.assertEqual([], dispatched)
                self.assertIn("SourcePackages", result.stderr)
                self.assertNotIn(str(sibling_run), result.stdout + result.stderr)

    def test_active_platform_checkout_selection_across_layouts(self):
        archive = "dd/Build/Intermediates.noindex/ArchiveIntermediates/Runner"
        layouts = (
            ("ios", "repo/build/ios", "repo/build/ios"),
            ("macos", "repo/build/macos/Build/Products", "repo/build/macos"),
            ("ios", "dd/Build/Products/Release-iphoneos", "dd"),
            ("ios", archive, "dd"),
            ("ios", archive, "repo/build/ios"),
            ("macos", archive, "repo/build/macos"),
        )
        for platform, build, active in layouts:
            with self.subTest(build=build, active=active), tempfile.TemporaryDirectory() as directory:
                root = Path(directory) / "fixture"
                self.write_spm_run(root, "repo/build/ios")
                self.write_spm_run(root, "repo/build/macos")
                active_script = self.write_spm_run(root, active)
                build_dir = root / build
                build_dir.mkdir(parents=True, exist_ok=True)
                result, dispatched = self.run_layout(root, platform, build_dir, build_dir)
                self.assert_single_spm_dispatch(result, dispatched, platform, active_script)

    def test_release_dispatches_spm_checkout_on_both_platforms(self):
        for platform in ("ios", "macos"):
            with self.subTest(platform=platform), tempfile.TemporaryDirectory() as directory:
                result, dispatched, spm_script, pods_script = self.run_script(directory, platform, pods_fixture=True, spm_fixture=True)
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertIn("CALL", dispatched)
                self.assertIn(f"--upload-symbols-script-path={spm_script}", dispatched)
                self.assertIn(f"--platform={platform}", dispatched)
                self.assertNotIn(f"--upload-symbols-script-path={pods_script}", dispatched)

    def test_pods_only_or_missing_spm_fails_and_debug_skips(self):
        for platform in ("ios", "macos"):
            for pods_fixture in (True, False):
                with tempfile.TemporaryDirectory() as directory:
                    result, dispatched, _, _ = self.run_script(directory, platform, pods_fixture=pods_fixture, spm_fixture=False)
                    self.assertNotEqual(0, result.returncode)
                    self.assertEqual([], dispatched)
                    self.assertIn("SourcePackages", result.stderr)
            with tempfile.TemporaryDirectory() as directory:
                result, dispatched, _, _ = self.run_script(directory, platform, configuration="Debug", spm_fixture=False)
                self.assertEqual(0, result.returncode, result.stderr)
                self.assertIn("Debug", result.stdout)
                self.assertEqual([], dispatched)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] == "--root":
        if len(argv) != 2:
            print("usage: check_apple_spm_test.py [--root PATH]", file=sys.stderr)
            return 2
        root = Path(argv[1]).resolve()
        violations = validate_apple_spm_root(root)
        print("\n".join(violations) or f"APPLE_SPM_ONLY_OK: {root}")
        return 1 if violations else 0
    unittest.main(argv=[sys.argv[0]] + argv)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
