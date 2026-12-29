# AI Repo Map

Use this for unfamiliar or multi-subsystem tasks. For known files or exact symbols, open them directly. For documentation-only tasks, skip testing and build notes.

## Task Routing

| Task | Read first | Then |
|------|-----------|------|
| Any Dart code or test change | `doc/AI_TESTING_NOTES.md` | Domain-specific file below |
| Independent PR review / post-push delta review | `.agents/skills/decent-review/SKILL.md` | `doc/AGENT_WORKFLOW.md` (G4), linked issue, actual PR diff and evidence |
| Related-PR integration / merge-batch analysis | `.agents/skills/decent-integration/SKILL.md` | `doc/AGENT_WORKFLOW.md` §5 (authoritative G5 report), live PR SHAs/diffs and combined evidence |
| BLE transport, connection, GATT errors | `doc/AI_BLE_NOTES.md` | `lib/src/services/ble/`, `lib/src/controllers/connection/` |
| Bengle machine (MMR surface, capability mixins, wake sync) | `doc/device-notes/bengle.md` | `lib/src/models/device/impl/bengle/`, `lib/src/models/device/impl/de1/unified_de1/*_capability.dart` |
| DE1 firmware, serial behavior, profile sync | `doc/device-notes/de1.md` | `lib/src/models/device/impl/de1/`, `lib/src/controllers/de1_controller.dart` |
| Named scale protocols and readiness | `doc/device-notes/scales.md` | `lib/src/models/device/impl/`, `lib/src/controllers/scale_controller.dart` |
| Named sensor protocols | `doc/device-notes/sensors.md` | `lib/src/models/device/impl/sensor/`, `lib/src/controllers/sensor_controller.dart` |
| Simulated device behavior | `doc/device-notes/simulators.md` | `lib/src/services/simulated_device_service.dart`, `lib/src/models/device/impl/mock_de1/`, `lib/src/models/device/impl/mock_scale/`, `lib/src/models/device/impl/bengle/mock_bengle.dart`, `lib/src/models/device/impl/replay/mock_replay_de1.dart`, `lib/src/models/device/impl/sensor/mock/`, `lib/src/models/device/impl/simulated_shot_weight_model.dart` |
| REST/WS endpoint changes | `doc/AI_API_NOTES.md`, read spec first | `lib/src/services/webserver/` |
| DE1 machine state, shot state | — | `lib/src/controllers/de1_state_manager.dart`, `de1_controller.dart`, `shot_sequencer.dart` |
| Profile/workflow serialization | `doc/Profiles.md` | `lib/src/models/data/`, `lib/src/services/database/daos/` |
| Database schema/migration | `doc/AI_STORAGE_NOTES.md` | `lib/src/services/database/database.dart`, `lib/src/services/database/daos/`, `lib/src/services/database/mappers/` |
| Plugin API or permissions | `doc/Plugins.md` | `lib/src/plugins/plugin_manager.dart`, `plugin_host.dart` |
| Bundled plugin implementation | `doc/AI_PLUGINS_NOTES.md`, `doc/Plugins.md` | `assets/plugins/`, pinned upstream repositories for generated bundles |
| Example plugin implementation | `doc/Plugins.md` | `examples/plugins/*/plugin.js`, matching `README.md`, manifest and host boundary |
| Skin serving or WebUI | `doc/Skins.md` | `lib/src/webui_support/`, `lib/src/services/webserver/webui_handler.dart` |
| Device discovery or connection | `doc/DeviceManagement.md` | `lib/src/controllers/connection_manager.dart` |
| Build, platform, CLI flags | `doc/AI_BUILD_NOTES.md` | `Makefile`, `pubspec.yaml` |
| Crashes, error tracing | `doc/AI_DEBUG_NOTES.md` | `lib/src/services/telemetry/crashlytics_error_filter.dart` |
| Onboarding or settings UI | — | `lib/src/onboarding_feature/`, `lib/src/settings/`, `lib/src/launcher/` |
| App language, translated strings | `doc/plans/archive/app-localization/design.md` | `lib/src/localization/`, `lib/src/settings/app_language.dart`, `lib/src/feedback_feature/translation_report_overlay.dart`, `lib/src/feedback_feature/translation_report_guard.dart` |
| App startup readiness | `doc/DeviceManagement.md` | `lib/src/services/app_startup_coordinator.dart`, `lib/src/app.dart`, `lib/main.dart` |
| Release process | `doc/RELEASE.md` | `.github/workflows/release.yml` |
| Historical design rationale | — | `doc/plans/archive/` — search for the feature name |

## Coupling

When you change X, also check Y and Z.

| Changing... | Must also check... | Why |
|-------------|---------------------|-----|
| BLE transport (`universal_ble_transport.dart`) | `UnifiedDe1Transport`, `De1Controller`, `ConnectionManager`, `CharSubscriptions`, crashlytics error filter, all transport tests | All layers share the `DataTransport` interface; gone-device handling affects error filtering |
| REST/WS endpoint (handler) | API spec (`rest_v1.yml` / `websocket_v1.yml`), router (`_init()`), `doc/Api.md`, handler test | Spec must stay in sync; stale spec = stale agent knowledge |
| Database schema (`database.dart`) | `@Database` version bump, migration in `onUpgrade`, DAOs, mappers, domain models (import prefixes) | Schema drift breaks persistence silently |
| Profile/workflow serialization | `Workflow.fromJson()`, `ProfileDao`, `ProfileStorageService`, legacy field backfill, spec | Dual representation (`context` + legacy fields); both must stay in sync |
| `ConnectionManager` | 7 collaborators (`DisconnectExpectations`, `StatusPublisher`, `ScanReportBuilder`, `DisconnectSupervisor`, `EarlyConnectWatcher`, `ScanOrchestrator`, `PolicyResolver`) | Delegate to the right collaborator rather than growing the manager |
| `De1StateManager` | `ShotSequencer`, `SteamSequencer`, `ScaleController` (sleep/wake), `ConnectionManager` (reconnect) | Machine state transitions cascade to shot lifecycle, scale power, and reconnect logic |
| Plugin API or permissions | `PluginManager`, `PluginHost`, [decentespresso/dye2](https://github.com/decentespresso/dye2), [decentespresso/shot-upload](https://github.com/decentespresso/shot-upload), [decentespresso/decaid-dcamp-plugin](https://github.com/decentespresso/decaid-dcamp-plugin), `doc/Plugins.md`, bundled plugin assets | Plugin host + bundled plugins must stay compatible |
| WebUI / skin serving | `lib/src/webui_support/`, `lib/src/services/webserver/webui_handler.dart`, `doc/Skins.md` | Skin install, serving, and metadata are coupled |
| Device discovery | `DeviceMatcher`, `BleServiceIdentifier`, `ScanStateGuardian`, `ScanOrchestrator`, `doc/DeviceManagement.md` | Name matching, service verification, and scan lifecycle are interdependent |
| `BatteryController` / charging | `charging_logic.dart`, `De1Controller`, `doc/device-notes/de1.md` | Charger mode logic depends on DE1 FW quirks |

## Repository Map Check

The map is verified by `tool/ci/check_repo_map.py`, with regression tests in `tool/ci/check_repo_map_test.py`. Both run in the `Test Decent app skill docs` PR-checks step; run them locally with:

```sh
python3 tool/ci/check_repo_map.py
python3 tool/ci/check_repo_map_test.py
```

Every concrete repository-relative path written here as an inline code span must exist, resolved from the repository root; a reference ending in `/` must be a directory, and a failure names the map line and the path. Fenced blocks, commands, external URLs, absolute paths, basename-only hints, and wildcard or placeholder spans (`examples/plugins/*/plugin.js`, `<name>`, `{dye2,shot}`) are not treated as paths, so generated and untracked assets such as the fetched plugin bundles are described by name under `assets/plugins/` instead of by their own paths.

## Focused Tests

```sh
flutter test                                  # All tests
flutter test test/path/to/test.dart           # Specific file
flutter test --name "test pattern"            # Specific test
flutter analyze                               # Static analysis
# Format changed Dart files: see AGENTS.md -> Verification step 1.
```

API smoke test: `scripts/sb-dev.sh start` then `curl` / `websocat` per `.agents/skills/decent-app/verification.md`.

## Avoid Reading Unless Needed

- `doc/plans/archive/` — historical design docs. Useful for why a decision was made, stale for current code.
- `test/` test files — read only the ones relevant to the change.
- `assets/` assets unrelated to API specs.
- `ios/`, `android/`, `macos/`, `linux/`, `windows/` — platform-native project files. Only touch when adding platform capabilities.
- dye2.reaplugin under `assets/plugins/` — generated from the latest [decentespresso/dye2](https://github.com/decentespresso/dye2) release by `scripts/fetch_dye2_plugin.sh` (see `doc/Plugins.md`). Do DYE2 work in that repository, not against the generated Decaid asset.
- shot-upload.reaplugin under `assets/plugins/` — generated from the pinned [decentespresso/shot-upload](https://github.com/decentespresso/shot-upload) release by `scripts/fetch_shot_upload_plugin.sh`. Do shot-upload behavior work in that repository, not against the generated Decaid asset.
- dcamp.reaplugin under `assets/plugins/` — generated from the pinned [decentespresso/decaid-dcamp-plugin](https://github.com/decentespresso/decaid-dcamp-plugin) release by `scripts/fetch_dcamp_plugin.sh`. Do dcamp behavior work in that repository, not against the generated Decaid asset.
