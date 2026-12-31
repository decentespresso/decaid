import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:collection/collection.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:logging/logging.dart';
import 'package:logging_appenders/logging_appenders.dart';
import 'package:reaprime/build_info.dart';
import 'package:reaprime/src/localization/l10n.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:reaprime/src/account/account_consent_prompter.dart';
import 'package:reaprime/src/controllers/battery_controller.dart';
import 'package:reaprime/src/controllers/bengle_probe_bridge.dart';
import 'package:reaprime/src/controllers/bengle_saw_bridge.dart';
import 'package:reaprime/src/controllers/bengle_steam_stop_bridge.dart';
import 'package:reaprime/src/controllers/hot_water_sequencer.dart';
import 'package:reaprime/src/controllers/steam_sequencer.dart';
import 'package:reaprime/src/controllers/connection_error.dart';
import 'package:reaprime/src/controllers/connection_manager.dart';
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/grinder_controller.dart';
import 'package:reaprime/src/controllers/remembered_device_sources.dart';
import 'package:reaprime/src/controllers/remembered_devices_controller.dart';
import 'package:reaprime/src/controllers/display_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/presence_controller.dart';
import 'package:reaprime/src/controllers/profile_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/sensor_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_device_sync.dart';
import 'package:reaprime/src/debug_feature/bengle_firmware_installer.dart';
import 'package:reaprime/src/debug_feature/firmware_managed_install.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/simulated_device.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/plugins/plugin_device_service.dart';
import 'package:reaprime/src/plugins/plugin_loader_service.dart';
import 'package:reaprime/src/plugins/plugin_source_service.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/services/github_credentials.dart';
import 'package:reaprime/src/services/github_rate_limit.dart';
import 'package:reaprime/src/services/wifi/wifi_scale_discovery_service.dart';
import 'package:reaprime/src/services/database/database.dart' hide Workflow;
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:reaprime/src/services/database/mappers/steam_mapper.dart';
import 'package:reaprime/src/services/database/mappers/bean_mapper.dart';
import 'package:reaprime/src/services/database/mappers/grinder_mapper.dart';
import 'package:reaprime/src/new_owner_recovery_view.dart';
import 'package:reaprime/src/services/storage/app_directories.dart';
import 'package:reaprime/src/services/storage/native_plugin_admission.dart';
import 'package:reaprime/src/services/storage/plugin_storage_ownership.dart';
import 'package:reaprime/src/services/storage/new_owner_recovery_owner.dart';
import 'package:reaprime/src/services/storage/new_owner_recovery_startup.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/ui/startup_failure_shell.dart';
import 'package:reaprime/src/services/storage/windows_preferences.dart';
import 'package:reaprime/src/services/storage/drift_bean_storage.dart';
import 'package:reaprime/src/services/storage/drift_grinder_storage.dart';
import 'package:reaprime/src/services/storage/drift_profile_storage.dart';
import 'package:reaprime/src/services/storage/bean_storage_service.dart';
import 'package:reaprime/src/services/storage/drift_storage_service.dart';
import 'package:reaprime/src/services/storage/grinder_storage_service.dart';
import 'package:reaprime/src/services/storage/profile_storage_service.dart';
import 'package:reaprime/src/services/account/account_consent_gate.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart';
import 'package:reaprime/src/services/account/decent_proxy_service.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';
import 'package:reaprime/src/services/account/shot_publication_service.dart';
import 'package:reaprime/src/account/shot_publication_prompter.dart';
import 'package:reaprime/src/services/account/proxy_token_store.dart';
import 'package:reaprime/src/controllers/account_tokens_controller.dart';
import 'package:reaprime/src/services/account/credential_store_factory.dart';
import 'package:reaprime/src/services/account/decent_oauth_client.dart';
import 'package:reaprime/src/services/account/decent_oauth_session_provider.dart';
import 'package:reaprime/src/services/account/development_identity.dart';
import 'package:reaprime/src/services/account/loopback_oauth_browser_adapter.dart';
import 'package:reaprime/src/services/account/mobile_oauth_browser_adapter.dart';
import 'package:reaprime/src/services/app_log_upload_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:reaprime/src/services/storage/hive_store_service.dart';
import 'package:reaprime/src/database_failure_view.dart';
import 'package:reaprime/src/services/export/support_package.dart';

import 'package:reaprime/src/services/storage/database_recovery.dart';
import 'package:reaprime/src/services/universal_ble_discovery_service.dart';
import 'package:reaprime/src/services/simulated_device_service.dart';
import 'package:reaprime/src/services/webserver/data_export/backup_data_sources.dart';
import 'package:reaprime/src/services/webserver_service.dart';
import 'package:reaprime/src/services/webserver/port_binding.dart';
import 'package:reaprime/src/services/webserver/api_listener.dart';
import 'package:reaprime/src/services/listener_recovery_coordinator.dart';
import 'package:reaprime/src/ui/webserver_port_conflict_app.dart';
import 'package:reaprime/src/services/macos_updater.dart';
import 'package:reaprime/src/services/update_check_service.dart';
import 'package:reaprime/src/services/firmware/bengle_firmware_release.dart';
import 'package:reaprime/src/services/firmware/firmware_activation_store.dart';
import 'package:reaprime/src/services/firmware/firmware_release_discovery_service.dart';
import 'package:reaprime/src/webui_support/webui_service.dart';
import 'package:reaprime/src/cli/cli_args.dart';
import 'package:reaprime/src/cli/native_dependency_smoke.dart';
import 'package:reaprime/src/webui_support/webui_storage.dart';
import 'package:window_manager/window_manager.dart';

import 'package:reaprime/src/controllers/scan_state_guardian.dart';

import 'src/app.dart';
import 'src/launcher/launcher_view.dart';
import 'src/services/app_startup_coordinator.dart';
import 'src/services/foreground_service.dart';
import 'src/services/network/multicast_lock_service.dart';
import 'src/settings/firmware_release_check_section.dart';
import 'src/settings/machine_settings_store.dart';
import 'src/settings/settings_controller.dart';
import 'src/settings/settings_service.dart';
import 'src/services/serial/serial_service.dart';
import 'src/services/serial/serial_service_desktop.dart';

import 'package:firebase_core/firebase_core.dart';

import 'firebase_options.dart';

import 'package:reaprime/src/services/telemetry/telemetry_service.dart';
import 'package:reaprime/src/services/warmup_logger.dart';
import 'package:reaprime/src/services/telemetry/boot_timing.dart';
import 'package:reaprime/src/services/telemetry/log_buffer.dart';
import 'package:reaprime/src/services/telemetry/error_report_throttle.dart';
import 'package:reaprime/src/services/telemetry/telemetry_forwarder_filter.dart';
import 'package:reaprime/src/services/webview_log_service.dart';
import 'package:reaprime/src/skin_feature/simulated_webview_device.dart';
import 'package:device_info_plus/device_info_plus.dart';

void assertProductionDeviceOperationWiring({
  required DeviceOperationAdmission admission,
  required De1Controller de1Controller,
  required ScaleController scaleController,
  required GrinderController grinderController,
  required AuxiliaryScaleRegistry auxiliaryScaleRegistry,
  required ConnectionManager connectionManager,
  required PluginLoaderService pluginLoaderService,
}) {
  final mismatched = <String>[];
  if (!identical(admission, de1Controller.admission)) {
    mismatched.add('de1Controller');
  }
  if (!identical(admission, scaleController.admission)) {
    mismatched.add('scaleController');
  }
  if (!identical(admission, grinderController.admission)) {
    mismatched.add('grinderController');
  }
  if (!identical(admission, auxiliaryScaleRegistry.admission)) {
    mismatched.add('auxiliaryScaleRegistry');
  }
  if (!identical(admission, connectionManager.admission)) {
    mismatched.add('connectionManager');
  }
  if (!identical(admission, pluginLoaderService.admission)) {
    mismatched.add('pluginLoaderService');
  }
  if (mismatched.isNotEmpty) {
    throw StateError(
      'Production device operation admission wiring mismatch: '
      '${mismatched.join(', ')}',
    );
  }
}

class KeepServiceRunningBinding {
  KeepServiceRunningBinding(
    this._settingsController, {
    void Function(bool value)? apply,
  }) : _apply = apply ?? ForegroundTaskService.setKeepRunning {
    _settingsController.addListener(_sync);
    _sync();
  }

  final SettingsController _settingsController;
  final void Function(bool value) _apply;

  void _sync() => _apply(_settingsController.keepServiceRunning);

  void dispose() {
    _settingsController.removeListener(_sync);
  }
}

Future<void> _setSystemInfoKeys(TelemetryService telemetryService) async {
  try {
    final deviceInfoPlugin = DeviceInfoPlugin();
    final deviceInfo = await deviceInfoPlugin.deviceInfo;
    final deviceData = deviceInfo.data;

    await telemetryService.setCustomKey('os_name', Platform.operatingSystem);
    await telemetryService.setCustomKey(
      'os_version',
      Platform.operatingSystemVersion,
    );
    await telemetryService.setCustomKey('app_version', BuildInfo.commitShort);

    final deviceModel =
        deviceData['model'] ?? deviceData['computerName'] ?? 'unknown';
    await telemetryService.setCustomKey('device_model', deviceModel);

    final deviceBrand =
        deviceData['brand'] ?? deviceData['hostName'] ?? 'unknown';
    await telemetryService.setCustomKey('device_brand', deviceBrand);
  } catch (e, st) {
    final log = Logger('Main');
    log.warning('Failed to set system info custom keys', e, st);
  }
}

const _defaultSimulatedDevices = <SimulatedDevicesTypes>{
  SimulatedDevicesTypes.machine,
  SimulatedDevicesTypes.scale,
  SimulatedDevicesTypes.sensor,
  SimulatedDevicesTypes.bengle,
};

Set<SimulatedDevicesTypes> _parseSimulateFlag(String value) {
  if (value == '1') {
    return {..._defaultSimulatedDevices};
  }
  return value
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .map((e) => SimulatedDevicesTypesFromString.fromString(e))
      .whereType<SimulatedDevicesTypes>()
      .toSet();
}

bool isStartupRelevantDiscoveryService(DeviceDiscoveryService service) {
  if (service is NoOpSerialService) return false;
  if (service is SerialServiceDesktop && !service.discoveryAvailable) {
    return false;
  }
  if (service is SimulatedDeviceService) {
    return service.enabledDevices.isNotEmpty;
  }
  if (service is PluginDeviceService) return service.hasRegistrations;
  return true;
}

Future<List<domain.ShotRecord>> pageShotsForExport(
  AppDatabase appDatabase,
  int limit, {
  DateTime? afterTimestamp,
  DateTime? afterCreatedAt,
  String? afterId,
}) async {
  final result = <domain.ShotRecord>[];
  DateTime? cursorTimestamp = afterTimestamp;
  String? cursorId = afterId;
  while (result.length < limit) {
    final rows = await appDatabase.shotDao.getShotsForExport(
      limit: limit - result.length,
      cursorTimestamp: cursorTimestamp,
      cursorId: cursorId,
    );
    if (rows.isEmpty) break;
    cursorTimestamp = rows.last.timestamp;
    cursorId = rows.last.id;
    result.addAll(ShotMapper.fromRows(rows));
  }
  return result;
}

Future<void> _printStoragePaths() async {
  stdout.writeln('support: ${await AppDirectories.support}');
  stdout.writeln('hive: ${await AppDirectories.hive}');
  stdout.writeln('drift: ${await AppDirectories.driftFile}');
  stdout.writeln('logs: ${await AppDirectories.logs}');
  stdout.writeln('plugins: ${await AppDirectories.plugins}');
  stdout.writeln('webUi: ${await AppDirectories.webUi}');
  stdout.writeln('temp: ${await AppDirectories.temp}');
  await stdout.flush();
  exit(0);
}

Future<NewOwnerRecoveryStartup> _openNewOwnerRecoveryStartup() async =>
    NewOwnerRecoveryStartup.open(
      recoveryDirectory: await AppDirectories.newOwnerRecovery,
    );

Future<void> _runNativeDependencyCheckAndExit({
  required CliArgs cliArgs,
  required Map<String, String> environment,
}) async {
  if (!Platform.isMacOS) {
    stdout.writeln(
      '$nativeDependencyCheckFailedPrefix: --check-native-dependencies is '
      'supported on macOS only',
    );
    await stdout.flush();
    exit(nativeDependencyCheckFailureExitCode);
  }
  final exitCode = await runNativeDependencyCheck(
    environment: environment,
    openRecoveryStartup: _openNewOwnerRecoveryStartup,
  );
  if (exitCode == 0 && cliArgs.printStoragePaths) {
    await _printStoragePaths();
  }
  await stdout.flush();
  exit(exitCode);
}

ActiveSkinConsent? _activeSkinConsent(String path, WebUIStorage storage) {
  final value = path.trim();
  if (value.isEmpty) return null;
  final normalizedPath = p.normalize(value);
  final skin = storage.installedSkins.firstWhereOrNull(
    (candidate) => p.equals(p.normalize(candidate.path), normalizedPath),
  );
  return ActiveSkinConsent(
    id: skin?.id,
    name: skin?.name ?? 'Custom skin',
    path: value,
  );
}

class ShotPublicationGrantLifecycleBinding {
  ShotPublicationGrantLifecycleBinding._(
    this._grants,
    this._webUIStorage,
    this._log,
  );

  final ShotPublicationGrantStore _grants;
  final WebUIStorage? _webUIStorage;
  final Logger _log;
  Future<void> _pending = Future<void>.value();
  StreamSubscription<void>? _subscription;

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
  }

  Future<void> settle() async {
    var current = _pending;
    while (true) {
      await current;
      if (identical(current, _pending)) return;
      current = _pending;
    }
  }

  void _enqueue(Future<void> Function() action) {
    _pending = _pending
        .then<void>((_) => action())
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {
            _log.warning(
              'Handling a publication grant lifecycle event failed',
              error,
              stackTrace,
            );
          },
        );
  }

  void _onAccountBindingChanged() {
    final clearing = _grants.clear();
    _enqueue(() async {
      final ShotPublicationGrantClearResult result;
      try {
        result = await clearing;
      } on Object catch (error, stackTrace) {
        _log.warning('Clearing publication grants failed', error, stackTrace);
        return;
      }
      await _handleClearResult(result);
    });
  }

  Future<void> _handleClearResult(
    ShotPublicationGrantClearResult result,
  ) async {
    if (result.confirmed) return;
    final storage = _webUIStorage;
    if (storage == null || result.affected.isEmpty) {
      _log.warning(
        result.affectedUnknown
            ? 'Publication grants could not be cleared durably and the stored '
                  'grant record could not be read; no publication installation '
                  'identity was revoked and a persisted grant may return after '
                  'restart'
            : 'Publication grants could not be cleared durably after an '
                  'account change; they stay disabled in this process but may '
                  'return after restart',
      );
      return;
    }
    var allRevoked = true;
    for (final grant in result.affected) {
      var revoked = false;
      try {
        revoked = await storage.revokePublicationInstallationIdentity(
          skinKey: grant.skinKey,
          installationId: grant.installationId,
        );
      } on Object catch (error, stackTrace) {
        _log.warning(
          'Revoking the publication installation identity for '
          '${grant.skinKey} failed',
          error,
          stackTrace,
        );
      }
      if (!revoked) allRevoked = false;
    }
    if (result.affectedUnknown) {
      _log.warning(
        'Publication grants could not be cleared durably and the stored grant '
        'record could not be read completely; a persisted grant may return '
        'after restart on a skin whose installation identity was not revoked',
      );
    } else if (allRevoked) {
      _log.info(
        'Publication grants could not be cleared durably after an account '
        'change; revoked the publication installation identities of the '
        'granted skins',
      );
    } else {
      _log.warning(
        'Publication grants could not be cleared durably after an account '
        'change and not every publication installation identity could be '
        'revoked; a persisted grant may return after restart',
      );
    }
  }

  Future<void> _reconcile() async {
    final storage = _webUIStorage;
    if (storage == null) return;
    final installations = storage.publicationInstallations;
    if (installations.isEmpty) return;
    try {
      await _grants.reconcileInstallations(installations);
    } on Object catch (error, stackTrace) {
      _log.warning('Reconciling publication grants failed', error, stackTrace);
    }
  }
}

ShotPublicationGrantLifecycleBinding bindShotPublicationGrantLifecycle(
  ShotPublicationGrantStore grants,
  Stream<void> accountBindingChanges, {
  WebUIStorage? webUIStorage,
}) {
  final binding = ShotPublicationGrantLifecycleBinding._(
    grants,
    webUIStorage,
    Logger('ShotPublicationGrantLifecycle'),
  );
  binding._subscription = accountBindingChanges.listen(
    (_) => binding._onAccountBindingChanged(),
  );
  if (webUIStorage != null) {
    webUIStorage.publicationInstallationsChanged = () =>
        binding._enqueue(binding._reconcile);
    binding._enqueue(binding._reconcile);
  }
  return binding;
}

ShotPublicationHostView? Function() _shotPublicationHostViewResolver(
  WebUIService webUIService,
  WebUIStorage webUIStorage,
) => () {
  if (!webUIService.isServing) return null;
  final servedPath = webUIService.observeServingSelection().servedPath;
  if (servedPath == null) return null;
  final skin = _activeSkinConsent(servedPath, webUIStorage);
  if (skin == null) return null;
  return ShotPublicationHostView(
    skinKey: skin.key,
    skinLabel: skin.name,
    installationId: webUIStorage.publicationInstallationIdForPath(servedPath),
    port: webUIService.port,
    servingGeneration: webUIService.servingGeneration,
  );
};

const skinPortAssignmentsPreferenceKey = 'webUISkinPorts';

Map<String, int> decodeSkinPortAssignments(String? raw) {
  if (raw == null || raw.isEmpty) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is int)
          entry.key as String: entry.value as int,
    };
  } catch (_) {
    return {};
  }
}

Future<Map<String, int>> loadPersistedSkinPortAssignments() async {
  final raw = await SharedPreferencesAsync().getString(
    skinPortAssignmentsPreferenceKey,
  );
  return decodeSkinPortAssignments(raw);
}

Future<void> persistSkinPortAssignments(Map<String, int> assignments) async {
  await SharedPreferencesAsync().setString(
    skinPortAssignmentsPreferenceKey,
    jsonEncode(assignments),
  );
}

Future<void> prepareOnboardingStartup(
  SettingsController settings, {
  required bool forceOnboarding,
  required bool bypassOnboarding,
}) async {
  if (!settings.shotUploadStepSeen &&
      await persistedShotUploadAutoUploadEnabled()) {
    await settings.setShotUploadStepSeen(true);
  }
  await _applyOnboardingReplayRequest(settings);
  if (bypassOnboarding && !forceOnboarding) {
    await settings.setShotUploadStepSeen(true);
  }
  if (forceOnboarding) {
    await settings.setShotUploadStepSeen(false);
  }
}

Future<void> _applyOnboardingReplayRequest(SettingsController settings) async {
  try {
    if (await settings.consumeOnboardingReplayRequest()) {
      Logger('Main')
          .info('Reset onboarding from Advanced applied for this cold launch');
    }
  } catch (e, st) {
    Logger('Main').warning(
      'Reset onboarding not applied; the request stays armed for the next '
      'launch',
      e,
      st,
    );
  }
}

Future<void> loadSettingsBeforeWebServer({
  required SettingsController settingsController,
  required SimulatedDeviceService simulatedDevicesService,
  required Future<void> Function() startWebServer,
}) async {
  settingsController.addListener(() {
    const simEnv = String.fromEnvironment("simulate");
    final dartDefineDevices = simEnv.isNotEmpty
        ? _parseSimulateFlag(simEnv)
        : <SimulatedDevicesTypes>{};
    simulatedDevicesService.enabledDevices = {
      ...dartDefineDevices,
      ...settingsController.simulatedDevices,
    };
    simulatedDevicesService.mockDe1GhcPresent =
        settingsController.mockDe1GhcPresent;
  });
  await settingsController.loadSettings();
  await startWebServer();
}

class _NativePluginAdmissionFailureApp extends StatelessWidget {
  const _NativePluginAdmissionFailureApp({
    required this.detail,
    required this.logFilePath,
  });

  final String detail;
  final String logFilePath;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return StartupFailureShell(
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Text(
                      context.l10n.decaidCouldNotStartItsServices,
                      style: theme.textTheme.headlineSmall,
                    ),
                    Text(
                      context.l10n.theNativePluginsThisAppRunsOn,
                      style: theme.textTheme.bodyMedium,
                    ),
                    SelectableText(detail),
                    Text(
                      context.l10n.logFile(logFilePath),
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) await initializeWindowsPreferences();
  final environment = Platform.environment;
  final cliArgs = parseCliArgs(args, environment: environment);
  if (cliArgs.checkNativeDependencies) {
    await _runNativeDependencyCheckAndExit(
      cliArgs: cliArgs,
      environment: environment,
    );
  }
  if (cliArgs.printStoragePaths) {
    await _printStoragePaths();
  }
  SemanticsBinding.instance.ensureSemantics();
  SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: [SystemUiOverlay.top],
  );
  Logger.root.level = Level.FINE;
  Logger.root.clearListeners();
  PrintAppender(formatter: ColorFormatter()).attachToLogger(Logger.root);

  final log = Logger("Main");

  late String logDir;
  late WebViewLogService webViewLogService;

  await runNewOwnerRecoveryStartup(
    open: _openNewOwnerRecoveryStartup,
    openNormalDiagnostics: () async {
      logDir = await AppDirectories.logs;
      await Directory(logDir).create(recursive: true);
      RotatingFileAppender(baseFilePath: '$logDir/log.txt')
          .attachToLogger(Logger.root);
      webViewLogService = WebViewLogService(logDirectoryPath: logDir);
      await webViewLogService.initialize();
      Logger.root.info("==== Decent starting ====");
      BootTiming.start();
      Logger.root.info(
        "build: ${BuildInfo.commitShort}, branch: ${BuildInfo.branch}",
      );
      Logger.root.info(
        "version: ${BuildInfo.version}, platform: ${Platform.operatingSystem}",
      );
    },
    startNormalServices: () => startDecaidNormalServices(
      log: log,
      logDir: logDir,
      cliArgs: cliArgs,
      webViewLogService: webViewLogService,
    ),
    writeRecoveryDiagnostics: (message) async {
      final logDirectory = await AppDirectories.logs;
      return writeNewOwnerRecoveryDiagnostics(
        logDirectory: logDirectory,
        message: message,
      );
    },
    presentRecovery: (admission, logFilePath) {
      Logger.root.warning(
        'new-owner recovery state "${admission.kind.name}" blocks normal '
        'startup: ${admission.detail}',
      );
      runApp(
        NewOwnerRecoveryApp(admission: admission, logFilePath: logFilePath),
      );
    },
    presentFailure: (error, stackTrace, logFilePath) {
      log.severe('Decaid could not start', error, stackTrace);
      runApp(
        NewOwnerRecoveryStartupErrorApp(
          detail: '$error',
          logFilePath: logFilePath,
        ),
      );
    },
  );
}

/// Build-time gate of the production OAuth account session.
///
/// There is deliberately no dart-define, environment variable or runtime
/// override that can flip it.
const bool decentOAuthActivationEnabled = true;

const String decentCanonicalBaseUrl = 'https://decentespresso.com';

const String _decentBaseUrlOverride = String.fromEnvironment(
  'DECENT_BASE_URL',
  defaultValue: decentCanonicalBaseUrl,
);

const Duration decentOAuthReachabilityTimeout = Duration(seconds: 5);

final Uri decentOAuthLoopbackRedirect = Uri.parse(
  'http://127.0.0.1:8721/callback',
);

/// Account origin used by the account and proxy transports.
///
/// Only a debug build may redirect it at a fixture host through
/// `--dart-define=DECENT_BASE_URL`; release and profile builds stay on the
/// canonical origin so the proxy accepts the value.
String get decentAccountBaseUrl =>
    kDebugMode ? _decentBaseUrlOverride : decentCanonicalBaseUrl;

typedef DecentOAuthComposition = ({
  DecentOAuthClient client,
  DecentOAuthSessionProvider session,
});

/// Builds the interactive OAuth client and shared session provider.
///
/// Returns null, without touching a platform browser, keychain or keystore,
/// for the development identity and while [decentOAuthActivationEnabled] is
/// false.
///
/// [quarantineStore] is the exact legacy credential store that bootstrap
/// created, so the token-free session quarantine lives in storage independent
/// of the OAuth session store without being instantiated a second time.
Future<DecentOAuthComposition?> composeDecentOAuthSession({
  required bool developmentIdentity,
  CredentialStore? quarantineStore,
}) async {
  if (developmentIdentity) return null;
  if (!decentOAuthActivationEnabled) return null;
  final store = await createOAuthCredentialStore(
    developmentIdentity: developmentIdentity,
  );
  final mobile = Platform.isAndroid || Platform.isIOS;
  final redirectUri = mobile
      ? kDecentOAuthMobileRedirect
      : decentOAuthLoopbackRedirect;
  final OAuthBrowserAdapter browserAdapter = mobile
      ? MobileOAuthBrowserAdapter(redirectUri: redirectUri)
      : LoopbackOAuthBrowserAdapter(redirectUri: redirectUri);
  final client = DecentOAuthClient(
    httpClient: IOClient(
      HttpClient()..connectionTimeout = const Duration(seconds: 30),
    ),
    browserAdapter: browserAdapter,
    redirectUri: redirectUri,
  );
  final session = DecentOAuthSessionProvider(
    client: client,
    credentialStore: store,
    quarantine: quarantineStore,
    originReachable: isDecentOAuthOriginReachable,
  );
  await session.load();
  return (client: client, session: session);
}

/// Auth-free, bounded reachability probe of the approved account origin.
Future<bool> isDecentOAuthOriginReachable() async {
  final client = HttpClient()
    ..connectionTimeout = decentOAuthReachabilityTimeout;
  try {
    final request = await client
        .headUrl(Uri.parse(decentCanonicalBaseUrl))
        .timeout(decentOAuthReachabilityTimeout);
    final response = await request.close().timeout(
      decentOAuthReachabilityTimeout,
    );
    await response.drain<void>().timeout(decentOAuthReachabilityTimeout);
    return response.statusCode < 500;
  } on Exception {
    return false;
  } finally {
    client.close(force: true);
  }
}

Future<void> startDecaidNormalServices({
  required Logger log,
  required String logDir,
  required CliArgs cliArgs,
  required WebViewLogService webViewLogService,
}) async {
  try {
    await admitNativePlugins();
  } catch (error, stackTrace) {
    log.severe(
      'Plugin registration failed, so normal services stay blocked',
      error,
      stackTrace,
    );
    runApp(
      _NativePluginAdmissionFailureApp(
        detail: '$error',
        logFilePath: '$logDir/log.txt',
      ),
    );
    return;
  }

  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await WindowManager.instance.ensureInitialized();
    if (!Platform.isLinux) {
      WindowManager.instance.setMinimumSize(defaultDesktopWindowSize);
      await WindowManager.instance.setAspectRatio(defaultDesktopAspectRatio);
      await WindowManager.instance.setSize(defaultDesktopWindowSize);
    }
    final startupSimulatedWebViewDevice =
        await SharedPreferencesSettingsService().enableSimulatedWebViews()
        ? await loadPersistedSimulatedWebViewDevice()
        : null;
    if (startupSimulatedWebViewDevice != null) {
      await setSimulatedWebViewDevice(
        startupSimulatedWebViewDevice,
        persist: false,
      );
    }
  }

  unawaited(MulticastLockService().acquire());

  final isDebugOrSimulate =
      kDebugMode || const String.fromEnvironment("simulate").isNotEmpty;
  if (!Platform.isLinux && !Platform.isWindows && !isDebugOrSimulate) {
    try {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    } catch (e, st) {
      log.warning('Firebase initialization failed', e, st);
    }
  }
  BootTiming.mark('firebase_done');

  final logBuffer = LogBuffer();
  final errorReportThrottle = ErrorReportThrottle();
  final telemetryService = TelemetryService.create(logBuffer: logBuffer);
  BootTiming.telemetry = telemetryService;

  try {
    await telemetryService.initialize();
  } catch (e, st) {
    log.warning('Telemetry initialization failed', e, st);
  }

  await _setSystemInfoKeys(telemetryService);

  Logger.root.onRecord.listen((record) {
    forwardLogRecordToTelemetry(
      record,
      logBuffer: logBuffer,
      throttle: errorReportThrottle,
      telemetry: telemetryService,
    );
  });

  final List<DeviceDiscoveryService> services = [];
  final pluginDeviceService = PluginDeviceService();
  late final PluginLoaderService pluginService;
  services.add(pluginDeviceService);

  final bleDiscoveryService = UniversalBleDiscoveryService(
    pluginBleService: () => pluginService.pluginManager.bleService,
    appLifecycleState: () => WidgetsBinding.instance.lifecycleState,
  );
  if (!cliArgs.serial) {
    services.add(bleDiscoveryService);
  } else {
    log.info('--serial: BLE service not added to scan list');
  }

  Hive.init(await AppDirectories.hive);
  ensureFlutterTypeAdaptersRegistered();

  services.add(createSerialService());

  final wifiScaleDiscoveryService = WifiScaleDiscoveryService();
  services.add(wifiScaleDiscoveryService);

  final simulatedDevicesService = SimulatedDeviceService();
  services.add(simulatedDevicesService);
  const simulateEnv = String.fromEnvironment("simulate");
  if (simulateEnv.isNotEmpty) {
    final dartDefineDevices = _parseSimulateFlag(simulateEnv);
    simulatedDevicesService.enabledDevices = dartDefineDevices;
    log.info("enabling simulated devices from dart-define: $dartDefineDevices");
  }
  final appDatabase = AppDatabase.defaults();
  final databaseStartupError = await appDatabase.openForStartup(log);
  if (databaseStartupError != null) {
    runApp(
      DatabaseFailureApp(
        logFilePath: '$logDir/log.txt',
        detail: databaseStartupError.runtimeType.toString(),
        onSavePackage: (resolveShareOrigin) =>
            saveSupportPackage(sharePositionOrigin: resolveShareOrigin),
        onResetDatabase: () async =>
            (await DatabaseReset.fromAppDirectories()).run(),
      ),
    );
    return;
  }

  final beanStorage = DriftBeanStorageService(appDatabase);
  final grinderStorage = DriftGrinderStorageService(appDatabase);

  final persistenceController = PersistenceController(
    storageService: DriftStorageService(appDatabase),
    grinderStorageService: grinderStorage,
  );
  final profileStorage = DriftProfileStorageService(appDatabase);

  final WorkflowController workflowController = WorkflowController();
  try {
    Workflow? workflow = await persistenceController.loadWorkflow();
    if (workflow != null) {
      workflowController.setWorkflow(workflow);
    }
  } catch (e) {
    log.warning("loading default workflow failed", e);
  }

  final settingsController = SettingsController(
    SharedPreferencesSettingsService(),
  );
  settingsController.onboardingProgressStore =
      SharedPreferencesOnboardingProgressStore();
  settingsController.telemetryService = telemetryService;

  final profileController = ProfileController(storage: profileStorage);
  await profileController.initialize();

  final deviceController = DeviceController(
    services,
    startupRelevance: isStartupRelevantDiscoveryService,
  );
  deviceController.telemetryService = telemetryService;
  final machineSettings = SharedPreferencesMachineSettingsStore();
  final deviceOperationAdmission = DeviceOperationAdmission();
  final de1Controller = De1Controller(
    controller: deviceController,
    machineSettings: machineSettings,
    admission: deviceOperationAdmission,
  )..defaultWorkflow = workflowController.currentWorkflow;
  final scaleController = ScaleController(admission: deviceOperationAdmission);
  final grinderController = GrinderController(
    admission: deviceOperationAdmission,
  );
  final auxiliaryScaleRegistry = AuxiliaryScaleRegistry(
    admission: deviceOperationAdmission,
  );
  final sensorController = SensorController(controller: deviceController);

  final rememberedDevicesController = RememberedDevicesController(
    machineConnections: de1Controller.de1.map(rememberedFromMachine),
    scaleConnections: scaleController.connectionState.map(
      (state) =>
          rememberedFromScaleState(state, scaleController.connectedScale),
    ),
    settings: SharedPreferencesSettingsService(),
  );
  await rememberedDevicesController.initialize();

  final connectionManager = ConnectionManager(
    deviceScanner: deviceController,
    de1Controller: de1Controller,
    scaleController: scaleController,
    grinderController: grinderController,
    auxiliaryScaleRegistry: auxiliaryScaleRegistry,
    admission: deviceOperationAdmission,
    settingsController: settingsController,
    rememberedDevices: rememberedDevicesController,
  );

  final scanStateGuardian = ScanStateGuardian(
    bleService: cliArgs.serial ? null : bleDiscoveryService,
  );

  final presenceController = PresenceController(
    de1Controller: de1Controller,
    settingsController: settingsController,
  );
  presenceController.initialize();

  workflowController.addListener(() {
    persistenceController.saveWorkflow(workflowController.currentWorkflow);
    de1Controller.defaultWorkflow = workflowController.currentWorkflow;
  });
  bindImportedWorkflowSync(workflowController, de1Controller);
  // ignore: unused_local_variable
  final workflowDeviceSync = WorkflowDeviceSync(
    workflowController: workflowController,
    de1Controller: de1Controller,
    onUploadError: connectionManager.reportError,
    onUploadErrorCleared: () => connectionManager.clearErrorOfKind(
      ConnectionErrorKind.profileUploadFailed,
    ),
  );
  // ignore: unused_local_variable
  final bengleSawBridge = BengleSawBridge(
    workflowController: workflowController,
    de1Controller: de1Controller,
  );

  // ignore: unused_local_variable
  final bengleSteamStopBridge = BengleSteamStopBridge(
    workflowController: workflowController,
    de1Controller: de1Controller,
  );

  // ignore: unused_local_variable
  final bengleProbeBridge = BengleProbeBridge(
    de1Controller: de1Controller,
    sensorController: sensorController,
  );

  // ignore: unused_local_variable
  final steamSequencer = SteamSequencer(
    de1Controller: de1Controller,
    sensorController: sensorController,
    workflowController: workflowController,
    persistenceController: persistenceController,
  );

  // ignore: unused_local_variable
  final hotWaterSequencer = HotWaterSequencer(
    de1Controller: de1Controller,
    scaleController: scaleController,
    settingsController: settingsController,
  );
  final WebUIService webUIService = WebUIService(
    loadSkinPortAssignments: loadPersistedSkinPortAssignments,
    saveSkinPortAssignments: persistSkinPortAssignments,
  );
  final githubCredentials = GithubCredentialProvider();
  if (!cliArgs.noAccount) {
    try {
      await githubCredentials.load();
    } on GithubCredentialException {
      log.warning(
        'GitHub credential storage unavailable; requests will retry secure storage later',
      );
    }
  }
  final githubRateLimit = GithubRateLimit();
  final WebUIStorage webUIStorage = WebUIStorage(
    settingsController,
    rateLimit: githubRateLimit,
    credentials: githubCredentials,
  );
  webUIService.legacySkinPathsProvider = webUIStorage.legacySkinPaths;
  webUIService.publicSkinIdProvider = (path) =>
      _activeSkinConsent(path, webUIStorage)?.id;
  webUIService.allowedHostNamesProvider = () =>
      settingsController.allowedHostNames;

  DecentAccountService? decentAccountService;
  DecentProxyService? decentProxyService;
  AppLogUploadService? appLogUploadService;
  AccountTokensController? accountTokensController;
  CredentialStore? credentialStore;
  AccountConsentGate? consentGate;
  AccountConsentStore? accountConsentStore;
  final proxyTokenService = ProxyTokenService();
  ShotPublicationGrantStore? shotPublicationGrants;
  ShotPublicationService? shotPublicationService;
  final extensionsToken = cliArgs.extensionsToken;
  if (extensionsToken != null &&
      !proxyTokenService.registerProcessToken(
        extensionsToken,
        ProxyCaller(
          id: 'cli',
          scopes: const {ProxyTokenService.scopeExtensionsManage},
          label: cliArgs.extensionsTokenSource,
        ),
      )) {
    log.severe(
      '${cliArgs.extensionsTokenSource} ignored: it must be at least '
      '${ProxyTokenService.minimumProcessTokenLength} characters with no '
      'spaces or commas',
    );
  }
  if (cliArgs.noAccount) {
    log.info('--no-account: skipping credential store and account service');
    decentAccountService = null;
    decentProxyService = null;
  } else {
    final useDevelopmentIdentity =
        cliArgs.dummyAccount && developmentIdentityEnabled;
    if (cliArgs.dummyAccount && !developmentIdentityEnabled) {
      log.warning(
        '--dummy-account is disabled; use a debug build with '
        '--dart-define=DECAID_ENABLE_DUMMY_ACCOUNT=true',
      );
    }
    credentialStore = await createCredentialStore(
      developmentIdentity: useDevelopmentIdentity,
    );
    if (useDevelopmentIdentity) {
      log.info('--dummy-account: using an isolated in-memory identity');
      await credentialStore.write(key: 'email', value: 'demo@example.com');
      await credentialStore.write(key: 'password', value: 'demo-password');
    }
    final consentPrompter = AccountConsentPrompter(
      navigatorKey: NavigationService.navigatorKey,
    );
    final consentStore = AccountConsentStore(credentialStore: credentialStore);
    accountConsentStore = consentStore;
    final gate = AccountConsentGate(
      store: consentStore,
      prompt: consentPrompter.prompt,
      trustedConsentKeys: cliArgs.trustedConsentKeys,
      trustAllConsent: cliArgs.trustAllConsent,
    );
    consentGate = gate;
    final grants = ShotPublicationGrantStore(credentialStore: credentialStore);
    shotPublicationGrants = grants;
    final accountHttpClient = useDevelopmentIdentity
        ? DevelopmentIdentityHttpClient()
        : IOClient(
            HttpClient()..connectionTimeout = const Duration(seconds: 30),
          );
    final proxyHttpClient = useDevelopmentIdentity
        ? DevelopmentIdentityHttpClient()
        : http.Client();
    final decentBaseUrl = decentAccountBaseUrl;
    final decentOAuth = await composeDecentOAuthSession(
      developmentIdentity: useDevelopmentIdentity,
      quarantineStore: credentialStore,
    );
    decentAccountService = DecentAccountService(
      httpClient: accountHttpClient,
      credentialStore: credentialStore,
      baseUrl: decentBaseUrl,
      oauthClient: decentOAuth?.client,
      oauthSessionProvider: decentOAuth?.session,
    );
    decentProxyService = DecentProxyService(
      httpClient: proxyHttpClient,
      accountService: decentAccountService,
      requireConsent: gate.requireConsent,
      baseUrl: decentBaseUrl,
    );
    final accountService = decentAccountService;
    final authorizer = ShotPublicationAuthorizer(
      grants: grants,
      prompt: ShotPublicationPrompter(
        navigatorKey: NavigationService.navigatorKey,
      ).prompt,
      currentAccountId: accountService.currentAccountId,
      accountGeneration: () => accountService.authenticationGeneration,
      resolveToken: proxyTokenService.validate,
      activeHostView: _shotPublicationHostViewResolver(
        webUIService,
        webUIStorage,
      ),
    );
    shotPublicationService = ShotPublicationService(
      authorizer: authorizer,
      proxy: decentProxyService,
      beforeHostAuthorization:
          webUIStorage.ensurePublicationInstallationIdentities,
    );
    bindShotPublicationGrantLifecycle(
      grants,
      accountService.accountBindingChanges,
      webUIStorage: webUIStorage,
    );
    accountTokensController = AccountTokensController(
      tokenService: proxyTokenService,
      store: ProxyTokenStore(credentialStore: credentialStore),
      callerLabelRegistrar: gate.registerCallerLabel,
    );
    await accountTokensController.initialize();
    await decentAccountService.initialize();

    appLogUploadService = AppLogUploadService(
      accountService: decentAccountService,
      consentStore: consentStore,
      preferences: await SharedPreferences.getInstance(),
      logFilePath: '$logDir/log.txt',
      machineIdentity: () {
        final machine = de1Controller.connectedDe1OrNull;
        if (machine == null || machine is SimulatedDevice) return null;
        try {
          final info = machine.machineInfo;
          return AppLogMachineIdentity(
            serialNumber: info.serialNumber,
            firmwareVersion: info.version,
          );
        } catch (_) {
          return null;
        }
      },
    );
    await appLogUploadService.initialize();
  }
  webUIService.skinProxyTokenProvider = (path) {
    final skin = _activeSkinConsent(path, webUIStorage);
    final gate = consentGate;
    if (skin == null || gate == null) return null;
    gate.registerCallerLabel(skin.key, skin.name);
    return proxyTokenService.rotateSkinToken(
      ProxyCaller(
        id: skin.key,
        scopes: const {ProxyTokenService.scopeAccountProxy},
        label: skin.name,
      ),
    );
  };
  webUIService.skinProxyTokenRevoker = proxyTokenService.revokeSkinToken;

  final sharedPreferences = await SharedPreferences.getInstance();
  final notificationCenter = NotificationCenter(preferences: sharedPreferences);
  final pluginStorageStore = HiveStoreService(defaultNamespace: "plugins");
  await pluginStorageStore.initialize();
  late PluginLoaderService configuredPluginService;
  Future<T> serializePublication<T>(
    Set<String> namespaces,
    Future<T> Function() action,
  ) => configuredPluginService.pluginManager.storageCoordinator
      .serializePublication(namespaces, action);
  final ownershipRegistry = PluginStorageOwnershipRegistry(
    namespaceIdentity: pluginStorageStore.namespaceIdentity,
    preferences: sharedPreferences,
    serializePublication: serializePublication,
  );
  pluginService = configuredPluginService = PluginLoaderService(
    notifications: notificationCenter,
    kvStore: pluginStorageStore,
    ownershipRegistry: ownershipRegistry,
    decentProxyService: decentProxyService,
    credentialStore: credentialStore,
    accountConsentStore: accountConsentStore,
    deviceService: pluginDeviceService,
    admission: deviceOperationAdmission,
    decentAccountChanges: decentAccountService?.identityAuthorityChanges,
  );
  assertProductionDeviceOperationWiring(
    admission: deviceOperationAdmission,
    de1Controller: de1Controller,
    scaleController: scaleController,
    grinderController: grinderController,
    auxiliaryScaleRegistry: auxiliaryScaleRegistry,
    connectionManager: connectionManager,
    pluginLoaderService: pluginService,
  );
  await pluginService.initializeOwnership();
  await pluginService.pluginManager.attachDe1Controller(de1Controller);
  pluginService.pluginManager.attachWorkflowController(workflowController);
  persistenceController.onShotStored = (shotId) =>
      pluginService.pluginManager.broadcastEvent('shotStored', {'id': shotId});
  persistenceController.onShotsImported = (shotIds) => pluginService
      .pluginManager
      .broadcastEvent('shotsImported', {'source': 'de1app', 'ids': shotIds});
  persistenceController.onShotUpdated = (record, patch) =>
      pluginService.pluginManager.broadcastEvent('shotUpdated', {
        'id': record.id,
        'shot': record.toJsonWithoutMeasurements(),
        'patch': patch,
      });

  BatteryController? batteryController;
  if (Platform.isAndroid || Platform.isIOS) {
    batteryController = BatteryController(
      de1Controller: de1Controller,
      settingsController: settingsController,
    );
  }

  final displayController = DisplayController(
    de1Controller: de1Controller,
    settingsController: settingsController,
    batteryStateStream: batteryController?.chargingState,
  );
  displayController.initialize();

  final pluginSourceService = PluginSourceService(
    pluginService,
    rateLimit: githubRateLimit,
    credentials: githubCredentials,
  );
  final updateCheckService = UpdateCheckService(
    settingsService: SharedPreferencesSettingsService(),
    webUIStorage: webUIStorage,
    pluginSourceService: pluginSourceService,
    rateLimit: githubRateLimit,
    credentials: githubCredentials,
  );

  FirmwareReleaseDiscoveryService? firmwareReleaseDiscovery;
  try {
    final support = await AppDirectories.support;
    firmwareReleaseDiscovery = FirmwareReleaseDiscoveryService(
      client: http.Client(),
      stateDirectory: Directory(
        p.join(support, firmwareReleaseDiscoveryDirectoryName),
      ),
      automaticChecksEnabled:
          SharedPreferencesSettingsService().automaticUpdateCheck,
    );
  } catch (error, stackTrace) {
    log.warning(
      'Firmware release discovery unavailable; metadata checks report '
      'discovery_unconfigured',
      error,
      stackTrace,
    );
  }

  final firmwareInstallClient = http.Client();
  BengleFirmwareInstaller? firmwareInstaller;
  try {
    final releases = BengleFirmwareRelease(client: firmwareInstallClient);
    firmwareInstaller = BengleFirmwareInstaller(
      controller: de1Controller,
      store: FirmwareActivationStore(supportRoot: await AppDirectories.support),
      checkRelease: releases.check,
      packageAcquirer: releases,
    );
  } catch (error, stackTrace) {
    log.warning(
      'Published firmware installation unavailable',
      error,
      stackTrace,
    );
  }

  final macosUpdater = Platform.isMacOS && !BuildInfo.appStore
      ? MacOSUpdater()
      : null;

  ApiListener? apiListener;
  try {
    await loadSettingsBeforeWebServer(
      settingsController: settingsController,
      simulatedDevicesService: simulatedDevicesService,
      startWebServer: () async {
        try {
          apiListener = await startWebServer(
            deviceController,
            de1Controller,
            scaleController,
            settingsController,
            sensorController,
            workflowController,
            persistenceController,
            pluginService,
            webUIService,
            webUIStorage,
            profileController,
            '$logDir/log.txt',
            webViewLogService,
            batteryController,
            presenceController,
            displayController,
            pluginSourceService: pluginSourceService,
            beanStorage: beanStorage,
            grinderStorage: grinderStorage,
            connectionManager: connectionManager,
            backupSources: BackupDataSources(
              pageShots: (limit, {afterTimestamp, afterCreatedAt, afterId}) =>
                  pageShotsForExport(
                    appDatabase,
                    limit,
                    afterTimestamp: afterTimestamp,
                    afterCreatedAt: afterCreatedAt,
                    afterId: afterId,
                  ),
              pageSteams:
                  (limit, {afterTimestamp, afterCreatedAt, afterId}) async {
                    final rows = await appDatabase.steamDao.getSteamsForExport(
                      limit: limit,
                      cursorTimestamp: afterTimestamp,
                      cursorId: afterId,
                    );
                    return rows.map(SteamMapper.fromRow).toList();
                  },
              pageBeans:
                  (limit, {afterTimestamp, afterCreatedAt, afterId}) async {
                    final rows = await appDatabase.beanDao.getBeansForExport(
                      limit: limit,
                      cursorCreatedAt: afterCreatedAt,
                      cursorId: afterId,
                    );
                    return rows.map(BeanMapper.fromRow).toList();
                  },
              pageGrinders:
                  (limit, {afterTimestamp, afterCreatedAt, afterId}) async {
                    final rows = await appDatabase.grinderDao
                        .getGrindersForExport(
                          limit: limit,
                          cursorCreatedAt: afterCreatedAt,
                          cursorId: afterId,
                        );
                    return rows.map(GrinderMapper.fromRow).toList();
                  },
            ),
            wifiScaleDiscoveryService: wifiScaleDiscoveryService,
            rememberedDevicesController: rememberedDevicesController,
            decentAccountService: decentAccountService,
            decentProxyService: decentProxyService,
            proxyTokenService: proxyTokenService,
            shotPublicationService: shotPublicationService,
            updateCheckService: updateCheckService,
            firmwareReleaseDiscovery: firmwareReleaseDiscovery,
            credentials: githubCredentials,
          );
        } on WebServerPortInUse {
          rethrow;
        } catch (e, st) {
          log.severe('failed to start web server', e, st);
        }
      },
    );
  } on WebServerPortInUse catch (e) {
    await firmwareReleaseDiscovery?.dispose();
    log.severe(
      'port ${e.port} already in use; refusing to boot without the API',
    );
    runApp(WebServerPortConflictApp(port: e.port));
    return;
  }
  BootTiming.mark('webserver_up');
  final listenerRecoveryCoordinator = apiListener == null
      ? null
      : ListenerRecoveryCoordinator(
          apiListener: apiListener!,
          webUIService: webUIService,
        );
  await prepareOnboardingStartup(
    settingsController,
    forceOnboarding: cliArgs.forceOnboarding,
    bypassOnboarding: cliArgs.bypassOnboarding,
  );
  if (macosUpdater != null) {
    try {
      await macosUpdater.configure(
        automaticChecks: settingsController.automaticUpdateCheck,
        channel: settingsController.updateChannel,
      );
    } catch (e, st) {
      log.warning(
        'Sparkle configuration failed; continuing without macOS auto-update',
        e,
        st,
      );
    }
  }
  bleDiscoveryService.requestLargeMtuNonAndroid = () =>
      settingsController.isFeatureFlagEnabled(.largeBleMtuNonAndroid);

  if (cliArgs.bypassOnboarding && cliArgs.forceOnboarding) {
    log.warning(
      '--bypass-onboarding and --force-onboarding are mutually exclusive; '
      '--force-onboarding wins',
    );
  }
  if (cliArgs.bypassOnboarding && !cliArgs.forceOnboarding) {
    log.info('--bypass-onboarding: skipping onboarding screens');
    await settingsController.setOnboardingCompleted(true);
    await settingsController.setAccountStepSeen(true);
    await settingsController.setAndroidWarningDismissed(true);
  }
  if (cliArgs.forceOnboarding) {
    log.info('--force-onboarding: re-arming onboarding screens');
    await settingsController.setOnboardingCompleted(false);
    await settingsController.setAccountStepSeen(false);
    await settingsController.setAndroidWarningDismissed(false);
    await settingsController.clearOnboardingProgress();
  }
  if (cliArgs.skinId != null) {
    log.info('--skin: setting default skin to ${cliArgs.skinId}');
    await settingsController.setDefaultSkinId(cliArgs.skinId!);
  }
  if (cliArgs.skinPath != null) {
    log.info('--skin-path: overriding skin source to ${cliArgs.skinPath}');
    webUIService.skinOverride = SkinOverride.path(cliArgs.skinPath!);
  }

  const envMachineId = String.fromEnvironment("preferredMachineId");
  const envScaleId = String.fromEnvironment("preferredScaleId");
  if (envMachineId.isNotEmpty) {
    await settingsController.setPreferredMachineId(envMachineId);
    log.info("preferredMachineId overridden from dart-define: $envMachineId");
  }
  if (envScaleId.isNotEmpty) {
    await settingsController.setPreferredScaleId(envScaleId);
    log.info("preferredScaleId overridden from dart-define: $envScaleId");
  }

  Logger.root.level =
      Level.LEVELS.firstWhereOrNull(
        (e) => e.name == settingsController.logLevel,
      ) ??
      Level.FINE;

  updateCheckService.scheduleInitialize();
  firmwareReleaseDiscovery?.triggerAutomaticCheck();

  final warmupLogger = WarmupLogger(machines: de1Controller.de1);

  WidgetsBinding.instance.addObserver(
    AppLifecycleObserver(
      displayController: displayController,
      pluginLoaderService: pluginService,
      connectionManager: connectionManager,
      appLogUploadService: appLogUploadService,
      warmupLogger: warmupLogger,
      updateCheckService: updateCheckService,
      firmwareReleaseDiscovery: firmwareReleaseDiscovery,
      closeFirmwareInstallClient: firmwareInstallClient.close,
      settingsController: settingsController,
      listenerRecoveryCoordinator: listenerRecoveryCoordinator,
    ),
  );

  if (Platform.isAndroid) {
    ForegroundTaskService.init();
  }

  BootTiming.mark('runapp');
  runApp(
    WithForegroundTask(
      child: AppRoot(
        directConnect: cliArgs.direct,
        settingsController: settingsController,
        deviceController: deviceController,
        de1Controller: de1Controller,
        scaleController: scaleController,
        workflowController: workflowController,
        persistenceController: persistenceController,
        pluginLoaderService: pluginService,
        pluginSourceService: pluginSourceService,
        webUIService: webUIService,
        webUIStorage: webUIStorage,
        updateCheckService: updateCheckService,
        macosUpdater: macosUpdater,
        webViewLogService: webViewLogService,
        presenceController: presenceController,
        beanStorage: beanStorage,
        grinderStorage: grinderStorage,
        profileStorageService: profileStorage,
        connectionManager: connectionManager,
        scanStateGuardian: scanStateGuardian,
        decentAccountService: decentAccountService,
        accountTokensController: accountTokensController,
        appLogUploadService: appLogUploadService,
        batteryController: batteryController,
        displayController: displayController,
        accountConsentStore: accountConsentStore,
        shotPublicationGrants: shotPublicationGrants,
        shotPublicationHost: shotPublicationService,
        credentials: githubCredentials,
        firmwareInstallBinding: firmwareInstaller?.bind,
        firmwareReleaseCheck: firmwareReleaseDiscovery == null
            ? null
            : () => firmwareReleaseDiscovery!.check(
                family: firmwareAutomaticCheckFamily,
                channel: firmwareAutomaticCheckChannel,
              ),
        listenerRecoveryCoordinator: listenerRecoveryCoordinator,
      ),
    ),
  );
}

class AppLifecycleObserver with WidgetsBindingObserver {
  final _log = Logger("App Lifecycle");
  final DisplayController? displayController;
  final PluginLoaderService? pluginLoaderService;
  final ConnectionManager? connectionManager;
  final AppLogUploadService? appLogUploadService;
  final WarmupLogger? warmupLogger;
  final UpdateCheckService? updateCheckService;
  final FirmwareReleaseDiscoveryService? firmwareReleaseDiscovery;
  final void Function()? closeFirmwareInstallClient;
  final SettingsController? settingsController;
  final ListenerRecoveryCoordinator? listenerRecoveryCoordinator;

  late Timer _memTimer;
  Future<void>? _detachFuture;

  AppLifecycleObserver({
    this.displayController,
    this.pluginLoaderService,
    this.connectionManager,
    this.appLogUploadService,
    this.warmupLogger,
    this.updateCheckService,
    this.firmwareReleaseDiscovery,
    this.closeFirmwareInstallClient,
    this.settingsController,
    this.listenerRecoveryCoordinator,
  }) {
    _memTimer = Timer.periodic(Duration(minutes: 5), (t) {
      final rss = ProcessInfo.currentRss / (1024 * 1024);
      _log.info("[MEM] RSS=${rss.toStringAsFixed(1)}MB");
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(_detach());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _log.info("state: $state");
    }
    if (state == AppLifecycleState.resumed) {
      _log.info("state: resumed");

      updateCheckService?.onAppResumed();
      firmwareReleaseDiscovery?.triggerAutomaticCheck();
      final recoverListeners = listenerRecoveryCoordinator?.onResumed();
      if (recoverListeners != null) {
        unawaited(
          recoverListeners.catchError((error, stackTrace) {
            _log.warning(
              'Listener recovery failed after resume',
              error,
              stackTrace,
            );
            return false;
          }),
        );
      }
      unawaited(displayController?.onAppResumed() ?? Future<void>.value());
      final settings = settingsController;
      if (settings != null) {
        unawaited(settings.currentRequireExtensionManagementAuthorization());
      }
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _detach();
    return AppExitResponse.exit;
  }

  Future<void> _detach() {
    final existing = _detachFuture;
    if (existing != null) return existing;

    _memTimer.cancel();
    final detaching = _handleDetached();
    _detachFuture = detaching;
    return detaching;
  }

  Future<void> _handleDetached() async {
    try {
      listenerRecoveryCoordinator?.dispose();
    } catch (error, stackTrace) {
      _log.warning('Listener recovery disposal failed', error, stackTrace);
    }
    try {
      updateCheckService?.dispose();
    } catch (error, stackTrace) {
      _log.warning('Update service disposal failed', error, stackTrace);
    }
    try {
      await firmwareReleaseDiscovery?.dispose();
    } catch (error, stackTrace) {
      _log.warning('Firmware discovery disposal failed', error, stackTrace);
    }
    closeFirmwareInstallClient?.call();
    try {
      await connectionManager?.shutdown();
    } catch (error, stackTrace) {
      _log.warning('Connection shutdown failed', error, stackTrace);
    }
    try {
      await pluginLoaderService?.dispose();
    } catch (error, stackTrace) {
      _log.severe('Plugin loader disposal failed', error, stackTrace);
    }
    await warmupLogger?.dispose();
    appLogUploadService?.dispose();
  }

  void dispose() {
    _memTimer.cancel();
  }
}

class AppRoot extends StatefulWidget {
  final bool directConnect;
  final SettingsController settingsController;
  final DeviceController deviceController;
  final De1Controller de1Controller;
  final ScaleController scaleController;
  final WorkflowController workflowController;
  final PersistenceController persistenceController;
  final PluginLoaderService pluginLoaderService;
  final PluginSourceService pluginSourceService;
  final WebUIService webUIService;
  final WebUIStorage webUIStorage;
  final UpdateCheckService? updateCheckService;
  final MacOSUpdater? macosUpdater;
  final WebViewLogService webViewLogService;
  final PresenceController presenceController;
  final BeanStorageService? beanStorage;
  final GrinderStorageService? grinderStorage;
  final ProfileStorageService? profileStorageService;
  final ConnectionManager connectionManager;
  final ScanStateGuardian scanStateGuardian;
  final DecentAccountService? decentAccountService;
  final AccountTokensController? accountTokensController;
  final AppLogUploadService? appLogUploadService;
  final BatteryController? batteryController;
  final DisplayController displayController;
  final AccountConsentStore? accountConsentStore;
  final ShotPublicationGrantStore? shotPublicationGrants;
  final SkinPublicationHostEndpoint? shotPublicationHost;
  final GithubCredentialProvider credentials;
  final FirmwareReleaseCheckRequest? firmwareReleaseCheck;
  final FirmwareManagedInstallBindingBuilder? firmwareInstallBinding;
  final ListenerRecoveryCoordinator? listenerRecoveryCoordinator;

  const AppRoot({
    super.key,
    this.directConnect = false,
    required this.settingsController,
    required this.deviceController,
    required this.de1Controller,
    required this.scaleController,
    required this.workflowController,
    required this.persistenceController,
    required this.pluginLoaderService,
    required this.pluginSourceService,
    required this.webUIService,
    required this.webUIStorage,
    required this.webViewLogService,
    required this.presenceController,
    required this.connectionManager,
    required this.scanStateGuardian,
    this.updateCheckService,
    this.macosUpdater,
    this.beanStorage,
    this.grinderStorage,
    this.profileStorageService,
    this.decentAccountService,
    this.accountTokensController,
    this.appLogUploadService,
    this.batteryController,
    required this.displayController,
    this.accountConsentStore,
    this.shotPublicationGrants,
    this.shotPublicationHost,
    required this.credentials,
    this.firmwareReleaseCheck,
    this.firmwareInstallBinding,
    this.listenerRecoveryCoordinator,
  });

  static void restart(BuildContext context) {
    context.findAncestorStateOfType<_AppRootState>()?.restart();
  }

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  final Logger _log = Logger("AppRoot");
  Key _key = UniqueKey();
  late final AppStartupCoordinator _startupCoordinator;
  KeepServiceRunningBinding? _keepServiceRunningBinding;

  static const _windowChannel = MethodChannel('net.tadel.reaprime/window');

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      _keepServiceRunningBinding = KeepServiceRunningBinding(
        widget.settingsController,
      );
    }
    _startupCoordinator = AppStartupCoordinator(
      deviceController: widget.deviceController,
      de1Controller: widget.de1Controller,
      pluginLoaderService: widget.pluginLoaderService,
      webUIStorage: widget.webUIStorage,
      webUIService: widget.webUIService,
      listenerRecoveryCoordinator: widget.listenerRecoveryCoordinator,
    );
    if (Platform.isWindows) {
      _windowChannel.setMethodCallHandler(_handleWindowMethod);
    }
  }

  @override
  void didUpdateWidget(covariant AppRoot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.settingsController, widget.settingsController)) {
      _keepServiceRunningBinding?.dispose();
      _keepServiceRunningBinding = Platform.isAndroid
          ? KeepServiceRunningBinding(widget.settingsController)
          : null;
    }
  }

  @override
  void dispose() {
    _keepServiceRunningBinding?.dispose();
    if (Platform.isWindows) {
      _windowChannel.setMethodCallHandler(null);
    }
    _startupCoordinator.dispose();
    super.dispose();
  }

  Future<void> _handleWindowMethod(MethodCall call) async {
    if (call.method == 'backToDashboard') {
      _backToDashboard();
    }
  }

  void _backToDashboard() {
    NavigationService.navigatorKey.currentState?.pushNamedAndRemoveUntil(
      LauncherView.routeName,
      (_) => false,
    );
  }

  Future<void> restart() async {
    _log.info("recreating App Root");
    setState(() {
      _key = UniqueKey();
    });
  }

  static const _channel = MethodChannel('app/lifecycle');

  Future<void> recreateActivity() async {
    try {
      await _channel.invokeMethod('recreateActivity');
    } catch (e) {
      _log.severe('[ActivityControl] recreate failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = KeyedSubtree(
      key: _key,
      child: MyApp(
        directConnect: widget.directConnect,
        settingsController: widget.settingsController,
        deviceController: widget.deviceController,
        de1Controller: widget.de1Controller,
        scaleController: widget.scaleController,
        workflowController: widget.workflowController,
        persistenceController: widget.persistenceController,
        pluginLoaderService: widget.pluginLoaderService,
        pluginSourceService: widget.pluginSourceService,
        webUIService: widget.webUIService,
        webUIStorage: widget.webUIStorage,
        updateCheckService: widget.updateCheckService,
        macosUpdater: widget.macosUpdater,
        webViewLogService: widget.webViewLogService,
        presenceController: widget.presenceController,
        beanStorage: widget.beanStorage,
        grinderStorage: widget.grinderStorage,
        profileStorageService: widget.profileStorageService,
        connectionManager: widget.connectionManager,
        scanStateGuardian: widget.scanStateGuardian,
        decentAccountService: widget.decentAccountService,
        accountTokensController: widget.accountTokensController,
        appLogUploadService: widget.appLogUploadService,
        batteryController: widget.batteryController,
        displayController: widget.displayController,
        accountConsentStore: widget.accountConsentStore,
        shotPublicationGrants: widget.shotPublicationGrants,
        shotPublicationHost: widget.shotPublicationHost,
        credentials: widget.credentials,
        firmwareReleaseCheck: widget.firmwareReleaseCheck,
        firmwareInstallBinding: widget.firmwareInstallBinding,
        listenerRecoveryCoordinator: widget.listenerRecoveryCoordinator,
        startupCoordinator: _startupCoordinator,
      ),
    );

    if (Platform.isMacOS) {
      return PlatformMenuBar(menus: _buildPlatformMenus(), child: child);
    }
    if ((Platform.isWindows || Platform.isLinux) &&
        widget.settingsController.enableSimulatedWebViews) {
      return CallbackShortcuts(
        bindings: _simulatedWebViewShortcuts(),
        child: child,
      );
    }
    return child;
  }

  Map<ShortcutActivator, VoidCallback> _simulatedWebViewShortcuts() {
    return {
      const SingleActivator(
        LogicalKeyboardKey.digit0,
        control: true,
        alt: true,
      ): () =>
          unawaited(setSimulatedWebViewDevice(null)),
      const SingleActivator(
        LogicalKeyboardKey.digit8,
        control: true,
        alt: true,
      ): () => unawaited(
        setSimulatedWebViewDevice(SimulatedWebViewDevice.teclastT50Mini),
      ),
      const SingleActivator(
        LogicalKeyboardKey.digit7,
        control: true,
        alt: true,
      ): () => unawaited(
        setSimulatedWebViewDevice(SimulatedWebViewDevice.teclastP80X),
      ),
      const SingleActivator(
        LogicalKeyboardKey.digit6,
        control: true,
        alt: true,
      ): () => unawaited(
        setSimulatedWebViewDevice(SimulatedWebViewDevice.teclastP85Pro),
      ),
    };
  }

  List<PlatformMenuItem> _buildPlatformMenus() {
    return [
      PlatformMenu(
        label: 'Decaid',
        menus: [
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: context.l10n.aboutDecaid,
                onSelected: null,
              ),
            ],
          ),
          PlatformMenuItemGroup(
            members: [
              PlatformMenuItem(
                label: context.l10n.quitDecaid,
                shortcut: const SingleActivator(
                  LogicalKeyboardKey.keyQ,
                  meta: true,
                ),
                onSelected: () => unawaited(
                  ServicesBinding.instance.exitApplication(
                    AppExitType.cancelable,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      PlatformMenu(
        label: context.l10n.view,
        menus: [
          PlatformMenuItem(
            label: context.l10n.backToDashboard,
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyD,
              meta: true,
            ),
            onSelected: _backToDashboard,
          ),
          if (widget.settingsController.enableSimulatedWebViews) ...[
            PlatformMenuItem(
              label: context.l10n.useNativeMacosWebview,
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit0,
                alt: true,
                meta: true,
              ),
              onSelected: () async {
                await setSimulatedWebViewDevice(null);
              },
            ),
            PlatformMenuItem(
              label: 'Simulate Teclast M50/T50 Mini WebView',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit8,
                alt: true,
                meta: true,
              ),
              onSelected: () async {
                await setSimulatedWebViewDevice(
                  SimulatedWebViewDevice.teclastT50Mini,
                );
              },
            ),
            PlatformMenuItem(
              label: 'Simulate Teclast P80X WebView',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit7,
                alt: true,
                meta: true,
              ),
              onSelected: () async {
                await setSimulatedWebViewDevice(
                  SimulatedWebViewDevice.teclastP80X,
                );
              },
            ),
            PlatformMenuItem(
              label: 'Simulate Teclast P85 Pro WebView',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.digit6,
                alt: true,
                meta: true,
              ),
              onSelected: () async {
                await setSimulatedWebViewDevice(
                  SimulatedWebViewDevice.teclastP85Pro,
                );
              },
            ),
          ],
        ],
      ),
    ];
  }
}
