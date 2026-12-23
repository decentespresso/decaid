import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_js/quickjs/ffi.dart';
import 'package:reaprime/src/services/android_updater.dart';
import 'package:reaprime/src/settings/charging_mode.dart';
import 'package:reaprime/src/settings/feature_flags.dart';
import 'package:reaprime/src/settings/gateway_mode.dart';
import 'package:reaprime/src/settings/scale_power_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract class SettingsService {
  Future<ThemeMode> themeMode();
  Future<void> updateThemeMode(ThemeMode theme);
  Future<GatewayMode> gatewayMode();
  Future<void> updateGatewayMode(GatewayMode mode);
  Future<String> logLevel();
  Future<void> updateLogLevel(String newLogLevel);
  Future<Set<SimulatedDevicesTypes>> simulateDevices();
  Future<void> setSimulatedDevices(Set<SimulatedDevicesTypes> value);
  Future<double> weightFlowMultiplier();
  Future<void> setWeightFlowMultiplier(double value);
  Future<double> volumeFlowMultiplier();
  Future<void> setVolumeFlowMultiplier(double value);
  Future<double> hotWaterFlowMultiplier();
  Future<void> setHotWaterFlowMultiplier(double value);
  Future<ScalePowerMode> scalePowerMode();
  Future<void> setScalePowerMode(ScalePowerMode mode);
  Future<bool> blockOnNoScale();
  Future<void> setBlockOnNoScale(bool value);
  Future<bool> blockTareDuringShot();
  Future<void> setBlockTareDuringShot(bool value);
  Future<bool> stopHotWaterAtWeight();
  Future<void> setStopHotWaterAtWeight(bool value);
  Future<String?> preferredMachineId();
  Future<void> setPreferredMachineId(String? machineId);
  Future<String?> preferredScaleId();
  Future<void> setPreferredScaleId(String? scaleId);
  Future<String?> preferredGrinderDeviceId();
  Future<void> setPreferredGrinderDeviceId(String? deviceId);
  Future<String> defaultSkinId();
  Future<String?> persistedDefaultSkinId();
  Future<void> setDefaultSkinId(String skinId);
  Future<bool> requireExtensionManagementAuthorization();
  Future<void> setRequireExtensionManagementAuthorization(bool value);
  Future<bool> automaticUpdateCheck();
  Future<void> setAutomaticUpdateCheck(bool value);
  Future<List<String>> allowedHostNames();
  Future<void> setAllowedHostNames(List<String> names);
  Future<UpdateChannel> updateChannel();
  Future<void> setUpdateChannel(UpdateChannel channel);
  Future<DateTime?> lastUpdateCheckTime();
  Future<void> setLastUpdateCheckTime(DateTime time);
  Future<bool> telemetryConsent();
  Future<void> setTelemetryConsent(bool value);
  Future<bool> telemetryPromptShown();
  Future<void> setTelemetryPromptShown(bool value);
  Future<bool> telemetryConsentDialogShown();
  Future<void> setTelemetryConsentDialogShown(bool value);
  Future<String?> skippedVersion();
  Future<void> setSkippedVersion(String? version);
  Future<ChargingMode> chargingMode();
  Future<void> setChargingMode(ChargingMode mode);
  Future<bool> nightModeEnabled();
  Future<void> setNightModeEnabled(bool value);
  Future<int> nightModeSleepTime();
  Future<void> setNightModeSleepTime(int minutes);
  Future<int> nightModeMorningTime();
  Future<void> setNightModeMorningTime(int minutes);
  Future<bool> userPresenceEnabled();
  Future<void> setUserPresenceEnabled(bool value);
  Future<int> sleepTimeoutMinutes();
  Future<void> setSleepTimeoutMinutes(int value);
  Future<String> wakeSchedules();
  Future<void> setWakeSchedules(String json);
  Future<String> rememberedDevices();
  Future<void> setRememberedDevices(String json);
  Future<bool> lowBatteryBrightnessLimit();
  Future<void> setLowBatteryBrightnessLimit(bool value);
  Future<bool> keepAwake();
  Future<void> setKeepAwake(bool value);
  Future<bool> onboardingCompleted();
  Future<void> setOnboardingCompleted(bool value);
  Future<bool> onboardingReplayRequested();
  Future<void> setOnboardingReplayRequested(bool value);
  Future<bool> accountStepSeen();
  Future<void> setAccountStepSeen(bool value);
  Future<bool> shotUploadStepSeen();
  Future<void> setShotUploadStepSeen(bool value);
  Future<bool> shotUploadOptIn();
  Future<void> setShotUploadOptIn(bool value);
  Future<void> clearShotUploadOptIn();
  Future<bool?> shotUploadPendingDecision();
  Future<void> setShotUploadDecision(bool value);
  Future<void> clearShotUploadPendingDecision();
  Future<bool?> shotUploadRecordedAnswer();
  Future<bool> androidWarningDismissed();
  Future<void> setAndroidWarningDismissed(bool value);
  Future<bool> showSkinExitInstructions();
  Future<void> setShowSkinExitInstructions(bool value);
  Future<bool> enableSimulatedWebViews();
  Future<void> setEnableSimulatedWebViews(bool value);
  Future<bool> mockDe1GhcPresent();
  Future<void> setMockDe1GhcPresent(bool value);

  Future<bool?> featureFlag(FeatureFlag flag);
  Future<void> setFeatureFlag(FeatureFlag flag, bool value);

  Future<bool> tabletNativeUiEnabled() async => false;
  Future<void> setTabletNativeUiEnabled(bool value) async {}
  Future<bool> leanModeEnabled() async => false;
  Future<void> setLeanModeEnabled(bool value) async {}
  Future<Set<String>> leanModePluginIds() async => const {};
  Future<void> setLeanModePluginIds(Set<String> ids) async {}
  Future<String?> pendingWorkflowRestore() async => null;
  Future<void> setPendingWorkflowRestore(String? json) async {}
  Future<bool> mcpServerEnabled() async => false;
  Future<void> setMcpServerEnabled(bool value) async {}
  Future<int> mcpServerPort() async => defaultMcpServerPort;
  Future<void> setMcpServerPort(int port) async {}
  Future<String> dialThemeFinish() async => defaultDialThemeFinish;
  Future<void> setDialThemeFinish(String finish) async {}
  Future<bool> dialAutoDayNight() async => false;
  Future<void> setDialAutoDayNight(bool value) async {}
  Future<int> photoFrameIntervalSeconds() async =>
      defaultPhotoFrameIntervalSeconds;
  Future<void> setPhotoFrameIntervalSeconds(int seconds) async {}
  Future<String> photoFrameTransition() async => defaultPhotoFrameTransition;
  Future<void> setPhotoFrameTransition(String transition) async {}
  Future<bool> photoFrameShuffle() async => defaultPhotoFrameShuffle;
  Future<void> setPhotoFrameShuffle(bool value) async {}
  Future<String> photoFrameFillMode() async => defaultPhotoFrameFillMode;
  Future<void> setPhotoFrameFillMode(String mode) async {}
  Future<bool> photoFrameWeatherEnabled() async =>
      defaultPhotoFrameWeatherEnabled;
  Future<void> setPhotoFrameWeatherEnabled(bool enabled) async {}
  Future<String> homeAssistantScreensaverWebhookUrl() async =>
      defaultHomeAssistantScreensaverWebhookUrl;
  Future<void> setHomeAssistantScreensaverWebhookUrl(String url) async {}
}

const int defaultMcpServerPort = 8765;
const int minMcpServerPort = 1024;
const int maxMcpServerPort = 65535;
const String defaultDialThemeFinish = 'dark_glass';
const Set<String> dialThemeFinishes = {
  'current',
  'white_glass',
  'dark_glass',
  'frosted',
};
const int defaultPhotoFrameIntervalSeconds = 20;
const int minPhotoFrameIntervalSeconds = 5;
const int maxPhotoFrameIntervalSeconds = 600;
const List<int> photoFrameIntervalPresets = [10, 20, 30, 60, 120, 300];
const String defaultPhotoFrameTransition = 'all';
const Set<String> photoFrameTransitions = {
  'all',
  'crossfade',
  'kenBurns',
  'dipToBlack',
  'smoothSlide',
  'zoomDissolve',
  'cardCover',
};
const bool defaultPhotoFrameShuffle = true;
const String defaultPhotoFrameFillMode = 'fill';
const Set<String> photoFrameFillModes = {'fill', 'fit'};
const bool defaultPhotoFrameWeatherEnabled = true;
const String defaultHomeAssistantScreensaverWebhookUrl =
    'http://homeassistant.local:8123/api/webhook/decaid_coffee_bar_screensaver';

abstract class LegacySelectedSkinLookup {
  Future<String?> selectedSkinId();
}

class SharedPrefsLegacySelectedSkinLookup implements LegacySelectedSkinLookup {
  static const String key = 'selected_webui_skin_id';

  @override
  Future<String?> selectedSkinId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }
}

class SharedPreferencesSettingsService extends SettingsService {
  final prefs = SharedPreferencesAsync();

  @override
  Future<ThemeMode> themeMode() async {
    final stored =
        await prefs.getString(SettingsKeys.themeMode.name) ??
        ThemeMode.system.name;
    return ThemeMode.values.firstWhere((e) => e.name == stored);
  }

  @override
  Future<void> updateThemeMode(ThemeMode theme) async {
    await prefs.setString(SettingsKeys.themeMode.name, theme.name);
  }

  @override
  Future<GatewayMode> gatewayMode() async {
    return GatewayModeFromString.fromString(
          await prefs.getString(SettingsKeys.gatewayMode.name) ??
              GatewayMode.disabled.name,
        ) ??
        GatewayMode.disabled;
  }

  @override
  Future<void> updateGatewayMode(GatewayMode mode) async {
    await prefs.setString(SettingsKeys.gatewayMode.name, mode.name);
  }

  @override
  Future<String> logLevel() async {
    return await prefs.getString(SettingsKeys.logLevel.name) ?? "INFO";
  }

  @override
  Future<void> updateLogLevel(String newLogLevel) async {
    await prefs.setString(SettingsKeys.logLevel.name, newLogLevel);
  }

  @override
  Future<Set<SimulatedDevicesTypes>> simulateDevices() async {
    try {
      final list = await prefs.getStringList(SettingsKeys.simulateDevices.name);
      if (list == null) {
        return Set.identity();
      }
      return Set.from(
        list.map((e) => SimulatedDevicesTypesFromString.fromString(e)),
      );
    } catch (_) {
      return Set.identity();
    }
  }

  @override
  Future<void> setSimulatedDevices(Set<SimulatedDevicesTypes> value) async {
    await prefs.setStringList(
      SettingsKeys.simulateDevices.name,
      value.map((e) => e.name).toList(),
    );
  }

  @override
  Future<double> weightFlowMultiplier() async {
    return await prefs.getDouble(SettingsKeys.weightFlowMultiplier.name) ?? 1.0;
  }

  @override
  Future<void> setWeightFlowMultiplier(double value) async {
    await prefs.setDouble(SettingsKeys.weightFlowMultiplier.name, value);
  }

  @override
  Future<double> volumeFlowMultiplier() async {
    return await prefs.getDouble(SettingsKeys.volumeFlowMultiplier.name) ?? 0.3;
  }

  @override
  Future<void> setVolumeFlowMultiplier(double value) async {
    await prefs.setDouble(SettingsKeys.volumeFlowMultiplier.name, value);
  }

  @override
  Future<double> hotWaterFlowMultiplier() async {
    return await prefs.getDouble(SettingsKeys.hotWaterFlowMultiplier.name) ??
        0.3;
  }

  @override
  Future<void> setHotWaterFlowMultiplier(double value) async {
    await prefs.setDouble(SettingsKeys.hotWaterFlowMultiplier.name, value);
  }

  @override
  Future<ScalePowerMode> scalePowerMode() async {
    return ScalePowerModeFromString.fromString(
          await prefs.getString(SettingsKeys.scalePowerMode.name) ??
              ScalePowerMode.disconnect.name,
        ) ??
        ScalePowerMode.disconnect;
  }

  @override
  Future<bool> blockOnNoScale() async {
    return await prefs.getBool(SettingsKeys.blockOnNoScale.name) ?? false;
  }

  @override
  Future<void> setBlockOnNoScale(bool value) async {
    return await prefs.setBool(SettingsKeys.blockOnNoScale.name, value);
  }

  @override
  Future<bool> blockTareDuringShot() async {
    return await prefs.getBool(SettingsKeys.blockTareDuringShot.name) ?? false;
  }

  @override
  Future<void> setBlockTareDuringShot(bool value) async {
    return await prefs.setBool(SettingsKeys.blockTareDuringShot.name, value);
  }

  @override
  Future<bool> stopHotWaterAtWeight() async {
    return await prefs.getBool(SettingsKeys.stopHotWaterAtWeight.name) ?? true;
  }

  @override
  Future<void> setStopHotWaterAtWeight(bool value) async {
    return await prefs.setBool(SettingsKeys.stopHotWaterAtWeight.name, value);
  }

  @override
  Future<void> setScalePowerMode(ScalePowerMode mode) async {
    await prefs.setString(SettingsKeys.scalePowerMode.name, mode.name);
  }

  @override
  Future<String?> preferredMachineId() async {
    return await prefs.getString(SettingsKeys.preferredMachineId.name);
  }

  @override
  Future<void> setPreferredMachineId(String? machineId) async {
    if (machineId == null) {
      await prefs.remove(SettingsKeys.preferredMachineId.name);
    } else {
      await prefs.setString(SettingsKeys.preferredMachineId.name, machineId);
    }
  }

  @override
  Future<String?> preferredScaleId() async {
    return await prefs.getString(SettingsKeys.preferredScaleId.name);
  }

  @override
  Future<void> setPreferredScaleId(String? scaleId) async {
    if (scaleId == null) {
      await prefs.remove(SettingsKeys.preferredScaleId.name);
    } else {
      await prefs.setString(SettingsKeys.preferredScaleId.name, scaleId);
    }
  }

  @override
  Future<String?> preferredGrinderDeviceId() async {
    return await prefs.getString(SettingsKeys.preferredGrinderDeviceId.name);
  }

  @override
  Future<void> setPreferredGrinderDeviceId(String? deviceId) async {
    if (deviceId == null) {
      await prefs.remove(SettingsKeys.preferredGrinderDeviceId.name);
    } else {
      await prefs.setString(
        SettingsKeys.preferredGrinderDeviceId.name,
        deviceId,
      );
    }
  }

  @override
  Future<String> defaultSkinId() async {
    final stored = await prefs.getString(SettingsKeys.defaultSkinId.name);
    if (stored == 'streamline_project-main') {
      await prefs.setString(SettingsKeys.defaultSkinId.name, 'streamline.js');
      return 'streamline.js';
    }
    return stored ?? 'streamline.js';
  }

  @override
  Future<String?> persistedDefaultSkinId() async {
    return await prefs.getString(SettingsKeys.defaultSkinId.name);
  }

  @override
  Future<void> setDefaultSkinId(String skinId) async {
    await prefs.setString(SettingsKeys.defaultSkinId.name, skinId);
  }

  @override
  Future<bool> automaticUpdateCheck() async {
    return await prefs.getBool(SettingsKeys.automaticUpdateCheck.name) ?? true;
  }

  @override
  Future<void> setAutomaticUpdateCheck(bool value) async {
    await prefs.setBool(SettingsKeys.automaticUpdateCheck.name, value);
  }

  @override
  Future<List<String>> allowedHostNames() async =>
      await prefs.getStringList(SettingsKeys.allowedHostNames.name) ?? const [];

  @override
  Future<void> setAllowedHostNames(List<String> names) async {
    await prefs.setStringList(SettingsKeys.allowedHostNames.name, names);
  }

  @override
  Future<bool> requireExtensionManagementAuthorization() async {
    return await prefs.getBool(
          SettingsKeys.requireExtensionManagementAuthorization.name,
        ) ??
        false;
  }

  @override
  Future<void> setRequireExtensionManagementAuthorization(bool value) async {
    await prefs.setBool(
      SettingsKeys.requireExtensionManagementAuthorization.name,
      value,
    );
  }

  @override
  Future<UpdateChannel> updateChannel() async {
    final stored = await prefs.getString(SettingsKeys.updateChannel.name);
    return UpdateChannel.values.firstWhere(
      (channel) => channel.name == stored,
      orElse: () => UpdateChannel.stable,
    );
  }

  @override
  Future<void> setUpdateChannel(UpdateChannel channel) async {
    await prefs.setString(SettingsKeys.updateChannel.name, channel.name);
  }

  @override
  Future<DateTime?> lastUpdateCheckTime() async {
    final timestamp = await prefs.getInt(SettingsKeys.lastUpdateCheckTime.name);
    return timestamp != null
        ? DateTime.fromMillisecondsSinceEpoch(timestamp)
        : null;
  }

  @override
  Future<void> setLastUpdateCheckTime(DateTime time) async {
    await prefs.setInt(
      SettingsKeys.lastUpdateCheckTime.name,
      time.millisecondsSinceEpoch,
    );
  }

  @override
  Future<bool> telemetryConsent() async {
    return await prefs.getBool(SettingsKeys.telemetryConsent.name) ?? false;
  }

  @override
  Future<void> setTelemetryConsent(bool value) async {
    await prefs.setBool(SettingsKeys.telemetryConsent.name, value);
  }

  @override
  Future<bool> telemetryPromptShown() async {
    return await prefs.getBool(SettingsKeys.telemetryPromptShown.name) ?? false;
  }

  @override
  Future<void> setTelemetryPromptShown(bool value) async {
    await prefs.setBool(SettingsKeys.telemetryPromptShown.name, value);
  }

  @override
  Future<bool> telemetryConsentDialogShown() async {
    return await prefs.getBool(SettingsKeys.telemetryConsentDialogShown.name) ??
        false;
  }

  @override
  Future<void> setTelemetryConsentDialogShown(bool value) async {
    await prefs.setBool(SettingsKeys.telemetryConsentDialogShown.name, value);
  }

  @override
  Future<String?> skippedVersion() async {
    return await prefs.getString(SettingsKeys.skippedVersion.name);
  }

  @override
  Future<void> setSkippedVersion(String? version) async {
    if (version == null) {
      await prefs.remove(SettingsKeys.skippedVersion.name);
    } else {
      await prefs.setString(SettingsKeys.skippedVersion.name, version);
    }
  }

  @override
  Future<ChargingMode> chargingMode() async {
    return ChargingModeFromString.fromString(
          await prefs.getString(SettingsKeys.chargingMode.name) ??
              ChargingMode.disabled.name,
        ) ??
        ChargingMode.disabled;
  }

  @override
  Future<void> setChargingMode(ChargingMode mode) async {
    await prefs.setString(SettingsKeys.chargingMode.name, mode.name);
  }

  @override
  Future<bool> nightModeEnabled() async {
    return await prefs.getBool(SettingsKeys.nightModeEnabled.name) ?? false;
  }

  @override
  Future<void> setNightModeEnabled(bool value) async {
    await prefs.setBool(SettingsKeys.nightModeEnabled.name, value);
  }

  @override
  Future<int> nightModeSleepTime() async {
    return await prefs.getInt(SettingsKeys.nightModeSleepTime.name) ?? 1320;
  }

  @override
  Future<void> setNightModeSleepTime(int minutes) async {
    await prefs.setInt(SettingsKeys.nightModeSleepTime.name, minutes);
  }

  @override
  Future<int> nightModeMorningTime() async {
    return await prefs.getInt(SettingsKeys.nightModeMorningTime.name) ?? 420;
  }

  @override
  Future<void> setNightModeMorningTime(int minutes) async {
    await prefs.setInt(SettingsKeys.nightModeMorningTime.name, minutes);
  }

  @override
  Future<bool> userPresenceEnabled() async {
    return await prefs.getBool(SettingsKeys.userPresenceEnabled.name) ?? true;
  }

  @override
  Future<void> setUserPresenceEnabled(bool value) async {
    await prefs.setBool(SettingsKeys.userPresenceEnabled.name, value);
  }

  @override
  Future<int> sleepTimeoutMinutes() async {
    return await prefs.getInt(SettingsKeys.sleepTimeoutMinutes.name) ?? 30;
  }

  @override
  Future<void> setSleepTimeoutMinutes(int value) async {
    await prefs.setInt(SettingsKeys.sleepTimeoutMinutes.name, value);
  }

  @override
  Future<String> wakeSchedules() async {
    return await prefs.getString(SettingsKeys.wakeSchedules.name) ?? '[]';
  }

  @override
  Future<String> rememberedDevices() async {
    return await prefs.getString(SettingsKeys.rememberedDevices.name) ?? '[]';
  }

  @override
  Future<void> setRememberedDevices(String json) async {
    await prefs.setString(SettingsKeys.rememberedDevices.name, json);
  }

  @override
  Future<void> setWakeSchedules(String json) async {
    await prefs.setString(SettingsKeys.wakeSchedules.name, json);
  }

  @override
  Future<bool> lowBatteryBrightnessLimit() async {
    return await prefs.getBool(SettingsKeys.lowBatteryBrightnessLimit.name) ??
        true;
  }

  @override
  Future<void> setLowBatteryBrightnessLimit(bool value) async {
    await prefs.setBool(SettingsKeys.lowBatteryBrightnessLimit.name, value);
  }

  @override
  Future<bool> keepAwake() async {
    return await prefs.getBool(SettingsKeys.keepAwake.name) ?? true;
  }

  @override
  Future<void> setKeepAwake(bool value) async {
    await prefs.setBool(SettingsKeys.keepAwake.name, value);
  }

  @override
  Future<bool> onboardingCompleted() async {
    return await prefs.getBool(SettingsKeys.onboardingCompleted.name) ?? false;
  }

  @override
  Future<void> setOnboardingCompleted(bool value) async {
    await prefs.setBool(SettingsKeys.onboardingCompleted.name, value);
  }

  @override
  Future<bool> onboardingReplayRequested() async {
    return await prefs.getBool(SettingsKeys.onboardingReplayRequested.name) ??
        false;
  }

  @override
  Future<void> setOnboardingReplayRequested(bool value) async {
    await prefs.setBool(SettingsKeys.onboardingReplayRequested.name, value);
  }

  @override
  Future<bool> shotUploadStepSeen() async {
    final decision = await _readShotUploadDecision();
    if (decision case final record? when record['seen'] is bool) {
      return record['seen'] as bool;
    }
    return await prefs.getBool(SettingsKeys.shotUploadStepSeen.name) ?? false;
  }

  @override
  Future<void> setShotUploadStepSeen(bool value) async {
    final decision = await _readShotUploadDecision();
    if (decision != null) {
      await prefs.setString(
        SettingsKeys.shotUploadDecision.name,
        jsonEncode({...decision, 'seen': value}),
      );
      return;
    }
    await prefs.setBool(SettingsKeys.shotUploadStepSeen.name, value);
  }

  @override
  Future<bool> shotUploadOptIn() async {
    return await prefs.getBool(SettingsKeys.shotUploadOptIn.name) ?? false;
  }

  @override
  Future<void> setShotUploadOptIn(bool value) async {
    await prefs.setBool(SettingsKeys.shotUploadOptIn.name, value);
  }

  @override
  Future<void> clearShotUploadOptIn() async {
    await prefs.remove(SettingsKeys.shotUploadOptIn.name);
  }

  @override
  Future<bool?> shotUploadPendingDecision() async {
    final decision = await _readShotUploadDecision();
    final record = decision;
    if (record?['pending'] != true || record?['answer'] is! bool) {
      return null;
    }
    return record!['answer'] as bool;
  }

  @override
  Future<void> setShotUploadDecision(bool value) async {
    await prefs.setString(
      SettingsKeys.shotUploadDecision.name,
      jsonEncode({'answer': value, 'pending': true, 'seen': true}),
    );
  }

  @override
  Future<void> clearShotUploadPendingDecision() async {
    final decision = await _readShotUploadDecision();
    if (decision == null) return;
    await prefs.setString(
      SettingsKeys.shotUploadDecision.name,
      jsonEncode({...decision, 'pending': false, 'seen': true}),
    );
  }

  @override
  Future<bool?> shotUploadRecordedAnswer() async {
    final answer = (await _readShotUploadDecision())?['answer'];
    return answer is bool ? answer : null;
  }

  Future<Map<String, dynamic>?> _readShotUploadDecision() async {
    final raw = await prefs.getString(SettingsKeys.shotUploadDecision.name);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> accountStepSeen() async {
    return await prefs.getBool(SettingsKeys.accountStepSeen.name) ?? false;
  }

  @override
  Future<void> setAccountStepSeen(bool value) async {
    await prefs.setBool(SettingsKeys.accountStepSeen.name, value);
  }

  @override
  Future<bool> androidWarningDismissed() async {
    return await prefs.getBool(SettingsKeys.androidWarningDismissed.name) ??
        false;
  }

  @override
  Future<void> setAndroidWarningDismissed(bool value) async {
    await prefs.setBool(SettingsKeys.androidWarningDismissed.name, value);
  }

  @override
  Future<bool> showSkinExitInstructions() async {
    return await prefs.getBool(SettingsKeys.showSkinExitInstructions.name) ??
        true;
  }

  @override
  Future<void> setShowSkinExitInstructions(bool value) async {
    await prefs.setBool(SettingsKeys.showSkinExitInstructions.name, value);
  }

  @override
  Future<bool> enableSimulatedWebViews() async {
    return await prefs.getBool(SettingsKeys.enableSimulatedWebViews.name) ??
        false;
  }

  @override
  Future<void> setEnableSimulatedWebViews(bool value) async {
    await prefs.setBool(SettingsKeys.enableSimulatedWebViews.name, value);
  }

  @override
  Future<bool> mockDe1GhcPresent() async {
    return await prefs.getBool(SettingsKeys.mockDe1GhcPresent.name) ??
        const bool.fromEnvironment('MOCK_DE1_GHC');
  }

  @override
  Future<void> setMockDe1GhcPresent(bool value) async {
    await prefs.setBool(SettingsKeys.mockDe1GhcPresent.name, value);
  }

  static const _featureFlagPrefix = 'featureFlag';

  @override
  Future<bool?> featureFlag(FeatureFlag flag) async {
    return await prefs.getBool('$_featureFlagPrefix.${flag.name}');
  }

  @override
  Future<void> setFeatureFlag(FeatureFlag flag, bool value) async {
    await prefs.setBool('$_featureFlagPrefix.${flag.name}', value);
  }

  @override
  Future<bool> tabletNativeUiEnabled() async {
    return await prefs.getBool(SettingsKeys.tabletNativeUiEnabled.name) ??
        Platform.isAndroid;
  }

  @override
  Future<void> setTabletNativeUiEnabled(bool value) async {
    await prefs.setBool(SettingsKeys.tabletNativeUiEnabled.name, value);
  }

  @override
  Future<bool> leanModeEnabled() async {
    return await prefs.getBool(SettingsKeys.leanModeEnabled.name) ??
        Platform.isAndroid;
  }

  @override
  Future<void> setLeanModeEnabled(bool value) async {
    await prefs.setBool(SettingsKeys.leanModeEnabled.name, value);
  }

  @override
  Future<Set<String>> leanModePluginIds() async {
    final ids = await prefs.getStringList(SettingsKeys.leanModePluginIds.name);
    return {...?ids};
  }

  @override
  Future<void> setLeanModePluginIds(Set<String> ids) async {
    await prefs.setStringList(
      SettingsKeys.leanModePluginIds.name,
      ids.toList()..sort(),
    );
  }

  @override
  Future<String?> pendingWorkflowRestore() =>
      prefs.getString(SettingsKeys.pendingWorkflowRestore.name);

  @override
  Future<void> setPendingWorkflowRestore(String? json) => json == null
      ? prefs.remove(SettingsKeys.pendingWorkflowRestore.name)
      : prefs.setString(SettingsKeys.pendingWorkflowRestore.name, json);

  @override
  Future<bool> mcpServerEnabled() async {
    return await prefs.getBool(SettingsKeys.mcpServerEnabled.name) ?? true;
  }

  @override
  Future<void> setMcpServerEnabled(bool value) async {
    await prefs.setBool(SettingsKeys.mcpServerEnabled.name, value);
  }

  @override
  Future<int> mcpServerPort() async {
    return await prefs.getInt(SettingsKeys.mcpServerPort.name) ??
        defaultMcpServerPort;
  }

  @override
  Future<void> setMcpServerPort(int port) async {
    await prefs.setInt(SettingsKeys.mcpServerPort.name, port);
  }

  @override
  Future<String> dialThemeFinish() async {
    return await prefs.getString(SettingsKeys.dialThemeFinish.name) ??
        defaultDialThemeFinish;
  }

  @override
  Future<void> setDialThemeFinish(String finish) async {
    await prefs.setString(SettingsKeys.dialThemeFinish.name, finish);
  }

  @override
  Future<bool> dialAutoDayNight() async {
    return await prefs.getBool(SettingsKeys.dialAutoDayNight.name) ?? false;
  }

  @override
  Future<void> setDialAutoDayNight(bool value) async {
    await prefs.setBool(SettingsKeys.dialAutoDayNight.name, value);
  }

  @override
  Future<int> photoFrameIntervalSeconds() async {
    return await prefs.getInt(SettingsKeys.photoFrameIntervalSeconds.name) ??
        defaultPhotoFrameIntervalSeconds;
  }

  @override
  Future<void> setPhotoFrameIntervalSeconds(int seconds) async {
    await prefs.setInt(SettingsKeys.photoFrameIntervalSeconds.name, seconds);
  }

  @override
  Future<String> photoFrameTransition() async {
    return await prefs.getString(SettingsKeys.photoFrameTransition.name) ??
        defaultPhotoFrameTransition;
  }

  @override
  Future<void> setPhotoFrameTransition(String transition) async {
    await prefs.setString(SettingsKeys.photoFrameTransition.name, transition);
  }

  @override
  Future<bool> photoFrameShuffle() async {
    return await prefs.getBool(SettingsKeys.photoFrameShuffle.name) ??
        defaultPhotoFrameShuffle;
  }

  @override
  Future<void> setPhotoFrameShuffle(bool value) async {
    await prefs.setBool(SettingsKeys.photoFrameShuffle.name, value);
  }

  @override
  Future<String> photoFrameFillMode() async {
    return await prefs.getString(SettingsKeys.photoFrameFillMode.name) ??
        defaultPhotoFrameFillMode;
  }

  @override
  Future<void> setPhotoFrameFillMode(String mode) async {
    await prefs.setString(SettingsKeys.photoFrameFillMode.name, mode);
  }

  @override
  Future<bool> photoFrameWeatherEnabled() async {
    return await prefs.getBool(SettingsKeys.photoFrameWeatherEnabled.name) ??
        defaultPhotoFrameWeatherEnabled;
  }

  @override
  Future<void> setPhotoFrameWeatherEnabled(bool enabled) async {
    await prefs.setBool(SettingsKeys.photoFrameWeatherEnabled.name, enabled);
  }

  @override
  Future<String> homeAssistantScreensaverWebhookUrl() async {
    return await prefs.getString(
          SettingsKeys.homeAssistantScreensaverWebhookUrl.name,
        ) ??
        defaultHomeAssistantScreensaverWebhookUrl;
  }

  @override
  Future<void> setHomeAssistantScreensaverWebhookUrl(String url) async {
    await prefs.setString(
      SettingsKeys.homeAssistantScreensaverWebhookUrl.name,
      url,
    );
  }
}

enum SettingsKeys {
  themeMode,
  gatewayMode,
  logLevel,
  simulateDevices,
  weightFlowMultiplier,
  volumeFlowMultiplier,
  hotWaterFlowMultiplier,
  scalePowerMode,
  blockOnNoScale,
  blockTareDuringShot,
  stopHotWaterAtWeight,
  preferredMachineId,
  preferredScaleId,
  preferredGrinderDeviceId,
  defaultSkinId,
  automaticUpdateCheck,
  updateChannel,
  lastUpdateCheckTime,
  telemetryConsent,
  telemetryPromptShown,
  telemetryConsentDialogShown,
  skippedVersion,
  chargingMode,
  nightModeEnabled,
  nightModeSleepTime,
  nightModeMorningTime,
  userPresenceEnabled,
  sleepTimeoutMinutes,
  wakeSchedules,
  rememberedDevices,
  lowBatteryBrightnessLimit,
  keepAwake,
  onboardingCompleted,
  onboardingReplayRequested,
  accountStepSeen,
  shotUploadStepSeen,
  shotUploadOptIn,
  shotUploadDecision,
  androidWarningDismissed,
  showSkinExitInstructions,
  enableSimulatedWebViews,
  mockDe1GhcPresent,
  requireExtensionManagementAuthorization,
  allowedHostNames,
  tabletNativeUiEnabled,
  leanModeEnabled,
  leanModePluginIds,
  pendingWorkflowRestore,
  mcpServerEnabled,
  mcpServerPort,
  dialThemeFinish,
  dialAutoDayNight,
  photoFrameIntervalSeconds,
  photoFrameTransition,
  photoFrameShuffle,
  photoFrameFillMode,
  photoFrameWeatherEnabled,
  homeAssistantScreensaverWebhookUrl,
}

enum SimulatedDevicesTypes { machine, scale, sensor, bengle, replay }

extension SimulatedDevicesTypesFromString on SimulatedDevicesTypes {
  static SimulatedDevicesTypes? fromString(String value) {
    return SimulatedDevicesTypes.values.firstWhereOrNull(
      (e) => e.name == value,
    );
  }
}
