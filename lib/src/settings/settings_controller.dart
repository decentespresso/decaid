import 'package:flutter/foundation.dart';
import 'package:reaprime/src/models/device/device_identity.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/feature_flags.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:reaprime/src/settings/sleep_timeout_preference.dart';
import 'package:reaprime/src/services/telemetry/telemetry_service.dart';

import 'settings_service.dart';

final _log = Logger('Settings');

class SettingsController with ChangeNotifier {
  SettingsController(this._settingsService);

  final SettingsService _settingsService;

  OnboardingProgressStore? onboardingProgressStore;

  ThemeMode _themeMode = ThemeMode.system;

  GatewayMode _gatewayMode = GatewayMode.disabled;

  String _logLevel = 'INFO';

  Set<SimulatedDevicesTypes> _simulatedDevices = {};

  double _weightFlowMultiplier = 1.0;

  double _volumeFlowMultiplier = 0.3;

  double _hotWaterFlowMultiplier = 0.3;

  ScalePowerMode _scalePowerMode = ScalePowerMode.disconnect;

  bool _blockOnNoScale = false;

  bool _blockTareDuringShot = false;

  bool _stopHotWaterAtWeight = true;

  String? _preferredMachineId;

  String? _preferredScaleId;

  String? _preferredGrinderDeviceId;

  String _defaultSkinId = 'streamline.js';

  bool _automaticUpdateCheck = true;

  List<String> _allowedHostNames = const [];

  bool _requireExtensionManagementAuthorization = true;
  Future<void> _extensionManagementAuthorizationOps = Future.value();

  UpdateChannel _updateChannel = UpdateChannel.stable;

  bool _telemetryConsent = false;

  bool _telemetryPromptShown = false;

  bool _telemetryConsentDialogShown = false;

  ChargingMode _chargingMode = ChargingMode.disabled;
  bool _nightModeEnabled = false;
  int _nightModeSleepTime = 1320;
  int _nightModeMorningTime = 420;

  bool _userPresenceEnabled = true;
  int _sleepTimeoutMinutes = 30;
  String _wakeSchedules = '[]';
  bool _lowBatteryBrightnessLimit = true;
  bool _keepAwake = true;
  bool _onboardingCompleted = false;
  bool _accountStepSeen = false;
  bool _shotUploadStepSeen = false;
  bool _shotUploadOptIn = false;
  bool? _shotUploadPendingDecision;
  bool? _shotUploadRecordedAnswer;
  bool _androidWarningDismissed = false;
  bool _showSkinExitInstructions = true;
  bool _enableSimulatedWebViews = false;
  bool _mockDe1GhcPresent = false;
  bool _tabletNativeUiEnabled = false;
  bool _leanModeEnabled = false;
  Set<String> _leanModePluginIds = const {};
  String? _pendingWorkflowRestore;
  bool _mcpServerEnabled = false;
  int _mcpServerPort = defaultMcpServerPort;
  String _dialThemeFinish = defaultDialThemeFinish;
  bool _dialAutoDayNight = false;
  int _photoFrameIntervalSeconds = defaultPhotoFrameIntervalSeconds;
  String _photoFrameTransition = defaultPhotoFrameTransition;
  bool _photoFrameShuffle = defaultPhotoFrameShuffle;
  String _photoFrameFillMode = defaultPhotoFrameFillMode;
  bool _photoFrameWeatherEnabled = defaultPhotoFrameWeatherEnabled;
  String _homeAssistantScreensaverWebhookUrl =
      defaultHomeAssistantScreensaverWebhookUrl;

  final Map<FeatureFlag, bool> _featureFlags = {};
  Future<void> _featureFlagSave = Future.value();

  TelemetryService? _telemetryService;

  ThemeMode get themeMode => _themeMode;
  GatewayMode get gatewayMode => _gatewayMode;
  String get logLevel => _logLevel;
  Set<SimulatedDevicesTypes> get simulatedDevices => _simulatedDevices;
  double get weightFlowMultiplier => _weightFlowMultiplier;
  double get volumeFlowMultiplier => _volumeFlowMultiplier;
  double get hotWaterFlowMultiplier => _hotWaterFlowMultiplier;
  ScalePowerMode get scalePowerMode => _scalePowerMode;
  bool get blockOnNoScale => _blockOnNoScale;
  bool get blockTareDuringShot => _blockTareDuringShot;
  bool get stopHotWaterAtWeight => _stopHotWaterAtWeight;
  String? get preferredMachineId => _preferredMachineId;
  String? get preferredScaleId => _preferredScaleId;
  String? get preferredGrinderDeviceId => _preferredGrinderDeviceId;
  String get defaultSkinId => _defaultSkinId;
  bool get automaticUpdateCheck => _automaticUpdateCheck;
  List<String> get allowedHostNames => _allowedHostNames;
  bool get requireExtensionManagementAuthorization =>
      _requireExtensionManagementAuthorization;
  UpdateChannel get updateChannel => _updateChannel;
  bool get telemetryConsent => _telemetryConsent;
  bool get telemetryPromptShown => _telemetryPromptShown;
  bool get telemetryConsentDialogShown => _telemetryConsentDialogShown;
  ChargingMode get chargingMode => _chargingMode;
  bool get nightModeEnabled => _nightModeEnabled;
  int get nightModeSleepTime => _nightModeSleepTime;
  int get nightModeMorningTime => _nightModeMorningTime;
  bool get userPresenceEnabled => _userPresenceEnabled;
  int get sleepTimeoutMinutes => _sleepTimeoutMinutes;
  String get wakeSchedules => _wakeSchedules;
  bool get lowBatteryBrightnessLimit => _lowBatteryBrightnessLimit;
  bool get keepAwake => _keepAwake;
  bool get onboardingCompleted => _onboardingCompleted;
  bool get shotUploadStepSeen => _shotUploadStepSeen;
  bool get shotUploadOptIn => _shotUploadOptIn;
  bool? get shotUploadPendingDecision => _shotUploadPendingDecision;
  bool? get shotUploadRecordedAnswer => _shotUploadRecordedAnswer;
  bool get accountStepSeen => _accountStepSeen;
  bool get androidWarningDismissed => _androidWarningDismissed;
  bool get showSkinExitInstructions => _showSkinExitInstructions;
  bool get enableSimulatedWebViews => _enableSimulatedWebViews;
  bool get mockDe1GhcPresent => _mockDe1GhcPresent;
  bool get tabletNativeUiEnabled => _tabletNativeUiEnabled;
  bool get leanModeEnabled => _leanModeEnabled;
  Set<String> get leanModePluginIds => _leanModePluginIds;
  String? get pendingWorkflowRestore => _pendingWorkflowRestore;
  bool get mcpServerEnabled => _mcpServerEnabled;
  int get mcpServerPort => _mcpServerPort;
  String get dialThemeFinish => _dialThemeFinish;
  bool get dialAutoDayNight => _dialAutoDayNight;
  int get photoFrameIntervalSeconds => _photoFrameIntervalSeconds;
  String get photoFrameTransition => _photoFrameTransition;
  bool get photoFrameShuffle => _photoFrameShuffle;
  String get photoFrameFillMode => _photoFrameFillMode;
  bool get photoFrameWeatherEnabled => _photoFrameWeatherEnabled;
  String get homeAssistantScreensaverWebhookUrl =>
      _homeAssistantScreensaverWebhookUrl;

  bool isFeatureFlagEnabled(FeatureFlag flag) =>
      _featureFlags[flag] ?? defaultFeatureFlagValues[flag]!;

  set telemetryService(TelemetryService service) => _telemetryService = service;

  Future<void> loadSettings() async {
    await currentRequireExtensionManagementAuthorization();
    _themeMode = await _settingsService.themeMode();
    _gatewayMode = await _settingsService.gatewayMode();
    _logLevel = await _settingsService.logLevel();
    _simulatedDevices = await _settingsService.simulateDevices();
    _weightFlowMultiplier = await _settingsService.weightFlowMultiplier();
    _volumeFlowMultiplier = await _settingsService.volumeFlowMultiplier();
    _hotWaterFlowMultiplier = await _settingsService.hotWaterFlowMultiplier();
    _scalePowerMode = await _settingsService.scalePowerMode();
    _blockOnNoScale = await _settingsService.blockOnNoScale();
    _blockTareDuringShot = await _settingsService.blockTareDuringShot();
    _stopHotWaterAtWeight = await _settingsService.stopHotWaterAtWeight();
    _preferredMachineId = await _settingsService.preferredMachineId();
    _preferredScaleId = await _settingsService.preferredScaleId();
    _preferredGrinderDeviceId = await _settingsService
        .preferredGrinderDeviceId();
    _defaultSkinId = await _settingsService.defaultSkinId();
    _automaticUpdateCheck = await _settingsService.automaticUpdateCheck();
    _allowedHostNames = List.unmodifiable(
      await _settingsService.allowedHostNames(),
    );
    _updateChannel = await _settingsService.updateChannel();
    _telemetryConsent = await _settingsService.telemetryConsent();
    _telemetryPromptShown = await _settingsService.telemetryPromptShown();
    _telemetryConsentDialogShown = await _settingsService
        .telemetryConsentDialogShown();
    _chargingMode = await _settingsService.chargingMode();
    _nightModeEnabled = await _settingsService.nightModeEnabled();
    _nightModeSleepTime = await _settingsService.nightModeSleepTime();
    _nightModeMorningTime = await _settingsService.nightModeMorningTime();
    _userPresenceEnabled = await _settingsService.userPresenceEnabled();
    final rawTimeout = await _settingsService.sleepTimeoutMinutes();
    final repaired = normalizeSleepTimeoutPreferenceMinutes(rawTimeout);
    if (repaired != rawTimeout) {
      await _settingsService.setSleepTimeoutMinutes(repaired);
    }
    _sleepTimeoutMinutes = repaired;
    _wakeSchedules = await _settingsService.wakeSchedules();
    _lowBatteryBrightnessLimit = await _settingsService
        .lowBatteryBrightnessLimit();
    _keepAwake = await _settingsService.keepAwake();
    _onboardingCompleted = await _settingsService.onboardingCompleted();
    _accountStepSeen = await _settingsService.accountStepSeen();
    _shotUploadStepSeen = await _settingsService.shotUploadStepSeen();
    _shotUploadOptIn = await _settingsService.shotUploadOptIn();
    _shotUploadPendingDecision = await _settingsService
        .shotUploadPendingDecision();
    _shotUploadRecordedAnswer = await _settingsService
        .shotUploadRecordedAnswer();
    _androidWarningDismissed = await _settingsService.androidWarningDismissed();
    _showSkinExitInstructions = await _settingsService
        .showSkinExitInstructions();
    _enableSimulatedWebViews = await _settingsService.enableSimulatedWebViews();
    _mockDe1GhcPresent = await _settingsService.mockDe1GhcPresent();
    _tabletNativeUiEnabled = await _settingsService.tabletNativeUiEnabled();
    _leanModeEnabled = await _settingsService.leanModeEnabled();
    _leanModePluginIds = Set.unmodifiable(
      await _settingsService.leanModePluginIds(),
    );
    _pendingWorkflowRestore = await _settingsService.pendingWorkflowRestore();
    _mcpServerEnabled = await _settingsService.mcpServerEnabled();
    _mcpServerPort = _clampMcpServerPort(
      await _settingsService.mcpServerPort(),
    );
    _dialThemeFinish = _validDialThemeFinish(
      await _settingsService.dialThemeFinish(),
    );
    _dialAutoDayNight = await _settingsService.dialAutoDayNight();
    _photoFrameIntervalSeconds = _clampPhotoFrameInterval(
      await _settingsService.photoFrameIntervalSeconds(),
    );
    _photoFrameTransition = _validPhotoFrameTransition(
      await _settingsService.photoFrameTransition(),
    );
    _photoFrameShuffle = await _settingsService.photoFrameShuffle();
    _photoFrameFillMode = _validPhotoFrameFillMode(
      await _settingsService.photoFrameFillMode(),
    );
    _photoFrameWeatherEnabled = await _settingsService
        .photoFrameWeatherEnabled();
    _homeAssistantScreensaverWebhookUrl = await _settingsService
        .homeAssistantScreensaverWebhookUrl();

    for (final flag in FeatureFlag.values) {
      final stored = await _settingsService.featureFlag(flag);
      _featureFlags[flag] = stored ?? defaultFeatureFlagValues[flag]!;
    }

    if (_telemetryService != null) {
      await _telemetryService!.setConsentEnabled(_telemetryConsent);
    }

    notifyListeners();
  }

  Future<void> updateThemeMode(ThemeMode? newThemeMode) async {
    if (newThemeMode == null) return;

    if (newThemeMode == _themeMode) return;

    _themeMode = newThemeMode;

    notifyListeners();

    await _settingsService.updateThemeMode(newThemeMode);
  }

  Future<void> updateGatewayMode(GatewayMode mode) async {
    if (mode == _gatewayMode) {
      return;
    }

    _gatewayMode = mode;

    notifyListeners();

    await _settingsService.updateGatewayMode(mode);
  }

  Future<void> updateLogLevel(String? newLogLevel) async {
    if (newLogLevel == null) {
      return;
    }
    if (newLogLevel == _logLevel) {
      return;
    }
    final loggerLevel = Level.LEVELS.firstWhereOrNull(
      (e) => e.name == newLogLevel,
    );
    if (loggerLevel == null) {
      return;
    }
    Logger.root.level = loggerLevel;

    _logLevel = newLogLevel;

    notifyListeners();

    await _settingsService.updateLogLevel(newLogLevel);
  }

  Future<void> setSimulatedDevices(Set<SimulatedDevicesTypes> value) async {
    if (const SetEquality<SimulatedDevicesTypes>().equals(
      value,
      _simulatedDevices,
    )) {
      return;
    }
    _simulatedDevices = value;
    await _settingsService.setSimulatedDevices(value);
    notifyListeners();
  }

  void enableSimulatedDevicesForSession(Set<SimulatedDevicesTypes> devices) {
    _simulatedDevices = devices;
    _preferredMachineId = devices.contains(SimulatedDevicesTypes.machine)
        ? 'MockDe1'
        : devices.contains(SimulatedDevicesTypes.replay)
        ? 'MockReplayDe1'
        : null;
    _preferredScaleId = devices.contains(SimulatedDevicesTypes.scale)
        ? 'MockScale'
        : null;
    notifyListeners();
  }

  Future<void> setWeightFlowMultiplier(double value) async {
    if (value == _weightFlowMultiplier) {
      return;
    }
    _weightFlowMultiplier = value;
    await _settingsService.setWeightFlowMultiplier(value);
    notifyListeners();
  }

  Future<void> setVolumeFlowMultiplier(double value) async {
    if (value == _volumeFlowMultiplier) {
      return;
    }
    _volumeFlowMultiplier = value;
    await _settingsService.setVolumeFlowMultiplier(value);
    notifyListeners();
  }

  Future<void> setHotWaterFlowMultiplier(double value) async {
    if (value == _hotWaterFlowMultiplier) {
      return;
    }
    _hotWaterFlowMultiplier = value;
    await _settingsService.setHotWaterFlowMultiplier(value);
    notifyListeners();
  }

  Future<void> setScalePowerMode(ScalePowerMode mode) async {
    if (mode == _scalePowerMode) {
      return;
    }
    _scalePowerMode = mode;
    await _settingsService.setScalePowerMode(mode);
    notifyListeners();
  }

  Future<void> setBlockOnNoScale(bool value) async {
    if (value == _blockOnNoScale) {
      return;
    }
    _blockOnNoScale = value;
    await _settingsService.setBlockOnNoScale(value);
    notifyListeners();
  }

  Future<void> setStopHotWaterAtWeight(bool value) async {
    if (value == _stopHotWaterAtWeight) {
      return;
    }
    _stopHotWaterAtWeight = value;
    await _settingsService.setStopHotWaterAtWeight(value);
    notifyListeners();
  }

  Future<void> setBlockTareDuringShot(bool value) async {
    if (value == _blockTareDuringShot) {
      return;
    }
    _blockTareDuringShot = value;
    await _settingsService.setBlockTareDuringShot(value);
    notifyListeners();
  }

  Future<void> setPreferredMachineId(String? machineId) async {
    if (machineId != null && isEphemeralDeviceIdentity(machineId)) return;
    if (machineId == _preferredMachineId) {
      return;
    }
    final previous = _preferredMachineId;
    _preferredMachineId = machineId;
    try {
      await _settingsService.setPreferredMachineId(machineId);
    } catch (_) {
      _preferredMachineId = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setPreferredScaleId(String? scaleId) async {
    if (scaleId != null && isEphemeralDeviceIdentity(scaleId)) return;
    if (scaleId == _preferredScaleId) {
      return;
    }
    _preferredScaleId = scaleId;
    await _settingsService.setPreferredScaleId(scaleId);
    notifyListeners();
  }

  Future<void> setPreferredGrinderDeviceId(String? deviceId) async {
    if (deviceId == _preferredGrinderDeviceId) return;
    _preferredGrinderDeviceId = deviceId;
    await _settingsService.setPreferredGrinderDeviceId(deviceId);
    notifyListeners();
  }

  Future<void> setDefaultSkinId(String skinId) async {
    if (skinId == _defaultSkinId) {
      return;
    }
    _defaultSkinId = skinId;
    await _settingsService.setDefaultSkinId(skinId);
    notifyListeners();
  }

  Future<void> setAutomaticUpdateCheck(bool value) async {
    if (value == _automaticUpdateCheck) {
      return;
    }
    _automaticUpdateCheck = value;
    await _settingsService.setAutomaticUpdateCheck(value);
    notifyListeners();
  }

  /// Extra DNS names the API and skin servers answer; see `doc/Api.md`
  /// "Host names". Callers validate with `normalizeHostName`.
  Future<void> setAllowedHostNames(List<String> names) async {
    if (const ListEquality<String>().equals(names, _allowedHostNames)) return;
    _allowedHostNames = List.unmodifiable(names);
    await _settingsService.setAllowedHostNames(_allowedHostNames);
    notifyListeners();
  }

  Future<bool> currentRequireExtensionManagementAuthorization() {
    final read = _extensionManagementAuthorizationOps.then((_) async {
      bool stored;
      try {
        stored = await _settingsService
            .requireExtensionManagementAuthorization();
      } catch (error, stackTrace) {
        _log.warning(
          'Reading requireExtensionManagementAuthorization failed; keeping '
          'extension management protected',
          error,
          stackTrace,
        );
        stored = true;
      }
      if (stored != _requireExtensionManagementAuthorization) {
        _requireExtensionManagementAuthorization = stored;
        notifyListeners();
      }
      return stored;
    });
    _extensionManagementAuthorizationOps = read.then(
      (_) {},
      onError: (Object _) {},
    );
    return read;
  }

  Future<void> setRequireExtensionManagementAuthorization(bool value) {
    final write = _extensionManagementAuthorizationOps.then((_) async {
      if (value == _requireExtensionManagementAuthorization) return;
      await _settingsService.setRequireExtensionManagementAuthorization(value);
      _requireExtensionManagementAuthorization = value;
      notifyListeners();
    });
    _extensionManagementAuthorizationOps = write.catchError((Object _) {});
    return write;
  }

  Future<void> setUpdateChannel(UpdateChannel channel) async {
    if (channel == _updateChannel) return;
    _updateChannel = channel;
    await _settingsService.setUpdateChannel(channel);
    notifyListeners();
  }

  Future<void> setTelemetryConsent(bool value) async {
    if (value == _telemetryConsent) {
      return;
    }
    _telemetryConsent = value;
    await _settingsService.setTelemetryConsent(value);
    if (_telemetryService != null) {
      await _telemetryService!.setConsentEnabled(value);
    }
    notifyListeners();
  }

  Future<void> setTelemetryPromptShown(bool value) async {
    if (value == _telemetryPromptShown) {
      return;
    }
    _telemetryPromptShown = value;
    await _settingsService.setTelemetryPromptShown(value);
    notifyListeners();
  }

  Future<void> setTelemetryConsentDialogShown(bool value) async {
    if (value == _telemetryConsentDialogShown) {
      return;
    }
    _telemetryConsentDialogShown = value;
    await _settingsService.setTelemetryConsentDialogShown(value);
    notifyListeners();
  }

  Future<void> setChargingMode(ChargingMode mode) async {
    if (mode == _chargingMode) return;
    _chargingMode = mode;
    await _settingsService.setChargingMode(mode);
    notifyListeners();
  }

  Future<void> setNightModeEnabled(bool value) async {
    if (value == _nightModeEnabled) return;
    _nightModeEnabled = value;
    await _settingsService.setNightModeEnabled(value);
    notifyListeners();
  }

  Future<void> setNightModeSleepTime(int minutes) async {
    if (minutes == _nightModeSleepTime) return;
    _nightModeSleepTime = minutes;
    await _settingsService.setNightModeSleepTime(minutes);
    notifyListeners();
  }

  Future<void> setNightModeMorningTime(int minutes) async {
    if (minutes == _nightModeMorningTime) return;
    _nightModeMorningTime = minutes;
    await _settingsService.setNightModeMorningTime(minutes);
    notifyListeners();
  }

  Future<void> setUserPresenceEnabled(bool value) async {
    if (value == _userPresenceEnabled) return;
    _userPresenceEnabled = value;
    await _settingsService.setUserPresenceEnabled(value);
    notifyListeners();
  }

  Future<void> setSleepTimeoutMinutes(int value) async {
    final normalized = normalizeSleepTimeoutPreferenceMinutes(value);
    if (normalized == _sleepTimeoutMinutes) return;
    _sleepTimeoutMinutes = normalized;
    await _settingsService.setSleepTimeoutMinutes(normalized);
    notifyListeners();
  }

  Future<void> setWakeSchedules(String json) async {
    if (json == _wakeSchedules) return;
    _wakeSchedules = json;
    await _settingsService.setWakeSchedules(json);
    notifyListeners();
  }

  Future<void> setLowBatteryBrightnessLimit(bool value) async {
    if (value == _lowBatteryBrightnessLimit) return;
    _lowBatteryBrightnessLimit = value;
    await _settingsService.setLowBatteryBrightnessLimit(value);
    notifyListeners();
  }

  Future<void> setKeepAwake(bool value) async {
    if (value == _keepAwake) return;
    _keepAwake = value;
    await _settingsService.setKeepAwake(value);
    notifyListeners();
  }

  Future<void> resetOnboardingPresentationProgress() async {
    await _settingsService.setOnboardingCompleted(false);
    await _settingsService.setAccountStepSeen(false);
    await _settingsService.setAndroidWarningDismissed(false);
    await _settingsService.setShotUploadStepSeen(false);
    await clearOnboardingProgress();
    _onboardingCompleted = false;
    _accountStepSeen = false;
    _androidWarningDismissed = false;
    _shotUploadStepSeen = false;
    notifyListeners();
  }

  Future<void> requestOnboardingReplay() async {
    await _settingsService.setOnboardingReplayRequested(true);
  }

  Future<void> clearOnboardingProgress() async {
    await onboardingProgressStore?.clear();
  }

  Future<bool> consumeOnboardingReplayRequest() async {
    if (!await _settingsService.onboardingReplayRequested()) return false;
    await resetOnboardingPresentationProgress();
    await _settingsService.setOnboardingReplayRequested(false);
    return true;
  }

  Future<void> setOnboardingCompleted(bool value) async {
    if (value == _onboardingCompleted) return;
    await _settingsService.setOnboardingCompleted(value);
    _onboardingCompleted = value;
    notifyListeners();
  }

  Future<void> setAccountStepSeen(bool value) async {
    if (value == _accountStepSeen) return;
    await _settingsService.setAccountStepSeen(value);
    _accountStepSeen = value;
    notifyListeners();
  }

  // Persistence before mutation on purpose: if the write throws, the field must
  // not already hold the new value, or the onboarding retry short-circuits on
  // the equality guard above and the write is skipped forever.
  Future<void> setShotUploadStepSeen(bool value) async {
    if (value == _shotUploadStepSeen) return;
    await _settingsService.setShotUploadStepSeen(value);
    _shotUploadStepSeen = value;
    notifyListeners();
  }

  Future<void> setShotUploadOptIn(bool value) async {
    if (value == _shotUploadOptIn) return;
    await _settingsService.setShotUploadOptIn(value);
    _shotUploadOptIn = value;
    notifyListeners();
  }

  Future<void> setShotUploadDecision(bool value) async {
    await _settingsService.setShotUploadDecision(value);
    _shotUploadPendingDecision = value;
    _shotUploadRecordedAnswer = value;
    _shotUploadStepSeen = true;
    _shotUploadOptIn = value;
    notifyListeners();
  }

  Future<void> clearShotUploadPendingDecision() async {
    await _settingsService.clearShotUploadPendingDecision();
    _shotUploadPendingDecision = null;
    _shotUploadOptIn = false;
    notifyListeners();
  }

  Future<void> clearShotUploadOptIn() async {
    await _settingsService.clearShotUploadOptIn();
    _shotUploadOptIn = false;
    notifyListeners();
  }

  Future<void> setAndroidWarningDismissed(bool value) async {
    if (value == _androidWarningDismissed) return;
    await _settingsService.setAndroidWarningDismissed(value);
    _androidWarningDismissed = value;
    notifyListeners();
  }

  Future<void> setShowSkinExitInstructions(bool value) async {
    if (value == _showSkinExitInstructions) return;
    _showSkinExitInstructions = value;
    await _settingsService.setShowSkinExitInstructions(value);
    notifyListeners();
  }

  Future<void> setEnableSimulatedWebViews(bool value) async {
    if (value == _enableSimulatedWebViews) return;
    _enableSimulatedWebViews = value;
    await _settingsService.setEnableSimulatedWebViews(value);
    notifyListeners();
  }

  Future<void> setMockDe1GhcPresent(bool value) async {
    if (value == _mockDe1GhcPresent) return;
    _mockDe1GhcPresent = value;
    await _settingsService.setMockDe1GhcPresent(value);
    notifyListeners();
  }

  Future<void> setTabletNativeUiEnabled(bool value) async {
    if (value == _tabletNativeUiEnabled) return;
    _tabletNativeUiEnabled = value;
    await _settingsService.setTabletNativeUiEnabled(value);
    notifyListeners();
  }

  Future<void> setLeanModeEnabled(bool value) async {
    if (value == _leanModeEnabled) return;
    _leanModeEnabled = value;
    await _settingsService.setLeanModeEnabled(value);
    notifyListeners();
  }

  Future<void> setLeanModePluginIds(Set<String> ids) async {
    if (setEquals(ids, _leanModePluginIds)) return;
    _leanModePluginIds = Set.unmodifiable(ids);
    await _settingsService.setLeanModePluginIds(ids);
    notifyListeners();
  }

  Future<void> setPendingWorkflowRestore(String? json) async {
    if (json == _pendingWorkflowRestore) return;
    await _settingsService.setPendingWorkflowRestore(json);
    _pendingWorkflowRestore = json;
  }

  Future<void> setMcpServerEnabled(bool value) async {
    if (value == _mcpServerEnabled) return;
    _mcpServerEnabled = value;
    await _settingsService.setMcpServerEnabled(value);
    notifyListeners();
  }

  Future<void> setMcpServerPort(int port) async {
    final clamped = _clampMcpServerPort(port);
    if (clamped == _mcpServerPort) return;
    _mcpServerPort = clamped;
    await _settingsService.setMcpServerPort(clamped);
    notifyListeners();
  }

  Future<void> setDialThemeFinish(String finish) async {
    if (!dialThemeFinishes.contains(finish)) return;
    if (finish == _dialThemeFinish) return;
    _dialThemeFinish = finish;
    await _settingsService.setDialThemeFinish(finish);
    notifyListeners();
  }

  Future<void> setDialAutoDayNight(bool value) async {
    if (value == _dialAutoDayNight) return;
    _dialAutoDayNight = value;
    await _settingsService.setDialAutoDayNight(value);
    notifyListeners();
  }

  Future<void> setPhotoFrameIntervalSeconds(int seconds) async {
    final clamped = _clampPhotoFrameInterval(seconds);
    if (clamped == _photoFrameIntervalSeconds) return;
    _photoFrameIntervalSeconds = clamped;
    await _settingsService.setPhotoFrameIntervalSeconds(clamped);
    notifyListeners();
  }

  Future<void> setPhotoFrameTransition(String transition) async {
    if (!photoFrameTransitions.contains(transition)) return;
    if (transition == _photoFrameTransition) return;
    _photoFrameTransition = transition;
    await _settingsService.setPhotoFrameTransition(transition);
    notifyListeners();
  }

  Future<void> setPhotoFrameShuffle(bool value) async {
    if (value == _photoFrameShuffle) return;
    _photoFrameShuffle = value;
    await _settingsService.setPhotoFrameShuffle(value);
    notifyListeners();
  }

  Future<void> setPhotoFrameFillMode(String mode) async {
    if (!photoFrameFillModes.contains(mode)) return;
    if (mode == _photoFrameFillMode) return;
    _photoFrameFillMode = mode;
    await _settingsService.setPhotoFrameFillMode(mode);
    notifyListeners();
  }

  Future<void> setPhotoFrameWeatherEnabled(bool enabled) async {
    if (enabled == _photoFrameWeatherEnabled) return;
    _photoFrameWeatherEnabled = enabled;
    await _settingsService.setPhotoFrameWeatherEnabled(enabled);
    notifyListeners();
  }

  Future<void> setHomeAssistantScreensaverWebhookUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed == _homeAssistantScreensaverWebhookUrl) return;
    _homeAssistantScreensaverWebhookUrl = trimmed;
    await _settingsService.setHomeAssistantScreensaverWebhookUrl(trimmed);
    notifyListeners();
  }

  static String _validPhotoFrameFillMode(String mode) =>
      photoFrameFillModes.contains(mode) ? mode : defaultPhotoFrameFillMode;

  static int _clampPhotoFrameInterval(int seconds) =>
      seconds.clamp(minPhotoFrameIntervalSeconds, maxPhotoFrameIntervalSeconds);

  static String _validPhotoFrameTransition(String transition) =>
      photoFrameTransitions.contains(transition)
      ? transition
      : defaultPhotoFrameTransition;

  static int _clampMcpServerPort(int port) =>
      port.clamp(minMcpServerPort, maxMcpServerPort);

  static String _validDialThemeFinish(String finish) =>
      dialThemeFinishes.contains(finish) ? finish : defaultDialThemeFinish;

  Future<void> setFeatureFlag(FeatureFlag flag, bool value) {
    final save = _featureFlagSave.then((_) async {
      if (value == _featureFlags[flag]) return;
      await _settingsService.setFeatureFlag(flag, value);
      _featureFlags[flag] = value;
      notifyListeners();
    });
    _featureFlagSave = save.catchError((Object _) {});
    return save;
  }
}
