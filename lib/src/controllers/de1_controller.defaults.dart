part of 'de1_controller.dart';

extension Defaults on De1Controller {
  Future<void> _setDe1DefaultsFor(
    De1Interface device,
    bool Function() stillCurrent,
  ) async {
    final saved = await _machineSettings.read(_machineSettingsIdentity(device));
    final savedRefill = saved?.refillKitSetting;
    if (!stillCurrent()) return;
    await device.setFanThreshhold(saved?.fanThreshold ?? 55);
    if (!stillCurrent()) return;
    if (savedRefill != null) {
      await device.setRefillKitSettings(savedRefill);
      if (!stillCurrent()) return;
    }
    final savedRefillLevel = saved?.refillLevel;
    if (savedRefillLevel != null) {
      await device.setRefillLevel(savedRefillLevel);
      if (!stillCurrent()) return;
    }
    final steamWorkflow = defaultWorkflow;
    if (steamWorkflow != null) {
      final steamSettings = steamWorkflow.steamSettings;
      await _updateSteamSettingsFor(
        device,
        SteamFormSettings(
          steamEnabled: steamSettings.targetTemperature >= 135,
          targetTemp: steamSettings.targetTemperature,
          targetDuration: steamSettings.duration,
          targetFlow: steamSettings.flow,
        ),
        () =>
            stillCurrent() &&
            !_isImportedWorkflowGroupClaimedForStartup(
              _ImportedWorkflowGroup.steam,
              device,
            ),
      );
    }
    if (!stillCurrent()) return;

    final hotWaterWorkflow = defaultWorkflow;
    if (hotWaterWorkflow != null) {
      final hotWaterData = hotWaterWorkflow.hotWaterData;
      await _updateHotWaterSettingsFor(
        device,
        HotWaterFormSettings(
          targetTemperature: hotWaterData.targetTemperature,
          flow: hotWaterData.flow,
          volume: hotWaterData.volume,
          duration: hotWaterData.duration,
        ),
        () =>
            stillCurrent() &&
            !_isImportedWorkflowGroupClaimedForStartup(
              _ImportedWorkflowGroup.hotWater,
              device,
            ),
      );
    }
    if (!stillCurrent()) return;

    final rinseWorkflow = defaultWorkflow;
    if (rinseWorkflow != null) {
      await _updateFlushSettingsFor(
        device,
        rinseWorkflow.rinseData,
        () =>
            stillCurrent() &&
            !_isImportedWorkflowGroupClaimedForStartup(
              _ImportedWorkflowGroup.rinse,
              device,
            ),
      );
    }
  }

  Future<void> _updateSteamSettingsFor(
    De1Interface device,
    SteamFormSettings settings,
    bool Function() stillCurrent,
  ) async {
    if (!stillCurrent()) return;
    De1ShotSettings shotSettings = await _readShotSettings(device);
    if (!stillCurrent()) return;
    await device.setSteamFlow(settings.targetFlow);
    if (!stillCurrent()) return;
    await device.updateShotSettings(
      shotSettings.copyWith(
        targetSteamTemp: settings.steamEnabled ? settings.targetTemp : 0,
        targetSteamDuration: settings.targetDuration,
      ),
    );
    if (!stillCurrent()) return;
    _steamDataController.add(
      SteamSettings(
        targetTemperature: settings.steamEnabled ? settings.targetTemp : 0,
        duration: settings.targetDuration,
        flow: settings.targetFlow,
      ),
    );
  }

  Future<void> _updateHotWaterSettingsFor(
    De1Interface device,
    HotWaterFormSettings settings,
    bool Function() stillCurrent,
  ) async {
    if (!stillCurrent()) return;
    await device.setHotWaterFlow(settings.flow);
    if (!stillCurrent()) return;
    De1ShotSettings shotSettings = await _readShotSettings(device);
    if (!stillCurrent()) return;
    await device.updateShotSettings(
      shotSettings.copyWith(
        targetHotWaterTemp: settings.targetTemperature,
        targetHotWaterVolume: settings.volume,
        targetHotWaterDuration: settings.duration,
      ),
    );
    if (!stillCurrent()) return;
    _hotWaterDataController.add(
      HotWaterData(
        targetTemperature: settings.targetTemperature,
        duration: settings.duration,
        volume: settings.volume,
        flow: settings.flow,
      ),
    );
  }

  Future<void> _updateFlushSettingsFor(
    De1Interface device,
    RinseData settings,
    bool Function() stillCurrent,
  ) async {
    if (!stillCurrent()) return;
    await device.setFlushTimeout(settings.duration.toDouble());
    if (!stillCurrent()) return;
    await device.setFlushFlow(settings.flow);
    if (!stillCurrent()) return;
    await device.setFlushTemperature(settings.targetTemperature.toDouble());
    if (!stillCurrent()) return;
    _rinseStream.add(settings);
  }

  Future<void> applySettingsDefaults(De1Interface device) async {
    final identity = _machineSettingsIdentity(device);
    await device.setFanThreshhold(55);

    await device.setHeaterIdleTemp(95);
    await device.setHeaterPhase1Flow(2.0);
    await device.setHeaterPhase2Flow(4.0);
    await device.setHeaterPhase2Timeout(4.0);

    await device.setRefillKitSettings(.auto);

    // Generic settings reset leaves flow calibration and the refill level
    // alone: both are managed by their own endpoints, so no A012 or water
    // levels packet is sent and neither machine value is read or modified.
    await device.setSteamPurgeMode(0);
    await _machineSettings.clearResetOverrides(identity);
  }
}
