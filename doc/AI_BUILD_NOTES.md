# AI Build Notes

Read this when building, running, flashing, or touching platform configuration. Skip it for pure Dart/logic changes that don't touch native code or build tooling.

## Common Commands

Prefer `./flutter_with_commit.sh` for all runs — it injects the git commit hash and respects `.env.dev`. Pass `--dart-define` flags through it.

```bash
# Run
./flutter_with_commit.sh run                                    # Standard
./flutter_with_commit.sh run --dart-define=simulate=1           # All simulated
./flutter_with_commit.sh run --dart-define=simulate=machine,scale

# Test & Lint
flutter test                                   # All tests
flutter test test/path/to_test.dart            # Specific file
flutter test --name "test pattern"             # Specific test
flutter analyze                                # Static analysis
# Format changed Dart files: see AGENTS.md -> Verification step 1.

# Build (Linux via Docker/Colima)
make build-arm                                 # ARM64 binary
make build-amd                                 # x86_64 binary
make dual-build                                # Both architectures
```

## Simulate Modes

Device selection, replay behavior, and corpus generation are documented in
[`device-notes/simulators.md`](device-notes/simulators.md).

### `simulate=0` mode

`--dart-define=simulate=0` enables the debug infrastructure (API routes,
no-Firebase, no-telemetry) while creating zero simulated devices. Use it for
temporary real-hardware tuning builds where debug endpoints must be reachable.

- Enables debug REST routes (`/api/v1/debug/*`)
- Creates no simulated devices — all BLE/USB hardware is real
- Disables Firebase and telemetry
- Must not be used for production releases

## Platform Config

**Supported platforms:** Android (primary), macOS, Linux, Windows, iOS.

### Windows CI and native toolchain

Windows development, release and PR jobs run on explicit `windows-2025`, not rolling `windows-latest`; the
previous `windows-2022` job configuration on `main` is the documented rollback in `doc/RELEASE.md`. The PR
`windows-bootstrap` job is the cold full build with caches disabled; development `platform=windows` and
release dry-run dispatches use the cached setup and exercise packaging. Windows builds resolve the actual
CMake-selected Visual Studio instance, toolset, compiler and CMake version from `build/windows/x64`, map the
matching x64 CRT through that instance's `vcvarsall.bat` in `scripts/ci/package_windows.py`, and fail closed
on missing, mismatched or ambiguous toolchain/runtime evidence. Release packages the app-local runtime DLLs;
development keeps its no-CRT artifact. Packaging tests live in `tool/ci/test_windows.py` and run in the
Windows PR `windows-bootstrap` job and the Ubuntu `tools` job.

### Windows native plugin coroutine compatibility

`flutter_inappwebview_windows` stays at `0.7.0-beta.3`; only its `flutter_inappwebview_windows_plugin` target
gets the private `_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS` definition when
`CMAKE_CXX_COMPILER_ID` is exactly `MSVC` and `MSVC_VERSION` is 1951+. The threshold follows
microsoft/STL#5804 (the `<experimental/coroutine>` STL1011 error ships in 14.51; 14.50 only warned on
`/await`) and upstream flutter_inappwebview#2869/#2937; the hosted cold build failed on 14.52.37025, and no
earlier compiler failure is evidenced. The guard skips absent targets, clang-cl, older or non-MSVC compilers
and adds no interface definition. Remove it once the plugin builds as C++20 `<coroutine>` or ships a fix.

`permission_handler_windows` moves from `0.2.1` to official hosted `0.2.3` (SHA-256
`f411872409a099a7f4826f80cb98cb903317be890cbf8a2e6d062024cd88e4fb`), the only lockfile change; it drops
`/await` but keeps C++20 (baseflow/flutter-permission-handler#1569, verified against the pub.dev archive).
`flutter pub get --enforce-lockfile` resolves with no drift. Local tests prove only the lock pins and CMake
target/compiler/toolset/absent-target configuration; hosted Windows 2025 cold/cached builds, plugin
compilation, WebView/skin and permission smoke, and clean Windows 10/11 release-ZIP runs remain merge gates.

### Apple builds use Swift Package Manager only

macOS and iOS resolve every native plugin and Firebase through the
Flutter-generated Swift package (`FlutterGeneratedPluginSwiftPackage`) and
Xcode Swift Package Manager. No CocoaPods installation, `pod install`, Podfile,
or Ruby/CocoaPods setup is required or invoked by `flutter pub get` or clean
builds. `pubspec.lock`, `ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
`macos/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
and `macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved` carry the
pins; keep them updated only with a justified dependency change. The first
clean build resolves remote packages into `build/ios/SourcePackages` or
`build/macos/SourcePackages` and needs network access; later builds reuse them.

Crashlytics symbol delivery stays SPM-only. The Xcode build phases call
`scripts/upload_crashlytics_symbols.sh` (Debug skips) and the iOS release dSYM
step reads
`build/ios/SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/upload-symbols`;
the helper discovers `SourcePackages/checkouts/firebase-ios-sdk/Crashlytics/run`.
Do not add CocoaPods paths or fallbacks.

Release checks that need signing credentials, notarization or physical devices
remain external gates: signed/notarized macOS ZIP/DMG with signature, Sparkle,
updater and packaged serial enumeration smoke; signed iOS archive/IPA with
symbol upload, TestFlight and real-device camera/plugin/BLE smoke.

macOS PATs use a separate AES-256-GCM file while the existing account backend is unchanged; standard `flutter build macos --debug --no-pub` is supported without a new capability.

- `flutter_with_commit.sh` injects the git commit hash as a compile-time constant via `--dart-define`.
- CI uses pinned Flutter version. Linux build smoke runs via Docker.
- Android uses `ForegroundTaskService` for background BLE. Auto-stops 5min after disconnect; auto-restarts on reconnect.
- Skin `exitApp()` backgrounds Android with `moveTaskToBack(true)` on the `app/lifecycle` channel rather than finishing the activity, so the BLE connection and wake schedules keep running. Desktop quits through `exitApplication(AppExitType.cancelable)`; iOS cannot close itself, so the call does nothing there.
- `Makefile` targets: `build-arm`, `build-amd`, `dual-build` (Linux only, requires Docker/Colima).

## Skin Camera Permissions on Apple Platforms

iOS uses the existing permission handler after per-skin consent. The pinned
`permission_handler_apple` 9.4.10 Swift package derives its per-permission
defines from `ios/Runner/Info.plist`; the existing `NSCameraUsageDescription`
produces `PERMISSION_CAMERA=1` without a Podfile or xcconfig define. The same
manifest also enables the handler strategies for other existing usage keys
(`NSMicrophoneUsageDescription`, `NSPhotoLibraryUsageDescription`,
`NSBluetoothAlwaysUsageDescription` and the location keys); notifications is
enabled by the package default. Those defines do not add usage descriptions or
entitlements. Leave the plist unchanged unless the permission policy changes,
and clear DerivedData/package resolution after editing it so the package
manifest re-evaluates. macOS uses the
`com.reaprime/skin_camera` method channel in `MainFlutterWindow` because the
installed permission handler does not provide a macOS backend. Keep
`NSCameraUsageDescription` and the camera entitlement in both Debug/Profile
and Release builds. Neither path requests microphone access.

Keep `NSMicrophoneUsageDescription` in the iOS app plist for native file-input
recording. PR #939's iPhone crash report confirms that the iOS system video
picker configures an audio input and TCC kills the process without this key,
before the Dart permission callback runs. The description lets iOS ask for
permission; it does not grant access. Native iOS video can include audio after
OS consent. Keep live WebView microphone requests denied and do not add the
macOS microphone description or audio-input entitlement. The pinned macOS file
picker uses NSOpenPanel and does not record video.
Run `python3 tool/ci/check_apple_camera_privacy_test.py` to check these privacy
declarations and the macOS entitlement boundary. Normal PR CI runs this
lightweight cross-platform check, not native Apple builds. PR #939 obtained
successful unsigned iOS/macOS release compilation on `b5a50097` with Flutter
3.44.2 and Xcode 26.3; see the evidence in
`doc/plans/archive/skin-camera/native-video-privacy.md`. The temporary build
jobs and unsigned symbol-upload bypass were removed afterward; this camera
fix does not change the repository's Apple build or symbol-upload policy.

The pinned WebView plugin exposes WKWebView media permission callbacks on iOS
15+ and macOS 12+, but not an Apple file-input chooser callback. Do not treat
live-camera consent as a native file-input capture guard. Another tester must
verify system privacy prompts, localhost capture and lifecycle behavior on
real Apple devices; neither CI compilation nor Windows widget tests cover
those runtime paths.

## Footgun #1: Xcode 26.4 / flutter_inappwebview

**Symptom:** `flutter build macos` fails with `Swift 6.3 error: protocol 'ASWebAuthenticationPresentationContextProviding' requires 'presentationAnchor(for:)' to be available in macOS 10.14 and newer`.

**Root cause:** Upstream `flutter_inappwebview_macos` plugin bug — `presentationAnchor(for:)` annotated `@available(macOS 10.15, *)`, narrower than the protocol requirement (10.14). Swift 6.3 promotes this from warning to hard error. Xcode 26.3 still builds fine.

**Fix:** `dependency_override` in `pubspec.yaml` pointing to fork `wangqiang1588/flutter_inappwebview` (commit `fc33a449`). Upstream PR #2809 is open but unreviewed (3+ months).

**Impact:** Blocks local macOS smoke-testing only. CI (Linux) and Android builds unaffected.

**Track:** Remove override once upstream #2809 merges + plugin release ships.

## Footgun #2: Serial Probe Write Hang

**Symptom:** Windows startup freezes when a non-Decent USB-serial device sits on a COM port.

**Root cause (fixed PR #241):** Serial discovery probes every port with MMR writes; `write(timeout:0)` blocked forever + unbounded `drain()` froze the main isolate in native FFI. Dart `.timeout()` couldn't fire.

**Fix:** Finite 500ms per-chunk write timeout + bail on zero-progress, `drainWithTimeout` polling `bytesToWrite`.

## Bengle EBus tap (hardware verification)

See [`device-notes/bengle.md`](device-notes/bengle.md#ebus-tap).

## Footgun #3: `codesign --deep` destroys Sparkle's Installer XPC

**Symptom:** After a signed/notarized update, Sparkle's "Update failed" alert or a silent failure to relaunch. The app builds and notarizes fine.

**Root cause:** `codesign --deep --force --entitlements <host.plist>` re-signs every nested binary (Sparkle.framework, Installer.xpc, Updater.app, Autoupdate) with the HOST's entitlements. The sandboxed Installer XPC service needs its own embedded entitlements; clobbering them breaks the sandbox escape that replaces the app in `/Applications`. Sparkle explicitly warns against `--deep`.

**Fix:** `scripts/sign_macos_deepest_first.sh` signs Sparkle's nested helpers deepest-first (`Installer.xpc` → `Downloader.xpc` → `Updater.app` → `Autoupdate` → framework → host), each without `--entitlements` so existing embedded entitlements survive; only the host app gets `Release.entitlements`. Gates in `scripts/verify_macos_signature.sh` (Team ID, Hardened Runtime, mach-lookup names, no `get-task-allow`) run before and after notarization.

## Footgun #4: `codesign` does not expand `$(PRODUCT_BUNDLE_IDENTIFIER)`

**Symptom:** The signed app's entitlements contain the literal string `$(PRODUCT_BUNDLE_IDENTIFIER)-spks`, so Sparkle's XPC lookup fails (the XPC registers as `net.tadel.reaprime-spks`).

**Root cause:** `codesign --entitlements` takes the file as-is; Xcode build-variable expansion happens only in Xcode's own signing step. The signing script sed-expands the bundle id before signing (see `scripts/sign_macos_deepest_first.sh`).

**Fix:** Never hand `Release.entitlements` to `codesign` unexpanded. The verification script also greps for the unexpanded variable.

**Note (App Store):** `com.apple.security.temporary-exception.mach-lookup.global-name` is not permitted in Mac App Store builds. Any future `APP_STORE=true` macOS build must drop the Sparkle keys/entitlements and keep self-update disabled.

## Footgun #5: iOS file picker returns unreadable security-scoped folders

**Symptom:** On iOS, installing a plugin (or importing a de1app folder, skin live-edit, data restore) via the file picker fails with `PathAccessException: Directory listing failed ... (OS Error: Operation not permitted, errno = 1)`. The picked path lives under `Mobile Documents/com~apple~CloudDocs/...` (iCloud Drive) or another app's sandbox — outside our container.

**Root cause:** `FilePicker.getDirectoryPath()` uses `UIDocumentPickerModeOpen`, which hands the app a *security-scoped* URL. Reading it requires `startAccessingSecurityScopedResource()`, which file_picker never calls — it only returns `url.path`. The app has no `UIFileSharingEnabled`/iCloud entitlement, so its own Documents folder is not browsable in Files either.

**Fix (PR #609):** `SecurityScopedFilePlugin` (`ios/Runner/AppDelegate.swift`, channel `com.reaprime/security_scoped`) calls `startAccessingSecurityScopedResource` on the reconstructed URL and retains it until Dart releases it. `SecurityScopedFileService` (Dart) wraps every `getDirectoryPath` pick site: plugin install, de1app import, skin live-edit, data restore. The service auto-releases the previously held folder on the next pick, keeping the native registry bounded; `stopAccessing` releases explicitly (plugin install releases after the staged copy). Access is deliberately held for the session for long-lived flows (skin live-edit serves the folder over HTTP on demand).

**Impact:** iOS only; the channel is a no-op elsewhere (`Platform.isIOS` guard). Do not add new `FilePicker.getDirectoryPath()` consumers without routing them through `SecurityScopedFileService`.

## Footgun #6: macOS App Sandbox grants only the selected save URL, not its siblings

**Symptom:** an export that stages a temporary file next to the user's chosen
save path works on Linux, Docker and CI, then fails in the signed macOS build
with a permission error.

**Root cause:** the macOS build runs with `com.apple.security.app-sandbox` and
`com.apple.security.files.user-selected.read-write`
(`macos/Runner/Release.entitlements`). The file picker grants access to the
selected URL, not to arbitrary files in its directory, so creating a sibling
temporary file or staging directory is denied. It does not reproduce on Linux
because the Linux build is unsandboxed.

**Handling:** stage in the app's own temporary directory (`TempArchiveDir`, i.e.
`Directory.systemTemp`) and copy the finished file onto the selected path.
`writeArchiveToDestination` (`lib/src/services/export/archive_export.dart`) does
exactly this. Do not stage beside a user-selected destination. Do not substitute
a plain `File.rename` as the final step either: it does not overwrite an
existing destination on Windows, and it crosses directories that the sandbox may
not permit.

## Footgun #7: A fresh git worktree cannot build Android

**Symptom:** `scripts/sb-dev.sh start --platform <serial>` inside a linked git
worktree fails with
`Execution failed for task ':app:validateSigningDebug'` /
`Keystore file '<worktree>/android/app/debug.keystore' not found for signing config 'debug'`.

**Root cause:** `android/app/debug.keystore` is gitignored, so it exists only in
the primary checkout; `git worktree add` does not copy it.

**Handling:** copy it from the primary repo before building:
`cp <primary>/android/app/debug.keystore <worktree>/android/app/debug.keystore`.

## Footgun #8: Android plugins that are not ready for AGP 9 (#946)

The Android build uses the versions from Flutter 3.47's template: Gradle 9.3.1,
AGP 9.1.0 and KGP 2.4.0. `android/gradle.properties` keeps
`android.builtInKotlin=false` and `android.newDsl=false`, as the template does,
because many plugins still apply KGP themselves.

Two plugins need help from `android/build.gradle.kts`:

- `file_picker` 11 does not apply KGP on AGP 9, so with built-in Kotlin off its
  Kotlin sources are never compiled and `GeneratedPluginRegistrant.java` fails
  with `cannot find symbol: class FilePickerPlugin`. The root build applies KGP
  for it. Remove this with `file_picker` 12 or later.
- `flutter_js` sets its Kotlin target to 1.8 but no Java target. AGP 9 raised
  the Java default to 11, which fails with `Inconsistent JVM Target
  Compatibility`. The root build sets its Java target to 1.8. Remove this once
  the fork sets `compileOptions`.

`android/app/build.gradle.kts` orders `package<Variant>UnitTestForUnitTest` after
`copyFlutterAssets<Variant>`, because Gradle 9 rejects the undeclared dependency
and `:app:testDebugUnitTest` fails without it.

**Release builds upload to Firebase.** `uploadCrashlyticsMappingFileRelease`
sends the R8 mapping file to the project's Crashlytics on every release build,
including local ones. PR checks do not build Android, so build debug and release
locally after changing any of these versions.

## CLI Parameters

The app supports several command-line flags for headless/calibration-station use. See PR #349 and #352 for full details. This is an option catalogue, not a runnable script: pass the flags separately as described below the list.

```text
./flutter_with_commit.sh run --dart-define=simulate=1 \
  --serial                    # Serial-only mode; skip BLE service creation
  --bypass-onboarding         # Skip onboarding, go straight to launcher
  --force-onboarding          # Re-arm onboarding screens by clearing their completion flags
  --direct                    # Auto-select the first discovered device; skip picker
  --skin=<id>                 # Pre-select skin by ID
  --skin-path=<path>          # Pre-select skin by filesystem path
  --no-account                # Skip DecentAccountService (headless Linux with no desktop session)
  --dummy-account             # Isolated demo identity; debug + explicit dart-define only
  --trust-consent=<key>       # Trust one account-proxy caller for this process; repeatable
  --trust-all-consent         # Trust every account-proxy caller for this process
  --extensions-token=<value>  # Accept this bearer for plugin and skin management (extensions:manage); 32+ chars
  --check-native-dependencies # macOS only: admit native plugins, enumerate real serial ports, exit nonzero on failure
```

All flags are optional. Combine as needed. `--dummy-account` is safe only with a debug build and `--dart-define=DECAID_ENABLE_DUMMY_ACCOUNT=true`; it uses an in-memory credential store and offline account clients. See [`shot-upload-onboarding.md`](shot-upload-onboarding.md) for isolated persona instructions. `--no-account` is specifically for headless Linux stations where `libsecret` blocks on XDG secrets portal. `--force-onboarding` is the inverse of `--bypass-onboarding`: it clears the persisted onboarding completion flags so the welcome, login, and import screens show again on the next launch, and it wins if both are passed. Consent keys use `skin:<installed-id>`, `plugin:<id>`, or `api:<token-id>`; API token labels are presentation-only. Both trust flags are session-only and are never persisted. `--extensions-token` registers a process-lifetime bearer token with the `extensions:manage` scope. It is what the plugin and skin management routes accept while extension management protection is ON; with the setting OFF (the default) those routes need no credential, and the flag only shows up in the authorization logs (see `doc/Plugins.md` -> "Authorization"). The value is never persisted, and a value shorter than 32 characters or containing spaces or commas is ignored with a severe log line. Generate one with `openssl rand -hex 32`. The `DECAID_EXTENSIONS_TOKEN` environment variable registers the same token without putting it in the process arguments, which other local users can read; the flag wins when both are set. Both are for development, headless testing and automation; a device in service gets a named, revocable token from the native API access tokens section. With `flutter run`, pass each app flag separately as `--dart-entrypoint-args=<flag>`; `--dart-define` does not populate `main()` arguments. With `scripts/sb-dev.sh`, pass each app flag separately as `--app-arg <flag>` and repeat `--app-arg` for multiple flags. Entrypoint arguments reach `main()` on desktop and `flutter-tester`; the Android and iOS launch paths in `flutter_tools` do not forward them, so on a tablet both mechanisms are inert. See `.agents/skills/decent-dev/SKILL.md` for the Android onboarding reset procedure.

### Native dependency check (`--check-native-dependencies`)

macOS only, and it exits before normal diagnostics, services and device discovery. In order it takes new-owner recovery ownership through the same opener normal startup uses, awaits `admitNativePlugins()`, reads the real Dart FFI `SerialPort.availablePorts`, and prints `Native dependency check passed: <n> serial port(s) enumerated` with exit code 0. A refused recovery admission, a refused plugin admission, a throwing enumeration or a nonzero raw status each print one line starting `Native dependency check failed` that names the stage and its error, release the recovery ownership this check took, and exit 1. The check writes no persistent diagnostic: the stable line goes to standard output, and the recovery gate's own stage diagnostic goes to standard error, so a failing artifact run leaves no `recovery-startup.log` behind. It never opens, configures or writes a port, and a genuinely empty inventory passes. `--print-storage-paths` still prints on a passing run and cannot mask a failure, because a failing check exits first. Any other platform exits 1 with the same failed prefix instead of starting the app, so no other platform's startup path changes.

The check fails closed when `LIBSERIALPORT_PATH` is set, as a `--dart-define` or in the effective launch environment, and in a build carrying the `simulate` define. The bundled resolver honours the override, so a check that ran with it would report on whatever library the caller chose instead of the one the artifact ships, and a simulated build is not the artifact a release gate verifies. Both defines are detected with `bool.hasEnvironment`, so an empty define (no value) is rejected too. The environment is read once from `Platform.environment` before admission, so a native `setenv` during admission cannot hide it from the check. Neither the Dart check nor `scripts/verify_macos_app_smoke.py` echoes the override value: both report only that one was supplied, so a CI log never carries a caller path.

**Pinned private API coupling.** In `libserialport` 0.3.0+1 (`0feae27`) `SerialPort.availablePorts` runs `sp_list_ports` through `Util.call`, which throws only when *errno* is nonzero: a negative status with errno 0 collapses to `[]`, so an empty inventory cannot distinguish "no ports" from "enumeration failed". `lib/src/services/serial/native_serial_smoke.dart` therefore imports `package:libserialport/src/{bindings,dylib}.dart` with import-local `implementation_imports`/`depend_on_referenced_packages` ignores on that one file, and calls the raw `sp_list_ports` through the already resolved `dylib` binding only when the public API reported no ports. It does not re-open the library, re-implement the path resolver or copy upstream code; `package:ffi` (already transitive) provides the out-parameter allocation. The raw status is authoritative and any value other than `SP_OK` throws, whether or not errno was recorded. A failed output is never dereferenced or freed, a successful list is freed once through `sp_free_port_list`, and the out slot is freed on every path. Bumping `libserialport` must re-check that file: the private binding signature, the `dylib` resolver getter and `sp_return.SP_OK` are pin-specific, and if upstream stops masking a negative status the extra observation becomes unnecessary.

**Limitation: two observations are not one proof.** The raw status is a second call, made after the public API already returned no ports. If the first call alone had masked a one-off failure and the second returned `SP_OK`, the check would pass, and it cannot attribute a failure to the first call. It deliberately does not retry an observed failure, so a throwing `availablePorts` fails the check immediately.

**Coverage.** `test/native_dependency_smoke_test.dart` covers the command path (ordering, refusal, admission failure, enumeration failure, raw-status failure, override fail-closed without echoing its value, simulated-build rejection, recovery ownership release, and a throwing release) and `test/services/serial/native_serial_smoke_test.dart` drives the real adapter with synthetic native callbacks and pointers, including cleanup on every path. Both run on every platform's `flutter test` job and are not runtime evidence that a packaged, signed and notarized Decaid can load its bundled framework. That evidence requires running `--check-native-dependencies` against the release artifact: `release.yml` builds on `macos-latest` with `flutter build macos --release` and no architecture override, so the shipped artifact is arm64, and Rosetta x86_64 stays covered only by the upstream resolver examples, not by signed Decaid runtime. Signed-release success remains unverified until an RC runs the check.

## Dev-Loop Skills

Driving a running app through its lifecycle: `.agents/skills/decent-app/SKILL.md`. Changing the code — gate, formatting, worktrees, tablet loop: `.agents/skills/decent-dev/SKILL.md`. A code change verified at runtime uses both. Managed by `scripts/sb-dev.sh`:

```bash
scripts/sb-dev.sh start      # Launch in simulate mode
scripts/sb-dev.sh reload     # Hot reload (preserves state)
scripts/sb-dev.sh hot-restart  # Full restart (resets state)
scripts/sb-dev.sh stop       # Kill the app
scripts/sb-dev.sh logs       # Tail logs
scripts/sb-dev.sh status     # Is it running?
```

Prefer `reload` over `hot-restart` — state is preserved.

## Logging

- Dart-side: `package:logging`, configured in `main.dart`.
- File log: `getApplicationDocumentsDirectory()/log.txt` (plus rotated `log.txt.1..3`).
- Android retrieval: `adb shell run-as net.tadel.reaprime cat app_flutter/log.txt` or `adb logcat`.

## Focused Checks

```sh
flutter analyze          # Minimum before any commit
flutter test             # Full suite before commit/PR
# Format changed Dart files: see AGENTS.md -> Verification step 1.
```

## Keeping Notes Fresh

Add build footguns, platform-specific quirks, and toolchain issues that would save debugging time. Prune when upstream fixes ship. Prefer fewer, sharper notes over long background.
