import 'dart:async';

import 'package:flutter/material.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/feature_flags.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:reaprime/src/settings/settings_service.dart';

class MockSettingsService extends SettingsService {
  ThemeMode _themeMode = ThemeMode.system;
  GatewayMode _gatewayMode = GatewayMode.disabled;
  String _logLevel = 'INFO';
  Set<SimulatedDevicesTypes> _simulateDevices = {};
  double _weightFlowMultiplier = 1.0;
  double _volumeFlowMultiplier = 0.3;
  double _hotWaterFlowMultiplier = 0.3;
  ScalePowerMode _scalePowerMode = ScalePowerMode.disabled;
  bool _blockOnNoScale = false;
  bool _blockTareDuringShot = false;
  bool _stopHotWaterAtWeight = true;
  String? _preferredMachineId;
  String? _preferredScaleId;
  String? _preferredGrinderDeviceId;
  String _defaultSkinId = 'streamline.js';
  bool _automaticUpdateCheck = true;
  bool _requireExtensionManagementAuthorization = false;
  int requireExtensionManagementAuthorizationReads = 0;
  int requireExtensionManagementAuthorizationWrites = 0;
  bool failRequireExtensionManagementAuthorizationRead = false;
  bool failRequireExtensionManagementAuthorizationWrite = false;
  Completer<void>? requireExtensionManagementAuthorizationReadGate;
  UpdateChannel _updateChannel = UpdateChannel.stable;
  DateTime? _lastUpdateCheckTime;
  bool _telemetryConsent = false;
  bool _telemetryPromptShown = true;
  bool _telemetryConsentDialogShown = true;
  String? _skippedVersion;
  ChargingMode _chargingMode = ChargingMode.disabled;
  bool _nightModeEnabled = false;
  int _nightModeSleepTime = 1320;
  int _nightModeMorningTime = 420;
  bool _userPresenceEnabled = true;
  int _sleepTimeoutMinutes = 30;
  String _wakeSchedules = '[]';
  String _rememberedDevices = '[]';
  bool _lowBatteryBrightnessLimit = false;
  bool _keepAwake = true;
  bool _onboardingCompleted = true;
  bool _onboardingReplayRequested = false;
  int onboardingReplayRequestWrites = 0;
  bool failOnboardingReplayWrite = false;
  bool failOnboardingPresentationWrite = false;
  bool _shotUploadStepSeen = true;
  bool _shotUploadOptIn = false;
  bool? _shotUploadPendingDecision;
  bool? _shotUploadRecordedAnswer;
  bool _accountStepSeen = true;
  bool _androidWarningDismissed = true;
  bool _showSkinExitInstructions = false;
  bool _enableSimulatedWebViews = false;

  final Map<String, bool> _featureFlags = {};

  @override
  Future<ThemeMode> themeMode() async => _themeMode;
  @override
  Future<void> updateThemeMode(ThemeMode theme) async => _themeMode = theme;
  @override
  Future<GatewayMode> gatewayMode() async => _gatewayMode;
  @override
  Future<void> updateGatewayMode(GatewayMode mode) async => _gatewayMode = mode;
  @override
  Future<String> logLevel() async => _logLevel;
  @override
  Future<void> updateLogLevel(String newLogLevel) async =>
      _logLevel = newLogLevel;
  @override
  Future<Set<SimulatedDevicesTypes>> simulateDevices() async =>
      _simulateDevices;
  @override
  Future<void> setSimulatedDevices(Set<SimulatedDevicesTypes> value) async =>
      _simulateDevices = value;
  @override
  Future<double> weightFlowMultiplier() async => _weightFlowMultiplier;
  @override
  Future<void> setWeightFlowMultiplier(double value) async =>
      _weightFlowMultiplier = value;
  @override
  Future<double> volumeFlowMultiplier() async => _volumeFlowMultiplier;
  @override
  Future<void> setVolumeFlowMultiplier(double value) async =>
      _volumeFlowMultiplier = value;
  @override
  Future<double> hotWaterFlowMultiplier() async => _hotWaterFlowMultiplier;
  @override
  Future<void> setHotWaterFlowMultiplier(double value) async =>
      _hotWaterFlowMultiplier = value;
  @override
  Future<ScalePowerMode> scalePowerMode() async => _scalePowerMode;
  @override
  Future<void> setScalePowerMode(ScalePowerMode mode) async =>
      _scalePowerMode = mode;
  @override
  Future<bool> blockOnNoScale() async => _blockOnNoScale;
  @override
  Future<void> setBlockOnNoScale(bool value) async => _blockOnNoScale = value;
  @override
  Future<bool> blockTareDuringShot() async => _blockTareDuringShot;
  @override
  Future<void> setBlockTareDuringShot(bool value) async =>
      _blockTareDuringShot = value;
  @override
  Future<bool> stopHotWaterAtWeight() async => _stopHotWaterAtWeight;
  @override
  Future<void> setStopHotWaterAtWeight(bool value) async =>
      _stopHotWaterAtWeight = value;
  final List<String?> preferredMachineIdWrites = [];
  bool failSetPreferredMachineId = false;

  @override
  Future<String?> preferredMachineId() async => _preferredMachineId;
  @override
  Future<void> setPreferredMachineId(String? machineId) async {
    preferredMachineIdWrites.add(machineId);
    if (failSetPreferredMachineId) {
      throw Exception('simulated preference persist failure');
    }
    _preferredMachineId = machineId;
  }

  @override
  Future<String?> preferredScaleId() async => _preferredScaleId;
  @override
  Future<void> setPreferredScaleId(String? scaleId) async =>
      _preferredScaleId = scaleId;
  @override
  Future<String?> preferredGrinderDeviceId() async => _preferredGrinderDeviceId;
  @override
  Future<void> setPreferredGrinderDeviceId(String? deviceId) async =>
      _preferredGrinderDeviceId = deviceId;
  @override
  Future<String> defaultSkinId() async => _defaultSkinId;
  String? _persistedDefaultSkinId;
  @override
  Future<String?> persistedDefaultSkinId() async => _persistedDefaultSkinId;
  @override
  Future<void> setDefaultSkinId(String skinId) async {
    _defaultSkinId = skinId;
    _persistedDefaultSkinId = skinId;
  }

  List<String> _allowedHostNames = const [];
  @override
  Future<List<String>> allowedHostNames() async => _allowedHostNames;
  @override
  Future<void> setAllowedHostNames(List<String> names) async =>
      _allowedHostNames = names;
  @override
  Future<bool> automaticUpdateCheck() async => _automaticUpdateCheck;
  @override
  Future<void> setAutomaticUpdateCheck(bool value) async =>
      _automaticUpdateCheck = value;
  @override
  Future<bool> requireExtensionManagementAuthorization() async {
    requireExtensionManagementAuthorizationReads++;
    final stored = _requireExtensionManagementAuthorization;
    final gate = requireExtensionManagementAuthorizationReadGate;
    if (gate != null) await gate.future;
    if (failRequireExtensionManagementAuthorizationRead) {
      throw StateError('simulated extension management policy read failure');
    }
    return stored;
  }

  @override
  Future<void> setRequireExtensionManagementAuthorization(bool value) async {
    requireExtensionManagementAuthorizationWrites++;
    if (failRequireExtensionManagementAuthorizationWrite) {
      throw StateError('simulated extension management policy write failure');
    }
    _requireExtensionManagementAuthorization = value;
  }

  @override
  Future<UpdateChannel> updateChannel() async => _updateChannel;
  @override
  Future<void> setUpdateChannel(UpdateChannel channel) async =>
      _updateChannel = channel;
  @override
  Future<DateTime?> lastUpdateCheckTime() async => _lastUpdateCheckTime;
  @override
  Future<void> setLastUpdateCheckTime(DateTime time) async =>
      _lastUpdateCheckTime = time;
  @override
  Future<bool> telemetryConsent() async => _telemetryConsent;
  @override
  Future<void> setTelemetryConsent(bool value) async =>
      _telemetryConsent = value;
  @override
  Future<bool> telemetryPromptShown() async => _telemetryPromptShown;
  @override
  Future<void> setTelemetryPromptShown(bool value) async =>
      _telemetryPromptShown = value;
  @override
  Future<bool> telemetryConsentDialogShown() async =>
      _telemetryConsentDialogShown;
  @override
  Future<void> setTelemetryConsentDialogShown(bool value) async =>
      _telemetryConsentDialogShown = value;
  @override
  Future<String?> skippedVersion() async => _skippedVersion;
  @override
  Future<void> setSkippedVersion(String? version) async =>
      _skippedVersion = version;
  @override
  Future<ChargingMode> chargingMode() async => _chargingMode;
  @override
  Future<void> setChargingMode(ChargingMode mode) async => _chargingMode = mode;
  @override
  Future<bool> nightModeEnabled() async => _nightModeEnabled;
  @override
  Future<void> setNightModeEnabled(bool value) async =>
      _nightModeEnabled = value;
  @override
  Future<int> nightModeSleepTime() async => _nightModeSleepTime;
  @override
  Future<void> setNightModeSleepTime(int minutes) async =>
      _nightModeSleepTime = minutes;
  @override
  Future<int> nightModeMorningTime() async => _nightModeMorningTime;
  @override
  Future<void> setNightModeMorningTime(int minutes) async =>
      _nightModeMorningTime = minutes;
  @override
  Future<bool> userPresenceEnabled() async => _userPresenceEnabled;
  @override
  Future<void> setUserPresenceEnabled(bool value) async =>
      _userPresenceEnabled = value;
  int sleepTimeoutWriteCount = 0;

  void setRawSleepTimeoutMinutes(int value) => _sleepTimeoutMinutes = value;

  @override
  Future<int> sleepTimeoutMinutes() async => _sleepTimeoutMinutes;
  @override
  Future<void> setSleepTimeoutMinutes(int value) async {
    sleepTimeoutWriteCount++;
    _sleepTimeoutMinutes = value;
  }

  @override
  Future<String> wakeSchedules() async => _wakeSchedules;
  @override
  Future<void> setWakeSchedules(String json) async => _wakeSchedules = json;

  int rememberedDevicesWriteCount = 0;

  bool failRememberedDevicesWrite = false;
  @override
  Future<String> rememberedDevices() async => _rememberedDevices;
  @override
  Future<void> setRememberedDevices(String json) async {
    rememberedDevicesWriteCount++;
    if (failRememberedDevicesWrite) {
      throw StateError('simulated persist failure');
    }
    _rememberedDevices = json;
  }

  @override
  Future<bool> lowBatteryBrightnessLimit() async => _lowBatteryBrightnessLimit;
  @override
  Future<void> setLowBatteryBrightnessLimit(bool value) async =>
      _lowBatteryBrightnessLimit = value;
  @override
  Future<bool> keepAwake() async => _keepAwake;
  @override
  Future<void> setKeepAwake(bool value) async => _keepAwake = value;
  @override
  Future<bool> onboardingCompleted() async => _onboardingCompleted;
  @override
  Future<void> setOnboardingCompleted(bool value) async {
    if (failOnboardingPresentationWrite) {
      throw StateError('simulated onboarding progress write failure');
    }
    _onboardingCompleted = value;
  }

  @override
  Future<bool> onboardingReplayRequested() async => _onboardingReplayRequested;
  @override
  Future<void> setOnboardingReplayRequested(bool value) async {
    onboardingReplayRequestWrites++;
    if (failOnboardingReplayWrite) {
      throw StateError('simulated replay request write failure');
    }
    _onboardingReplayRequested = value;
  }

  @override
  Future<bool> shotUploadStepSeen() async => _shotUploadStepSeen;
  @override
  Future<void> setShotUploadStepSeen(bool value) async =>
      _shotUploadStepSeen = value;
  @override
  Future<bool> shotUploadOptIn() async => _shotUploadOptIn;
  @override
  Future<void> setShotUploadOptIn(bool value) async => _shotUploadOptIn = value;
  @override
  Future<void> clearShotUploadOptIn() async => _shotUploadOptIn = false;
  @override
  Future<bool?> shotUploadPendingDecision() async => _shotUploadPendingDecision;
  @override
  Future<void> setShotUploadDecision(bool value) async {
    _shotUploadPendingDecision = value;
    _shotUploadRecordedAnswer = value;
    _shotUploadStepSeen = true;
  }

  @override
  Future<void> clearShotUploadPendingDecision() async =>
      _shotUploadPendingDecision = null;
  @override
  Future<bool?> shotUploadRecordedAnswer() async => _shotUploadRecordedAnswer;
  @override
  Future<bool> accountStepSeen() async => _accountStepSeen;
  @override
  Future<void> setAccountStepSeen(bool value) async => _accountStepSeen = value;
  @override
  Future<bool> androidWarningDismissed() async => _androidWarningDismissed;
  @override
  Future<void> setAndroidWarningDismissed(bool value) async =>
      _androidWarningDismissed = value;
  @override
  Future<bool> showSkinExitInstructions() async => _showSkinExitInstructions;
  @override
  Future<void> setShowSkinExitInstructions(bool value) async =>
      _showSkinExitInstructions = value;
  @override
  Future<bool> enableSimulatedWebViews() async => _enableSimulatedWebViews;
  @override
  Future<void> setEnableSimulatedWebViews(bool value) async =>
      _enableSimulatedWebViews = value;
  bool _mockDe1GhcPresent = false;
  @override
  Future<bool> mockDe1GhcPresent() async => _mockDe1GhcPresent;
  @override
  Future<void> setMockDe1GhcPresent(bool value) async =>
      _mockDe1GhcPresent = value;

  @override
  Future<bool?> featureFlag(FeatureFlag flag) async => _featureFlags[flag.name];
  @override
  Future<void> setFeatureFlag(FeatureFlag flag, bool value) async =>
      _featureFlags[flag.name] = value;

  bool _tabletNativeUiEnabled = false;
  @override
  Future<bool> tabletNativeUiEnabled() async => _tabletNativeUiEnabled;
  @override
  Future<void> setTabletNativeUiEnabled(bool value) async =>
      _tabletNativeUiEnabled = value;
  bool _leanModeEnabled = false;
  @override
  Future<bool> leanModeEnabled() async => _leanModeEnabled;
  @override
  Future<void> setLeanModeEnabled(bool value) async => _leanModeEnabled = value;
  Set<String> _leanModePluginIds = const {};
  @override
  Future<Set<String>> leanModePluginIds() async => _leanModePluginIds;
  @override
  Future<void> setLeanModePluginIds(Set<String> ids) async =>
      _leanModePluginIds = ids;
  String? _pendingWorkflowRestore;
  bool failPendingWorkflowRestore = false;
  @override
  Future<String?> pendingWorkflowRestore() async => _pendingWorkflowRestore;
  @override
  Future<void> setPendingWorkflowRestore(String? json) async {
    if (failPendingWorkflowRestore) throw StateError('storage unavailable');
    _pendingWorkflowRestore = json;
  }

  bool _mcpServerEnabled = false;
  @override
  Future<bool> mcpServerEnabled() async => _mcpServerEnabled;
  @override
  Future<void> setMcpServerEnabled(bool value) async =>
      _mcpServerEnabled = value;
  int _mcpServerPort = defaultMcpServerPort;
  @override
  Future<int> mcpServerPort() async => _mcpServerPort;
  @override
  Future<void> setMcpServerPort(int port) async => _mcpServerPort = port;
  String _dialThemeFinish = defaultDialThemeFinish;
  @override
  Future<String> dialThemeFinish() async => _dialThemeFinish;
  @override
  Future<void> setDialThemeFinish(String finish) async =>
      _dialThemeFinish = finish;
  bool _dialAutoDayNight = false;
  @override
  Future<bool> dialAutoDayNight() async => _dialAutoDayNight;
  @override
  Future<void> setDialAutoDayNight(bool value) async =>
      _dialAutoDayNight = value;
  int _photoFrameIntervalSeconds = defaultPhotoFrameIntervalSeconds;
  @override
  Future<int> photoFrameIntervalSeconds() async => _photoFrameIntervalSeconds;
  @override
  Future<void> setPhotoFrameIntervalSeconds(int seconds) async =>
      _photoFrameIntervalSeconds = seconds;
  String _photoFrameTransition = defaultPhotoFrameTransition;
  @override
  Future<String> photoFrameTransition() async => _photoFrameTransition;
  @override
  Future<void> setPhotoFrameTransition(String transition) async =>
      _photoFrameTransition = transition;
  bool _photoFrameShuffle = defaultPhotoFrameShuffle;
  @override
  Future<bool> photoFrameShuffle() async => _photoFrameShuffle;
  @override
  Future<void> setPhotoFrameShuffle(bool value) async =>
      _photoFrameShuffle = value;
  String _photoFrameFillMode = defaultPhotoFrameFillMode;
  @override
  Future<String> photoFrameFillMode() async => _photoFrameFillMode;
  @override
  Future<void> setPhotoFrameFillMode(String mode) async =>
      _photoFrameFillMode = mode;
  String _homeAssistantScreensaverWebhookUrl =
      defaultHomeAssistantScreensaverWebhookUrl;
  @override
  Future<String> homeAssistantScreensaverWebhookUrl() async =>
      _homeAssistantScreensaverWebhookUrl;
  @override
  Future<void> setHomeAssistantScreensaverWebhookUrl(String url) async =>
      _homeAssistantScreensaverWebhookUrl = url;
}
