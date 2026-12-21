part of 'de1_controller.dart';

enum _ImportedWorkflowGroup { steam, hotWater, rinse }

extension _ImportedWorkflowGroupDetails on _ImportedWorkflowGroup {
  String get queueKey => switch (this) {
    _ImportedWorkflowGroup.steam => 'workflow.steam',
    _ImportedWorkflowGroup.hotWater => 'workflow.hotWater',
    _ImportedWorkflowGroup.rinse => 'workflow.rinse',
  };

  String get logName => switch (this) {
    _ImportedWorkflowGroup.steam => 'steam',
    _ImportedWorkflowGroup.hotWater => 'hot water',
    _ImportedWorkflowGroup.rinse => 'rinse',
  };
}

sealed class _ImportedGroupPlan {
  const _ImportedGroupPlan();

  _ImportedWorkflowGroup get group;

  bool get isFinite;

  bool matchesWorkflow(Workflow workflow);
}

final class _SteamImportPlan extends _ImportedGroupPlan {
  const _SteamImportPlan(this.settings);

  final SteamFormSettings settings;

  @override
  _ImportedWorkflowGroup get group => _ImportedWorkflowGroup.steam;

  @override
  bool get isFinite => settings.targetFlow.isFinite;

  @override
  bool matchesWorkflow(Workflow workflow) {
    final steam = workflow.steamSettings;
    final targetTemp = steam.targetTemperature >= 135
        ? steam.targetTemperature
        : 0;
    final plannedTemp = settings.steamEnabled ? settings.targetTemp : 0;
    return targetTemp == plannedTemp &&
        steam.duration == settings.targetDuration &&
        steam.flow == settings.targetFlow;
  }
}

final class _HotWaterImportPlan extends _ImportedGroupPlan {
  const _HotWaterImportPlan(this.settings);

  final HotWaterFormSettings settings;

  @override
  _ImportedWorkflowGroup get group => _ImportedWorkflowGroup.hotWater;

  @override
  bool get isFinite => settings.flow.isFinite;

  @override
  bool matchesWorkflow(Workflow workflow) {
    final water = workflow.hotWaterData;
    return water.targetTemperature == settings.targetTemperature &&
        water.duration == settings.duration &&
        water.volume == settings.volume &&
        water.flow == settings.flow;
  }
}

final class _RinseImportPlan extends _ImportedGroupPlan {
  const _RinseImportPlan(this.rinse);

  final RinseData rinse;

  @override
  _ImportedWorkflowGroup get group => _ImportedWorkflowGroup.rinse;

  @override
  bool get isFinite => rinse.flow.isFinite;

  @override
  bool matchesWorkflow(Workflow workflow) =>
      workflow.rinseData.targetTemperature == rinse.targetTemperature &&
      workflow.rinseData.duration == rinse.duration &&
      workflow.rinseData.flow == rinse.flow;
}

bool _machineWireMatches(
  double actual,
  double planned,
  double Function(double) effective,
) => actual == planned || actual == effective(planned);

bool _machineShotSettingMatches(int actual, int planned) =>
    actual == planned || actual == effectiveWiredShotSettingByte(planned);

enum _ImportedGroupOutcome {
  settled,
  deferred,
  wait,
  restorationDeferred,
  invalidated,
  failed,
  nonFinite,
}

final class _ImportedWorkflowGroupBinding {
  _ImportedWorkflowGroupBinding({
    required this.version,
    required this.generation,
    required this.device,
    required this.nativeSessionGeneration,
    required this.nativeRecoveryStartIdentity,
  });

  final int version;
  final int generation;
  final De1Interface device;
  int? nativeSessionGeneration;
  final int? nativeRecoveryStartIdentity;
}

final class _ImportedGroupResult {
  const _ImportedGroupResult._(this.outcome, [this.plan]);

  const _ImportedGroupResult.settled(_ImportedGroupPlan plan)
    : this._(_ImportedGroupOutcome.settled, plan);
  const _ImportedGroupResult.deferred()
    : this._(_ImportedGroupOutcome.deferred);
  const _ImportedGroupResult.wait() : this._(_ImportedGroupOutcome.wait);
  const _ImportedGroupResult.restorationDeferred()
    : this._(_ImportedGroupOutcome.restorationDeferred);
  const _ImportedGroupResult.invalidated()
    : this._(_ImportedGroupOutcome.invalidated);
  const _ImportedGroupResult.failed() : this._(_ImportedGroupOutcome.failed);
  const _ImportedGroupResult.nonFinite()
    : this._(_ImportedGroupOutcome.nonFinite);

  final _ImportedGroupOutcome outcome;
  final _ImportedGroupPlan? plan;
}

final class ImportedWorkflowDispatchExclusion {
  ImportedWorkflowDispatchExclusion._(this._controller);

  final De1Controller _controller;
  final Set<_ImportedWorkflowGroup> _groups = {};
  bool _released = false;

  void protect(Workflow previousWorkflow, Workflow updatedWorkflow) {
    if (_released) return;
    final changed = _controller._changedImportedWorkflowGroups(
      previousWorkflow,
      updatedWorkflow,
    );
    final counts = _controller._importedWorkflowDispatchExclusionCounts;
    for (final group in changed) {
      if (!_groups.add(group)) continue;
      counts[group] = (counts[group] ?? 0) + 1;
    }
  }

  void release() {
    if (_released) return;
    _released = true;
    final counts = _controller._importedWorkflowDispatchExclusionCounts;
    for (final group in _groups) {
      final count = counts[group];
      if (count == null) continue;
      if (count <= 1) {
        counts.remove(group);
      } else {
        counts[group] = count - 1;
      }
    }
    _groups.clear();
    _controller._signalImportedWorkflowProgress();
  }
}

final class _ImportedWorkflowGroupDeferred implements Exception {
  const _ImportedWorkflowGroupDeferred();
}

final class _ImportedWorkflowInvalidated implements Exception {
  const _ImportedWorkflowInvalidated();
}

final class _ImportedWorkflowNonFinitePlan implements Exception {
  const _ImportedWorkflowNonFinitePlan();
}

void bindImportedWorkflowSync(
  WorkflowController workflowController,
  De1Controller de1Controller,
) {
  workflowController.addImportListener((commit) {
    de1Controller.defaultWorkflow = workflowController.currentWorkflow;
    unawaited(
      de1Controller.synchronizeImportedWorkflowSettings(
        previousWorkflow: commit.previousWorkflow,
        updatedWorkflow: commit.workflow,
        latestWorkflow: () => workflowController.currentWorkflow,
      ),
    );
  });
  de1Controller.defaultWorkflow = workflowController.currentWorkflow;
}

extension ImportedWorkflowSynchronization on De1Controller {
  ImportedWorkflowDispatchExclusion beginImportedWorkflowDispatchExclusion() =>
      ImportedWorkflowDispatchExclusion._(this);

  Future<void> synchronizeImportedWorkflowSettings({
    required Workflow previousWorkflow,
    required Workflow updatedWorkflow,
    required Workflow Function() latestWorkflow,
  }) {
    final changed = _changedImportedWorkflowGroups(
      previousWorkflow,
      updatedWorkflow,
    );
    if (changed.isEmpty) return Future<void>.value();
    final device = connectedDe1OrNull;
    if (device == null) {
      _log.fine(
        'Imported workflow settings stored offline; defaults apply on the '
        'next connection',
      );
      return Future<void>.value();
    }
    final generation = _connectionGeneration;
    if (_claimedImportedWorkflowGeneration != generation) {
      _claimedImportedWorkflowGroups.clear();
      _pendingImportedWorkflowGroups.clear();
      _importedWorkflowGroupBindings.clear();
      _claimedImportedWorkflowGeneration = generation;
    }
    final nativeSessionGeneration = _settledNativeTransportSessionFor(device);
    final nativeRecoveryStartIdentity = _settledNativeRecoveryStartIdentityFor(
      device,
    );
    _importedWorkflowLookup = latestWorkflow;
    _claimedImportedWorkflowGroups.addAll(changed);
    _pendingImportedWorkflowGroups.addAll(changed);
    for (final group in changed) {
      _importedWorkflowGroupBindings[group] = _ImportedWorkflowGroupBinding(
        version: ++_importedWorkflowGroupVersionCounter,
        generation: generation,
        device: device,
        nativeSessionGeneration: nativeSessionGeneration,
        nativeRecoveryStartIdentity: nativeRecoveryStartIdentity,
      );
    }
    _ensureImportedWorkflowObservation();
    _signalImportedWorkflowProgress();
    _startImportedWorkflowDrain();
    return _importedWorkflowDrain ?? Future<void>.value();
  }

  void _startImportedWorkflowDrain() {
    if (_importedWorkflowDrain != null) return;
    late final Future<void> drain;
    drain = _runImportedWorkflowDrain().whenComplete(() {
      if (identical(_importedWorkflowDrain, drain)) {
        _importedWorkflowDrain = null;
      }
      if (_pendingImportedWorkflowGroups.isNotEmpty &&
          connectedDe1OrNull != null) {
        _startImportedWorkflowDrain();
      } else if (_pendingImportedWorkflowGroups.isEmpty) {
        unawaited(_cancelImportedWorkflowObservation());
      }
    });
    _importedWorkflowDrain = drain;
  }

  void _ensureImportedWorkflowObservation() {
    final device = connectedDe1OrNull;
    if (device == null) return;
    final generation = _connectionGeneration;
    if (_importObservationSubscription == null ||
        _importObservationGeneration != generation ||
        !identical(_importObservationDevice, device)) {
      final previous = _importObservationSubscription;
      _importObservationSubscription = null;
      _importObservationGeneration = -1;
      _importObservationDevice = null;
      _latestMachineState = null;
      if (previous != null) unawaited(previous.cancel());
      _importObservationGeneration = generation;
      _importObservationDevice = device;
      _importObservationSubscription = device.currentSnapshot.listen(
        (snapshot) {
          if (generation != _connectionGeneration ||
              !identical(connectedDe1OrNull, device)) {
            return;
          }
          _latestMachineState = snapshot.state.state;
          _signalImportedWorkflowProgress();
        },
        onError: (Object _, StackTrace _) =>
            _clearLatestMachineState(device, generation),
        onDone: () => _clearLatestMachineState(device, generation),
      );
    }
    final admission = _admission;
    if (admission != null && _restorationCompletedSubscription == null) {
      _restorationCompletedSubscription = admission.restorationCompleted.listen(
        (_) {
          _completeRestorationWait();
          _signalImportedWorkflowProgress();
        },
      );
    }
  }

  Future<void> _cancelImportedWorkflowObservation() async {
    final snapshotSubscription = _importObservationSubscription;
    final restorationSubscription = _restorationCompletedSubscription;
    _importObservationSubscription = null;
    _importObservationGeneration = -1;
    _importObservationDevice = null;
    _restorationCompletedSubscription = null;
    _latestMachineState = null;
    await Future.wait([
      if (snapshotSubscription != null) snapshotSubscription.cancel(),
      if (restorationSubscription != null) restorationSubscription.cancel(),
    ]);
  }

  Future<void> _runImportedWorkflowDrain() async {
    while (true) {
      final progressVersion = _importedWorkflowProgressVersion;
      if (_pendingImportedWorkflowGroups.isEmpty) return;
      final device = connectedDe1OrNull;
      final generation = _connectionGeneration;
      if (device == null || _claimedImportedWorkflowGeneration != generation) {
        _pendingImportedWorkflowGroups.clear();
        _importedWorkflowGroupBindings.clear();
        return;
      }
      if (!_isImportedWorkflowIdleFor(device) ||
          _initSettledSubject.valueOrNull != generation) {
        await _waitForImportedWorkflowProgress(progressVersion);
        continue;
      }
      final group = _nextReadyImportedWorkflowGroup();
      if (group == null) {
        await _waitForImportedWorkflowProgress(progressVersion);
        continue;
      }
      final binding = _importedWorkflowGroupBindings[group];
      final latestLookup = _importedWorkflowLookup;
      if (binding == null || latestLookup == null) {
        _pendingImportedWorkflowGroups.remove(group);
        _importedWorkflowGroupBindings.remove(group);
        continue;
      }
      _settleNativeTransportSession(binding, device);
      if (!_isImportedWorkflowBindingLive(binding, device)) {
        _removeImportedWorkflowGroupBinding(group, binding);
        continue;
      }
      final result = await _applyImportedWorkflowGroup(
        group,
        device,
        binding,
        latestLookup,
      );
      final ownsRequest =
          _importedWorkflowGroupBindings[group]?.version == binding.version;
      switch (result.outcome) {
        case _ImportedGroupOutcome.settled:
          final plan = result.plan!;
          if (!ownsRequest) break;
          if (!_isImportedWorkflowBindingLive(binding, device)) {
            _removeImportedWorkflowGroupBinding(group, binding);
            break;
          }
          if (plan.matchesWorkflow(latestLookup())) {
            _removeImportedWorkflowGroupBinding(group, binding);
            _publishImportedWorkflowGroup(plan);
          }
        case _ImportedGroupOutcome.deferred:
          break;
        case _ImportedGroupOutcome.wait:
          await _waitForImportedWorkflowProgress(progressVersion);
        case _ImportedGroupOutcome.restorationDeferred:
          await _waitForRestorationRelease();
        case _ImportedGroupOutcome.invalidated:
          if (ownsRequest) _removeImportedWorkflowGroupBinding(group, binding);
        case _ImportedGroupOutcome.failed:
          if (ownsRequest &&
              binding.generation == _connectionGeneration &&
              identical(connectedDe1OrNull, device)) {
            _removeImportedWorkflowGroupBinding(group, binding);
          }
        case _ImportedGroupOutcome.nonFinite:
          if (ownsRequest &&
              binding.generation == _connectionGeneration &&
              identical(connectedDe1OrNull, device)) {
            _removeImportedWorkflowGroupBinding(group, binding);
            _log.warning(
              'Imported workflow ${group.logName} settings contain a '
              'non-finite flow; skipping machine write',
            );
          }
      }
    }
  }

  Future<_ImportedGroupResult> _applyImportedWorkflowGroup(
    _ImportedWorkflowGroup group,
    De1Interface device,
    _ImportedWorkflowGroupBinding binding,
    Workflow Function() latestLookup,
  ) async {
    try {
      return await _enqueueDeviceWrite<_ImportedGroupResult>(
        (queuedDevice) => _runImportedWorkflowGroupWrite(
          group,
          queuedDevice,
          binding,
          latestLookup,
        ),
        replayPolicy: De1ReplayPolicy.never,
        coalescingKey: group.queueKey,
      );
    } on _ImportedWorkflowGroupDeferred {
      return const _ImportedGroupResult.deferred();
    } on _ImportedWorkflowInvalidated {
      return const _ImportedGroupResult.invalidated();
    } on _ImportedWorkflowNonFinitePlan {
      return const _ImportedGroupResult.nonFinite();
    } on De1WriteQueueFullException {
      return const _ImportedGroupResult.wait();
    } on De1WriteSupersededException {
      return const _ImportedGroupResult.wait();
    } on DeviceOperationAdmissionException catch (e, stackTrace) {
      if (e.code == AdmissionRefusalCode.restorationInProgress) {
        return const _ImportedGroupResult.restorationDeferred();
      }
      _log.warning(
        'Imported workflow ${group.logName} write was refused by admission',
        e,
        stackTrace,
      );
      return const _ImportedGroupResult.failed();
    } on DeviceNotConnectedException catch (e) {
      _log.fine(
        'Imported workflow ${group.logName} write dropped after disconnect: $e',
      );
      return const _ImportedGroupResult.invalidated();
    } on TimeoutException catch (e, stackTrace) {
      if (_isImportedWorkflowInvalidated(device, binding.generation)) {
        return const _ImportedGroupResult.invalidated();
      }
      _log.warning(
        'Imported workflow ${group.logName} write failed',
        e,
        stackTrace,
      );
      return const _ImportedGroupResult.failed();
    } catch (e, stackTrace) {
      if (_isImportedWorkflowInvalidated(device, binding.generation) ||
          _isMachineChangedError(e)) {
        return const _ImportedGroupResult.invalidated();
      }
      _log.warning(
        'Failed to apply imported workflow ${group.logName} settings to the '
        'DE1; the saved workflow will restore on reconnect',
        e,
        stackTrace,
      );
      return const _ImportedGroupResult.failed();
    }
  }

  Future<_ImportedGroupResult> _runImportedWorkflowGroupWrite(
    _ImportedWorkflowGroup group,
    De1Interface device,
    _ImportedWorkflowGroupBinding binding,
    Workflow Function() latestLookup,
  ) async {
    _ImportedGroupPlan? plan;
    final unifiedDevice = device is UnifiedDe1 ? device : null;
    final sessionGeneration = binding.nativeSessionGeneration;
    final recoveryIdentity = binding.nativeRecoveryStartIdentity;
    final guardedDevice =
        unifiedDevice != null && unifiedDevice.supportsGuardedWorkflowDispatch
        ? unifiedDevice
        : null;
    void check({bool requirePlan = true}) {
      if (binding.generation != _connectionGeneration ||
          !identical(binding.device, device) ||
          !identical(connectedDe1OrNull, device)) {
        throw const _ImportedWorkflowInvalidated();
      }
      if (sessionGeneration != null &&
          (unifiedDevice == null ||
              unifiedDevice.transportSessionGeneration != sessionGeneration)) {
        throw const _ImportedWorkflowInvalidated();
      }
      if (recoveryIdentity != null &&
          (unifiedDevice == null ||
              unifiedDevice.workflowImportRecoveryStartIdentity !=
                  recoveryIdentity)) {
        throw const _ImportedWorkflowInvalidated();
      }
      if (!_isImportedWorkflowIdleFor(device)) {
        throw const _ImportedWorkflowGroupDeferred();
      }
      if (requirePlan &&
          plan != null &&
          !plan.matchesWorkflow(latestLookup())) {
        throw const _ImportedWorkflowGroupDeferred();
      }
    }

    bool shouldRetryAfterRecovery() {
      try {
        check();
        return true;
      } catch (_) {
        return false;
      }
    }

    check(requirePlan: false);
    plan = _importedGroupPlanFor(group, latestLookup());
    if (!plan.isFinite) {
      throw const _ImportedWorkflowNonFinitePlan();
    }
    check();

    switch (group) {
      case _ImportedWorkflowGroup.steam:
        final steamPlan = plan as _SteamImportPlan;
        final shotSettings = await _readShotSettings(device);
        check();
        final flow = await device.getSteamFlow();
        check();
        final plannedTemp = steamPlan.settings.steamEnabled
            ? steamPlan.settings.targetTemp
            : 0;
        if (_machineShotSettingMatches(
              shotSettings.targetSteamTemp,
              plannedTemp,
            ) &&
            _machineShotSettingMatches(
              shotSettings.targetSteamDuration,
              steamPlan.settings.targetDuration,
            ) &&
            _machineWireMatches(
              flow,
              steamPlan.settings.targetFlow,
              effectiveWiredSteamFlow,
            )) {
          return _ImportedGroupResult.settled(steamPlan);
        }
        if (guardedDevice != null) {
          final currentShotSettings = await _readShotSettings(device);
          check();
          await guardedDevice.writeSteamFlowForWorkflowImport(
            steamPlan.settings.targetFlow,
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
          await guardedDevice.writeShotSettingsForWorkflowImport(
            currentShotSettings.copyWith(
              targetSteamTemp: plannedTemp,
              targetSteamDuration: steamPlan.settings.targetDuration,
            ),
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
        } else {
          await _writeSteamSettings(device, steamPlan.settings, guard: check);
          check();
        }
        return _ImportedGroupResult.settled(steamPlan);

      case _ImportedWorkflowGroup.hotWater:
        final hotWaterPlan = plan as _HotWaterImportPlan;
        final shotSettings = await _readShotSettings(device);
        check();
        final flow = await device.getHotWaterFlow();
        check();
        if (_machineShotSettingMatches(
              shotSettings.targetHotWaterTemp,
              hotWaterPlan.settings.targetTemperature,
            ) &&
            _machineShotSettingMatches(
              shotSettings.targetHotWaterVolume,
              hotWaterPlan.settings.volume,
            ) &&
            _machineShotSettingMatches(
              shotSettings.targetHotWaterDuration,
              hotWaterPlan.settings.duration,
            ) &&
            _machineWireMatches(
              flow,
              hotWaterPlan.settings.flow,
              effectiveWiredHotWaterFlow,
            )) {
          return _ImportedGroupResult.settled(hotWaterPlan);
        }
        if (guardedDevice != null) {
          await guardedDevice.writeHotWaterFlowForWorkflowImport(
            hotWaterPlan.settings.flow,
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
          final currentShotSettings = await _readShotSettings(device);
          check();
          await guardedDevice.writeShotSettingsForWorkflowImport(
            currentShotSettings.copyWith(
              targetHotWaterTemp: hotWaterPlan.settings.targetTemperature,
              targetHotWaterVolume: hotWaterPlan.settings.volume,
              targetHotWaterDuration: hotWaterPlan.settings.duration,
            ),
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
        } else {
          await _writeHotWaterSettings(
            device,
            hotWaterPlan.settings,
            guard: check,
          );
          check();
        }
        return _ImportedGroupResult.settled(hotWaterPlan);

      case _ImportedWorkflowGroup.rinse:
        final rinsePlan = plan as _RinseImportPlan;
        final temperature = await device.getFlushTemperature();
        check();
        final flow = await device.getFlushFlow();
        check();
        final timeout = await device.getFlushTimeout();
        check();
        if (_machineWireMatches(
              temperature,
              rinsePlan.rinse.targetTemperature.toDouble(),
              effectiveWiredRinseTemperature,
            ) &&
            _machineWireMatches(
              flow,
              rinsePlan.rinse.flow,
              effectiveWiredRinseFlow,
            ) &&
            _machineWireMatches(
              timeout,
              rinsePlan.rinse.duration.toDouble(),
              effectiveWiredRinseTimeout,
            )) {
          return _ImportedGroupResult.settled(rinsePlan);
        }
        if (guardedDevice != null) {
          await guardedDevice.writeFlushTimeoutForWorkflowImport(
            rinsePlan.rinse.duration.toDouble(),
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
          await guardedDevice.writeFlushFlowForWorkflowImport(
            rinsePlan.rinse.flow,
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
          await guardedDevice.writeFlushTemperatureForWorkflowImport(
            rinsePlan.rinse.targetTemperature.toDouble(),
            beforeDispatch: () => check(),
            shouldRetryAfterRecovery: shouldRetryAfterRecovery,
          );
          check();
        } else {
          await _writeFlushSettings(device, rinsePlan.rinse, guard: check);
          check();
        }
        return _ImportedGroupResult.settled(rinsePlan);
    }
  }

  List<_ImportedWorkflowGroup> _changedImportedWorkflowGroups(
    Workflow previous,
    Workflow updated,
  ) {
    final steamChanged =
        previous.steamSettings.targetTemperature !=
            updated.steamSettings.targetTemperature ||
        previous.steamSettings.duration != updated.steamSettings.duration ||
        previous.steamSettings.flow != updated.steamSettings.flow;
    final hotWaterChanged =
        previous.hotWaterData.targetTemperature !=
            updated.hotWaterData.targetTemperature ||
        previous.hotWaterData.duration != updated.hotWaterData.duration ||
        previous.hotWaterData.volume != updated.hotWaterData.volume ||
        previous.hotWaterData.flow != updated.hotWaterData.flow;
    final rinseChanged =
        previous.rinseData.targetTemperature !=
            updated.rinseData.targetTemperature ||
        previous.rinseData.duration != updated.rinseData.duration ||
        previous.rinseData.flow != updated.rinseData.flow;
    return [
      if (steamChanged) _ImportedWorkflowGroup.steam,
      if (hotWaterChanged) _ImportedWorkflowGroup.hotWater,
      if (rinseChanged) _ImportedWorkflowGroup.rinse,
    ];
  }

  _ImportedGroupPlan _importedGroupPlanFor(
    _ImportedWorkflowGroup group,
    Workflow workflow,
  ) => switch (group) {
    _ImportedWorkflowGroup.steam => _SteamImportPlan(
      SteamFormSettings(
        steamEnabled: workflow.steamSettings.targetTemperature >= 135,
        targetTemp: workflow.steamSettings.targetTemperature,
        targetDuration: workflow.steamSettings.duration,
        targetFlow: workflow.steamSettings.flow,
      ),
    ),
    _ImportedWorkflowGroup.hotWater => _HotWaterImportPlan(
      HotWaterFormSettings(
        targetTemperature: workflow.hotWaterData.targetTemperature,
        flow: workflow.hotWaterData.flow,
        volume: workflow.hotWaterData.volume,
        duration: workflow.hotWaterData.duration,
      ),
    ),
    _ImportedWorkflowGroup.rinse => _RinseImportPlan(
      RinseData(
        targetTemperature: workflow.rinseData.targetTemperature,
        duration: workflow.rinseData.duration,
        flow: workflow.rinseData.flow,
      ),
    ),
  };

  void _publishImportedWorkflowGroup(_ImportedGroupPlan plan) {
    switch (plan) {
      case _SteamImportPlan(:final settings):
        if (!_steamDataController.isClosed) _publishSteamSettings(settings);
      case _HotWaterImportPlan(:final settings):
        if (!_hotWaterDataController.isClosed) {
          _publishHotWaterSettings(settings);
        }
      case _RinseImportPlan(:final rinse):
        if (!_rinseStream.isClosed) _rinseStream.add(rinse);
    }
  }

  _ImportedWorkflowGroup? _nextReadyImportedWorkflowGroup() {
    for (final group in _pendingImportedWorkflowGroups) {
      if (_isImportedWorkflowGroupProtected(group)) continue;
      if (!_hasConflictingQueuedImportWrite(group.queueKey)) return group;
    }
    return null;
  }

  bool _isImportedWorkflowGroupProtected(_ImportedWorkflowGroup group) =>
      (_importedWorkflowDispatchExclusionCounts[group] ?? 0) > 0;

  bool _hasConflictingQueuedImportWrite(String key) {
    if (_activeDeviceWrite?.coalescingKey == key) return true;
    return _pendingDeviceWrites.any((pending) => pending.coalescingKey == key);
  }

  bool _isImportedWorkflowIdleFor(De1Interface device) {
    final state = device is UnifiedDe1
        ? device.latestMachineState
        : _latestMachineState;
    return state == MachineState.idle || state == MachineState.schedIdle;
  }

  bool _isImportedWorkflowInvalidated(De1Interface device, int generation) =>
      generation != _connectionGeneration ||
      !identical(connectedDe1OrNull, device);

  bool _isMachineChangedError(Object error) {
    if (error is! StateError) return false;
    return error.message == 'Machine changed before device write' ||
        error.message == 'Machine changed during device write';
  }

  bool _isImportedWorkflowGroupClaimedForStartup(
    _ImportedWorkflowGroup group,
    De1Interface device,
  ) =>
      identical(connectedDe1OrNull, device) &&
      _claimedImportedWorkflowGeneration == _connectionGeneration &&
      _claimedImportedWorkflowGroups.contains(group);

  Future<void> _waitForRestorationRelease() {
    final admission = _admission;
    if (admission == null || !admission.isRestoring) {
      return Future<void>.value();
    }
    final existing = _restorationWait;
    if (existing != null) return existing.future;
    final wait = Completer<void>();
    _restorationWait = wait;
    return wait.future;
  }

  void _completeRestorationWait() {
    final wait = _restorationWait;
    _restorationWait = null;
    if (wait != null && !wait.isCompleted) wait.complete();
  }

  Future<void> _waitForImportedWorkflowProgress(int observedVersion) {
    if (_importedWorkflowProgressVersion != observedVersion) {
      return Future<void>.value();
    }
    final existing = _importedWorkflowWait;
    if (existing != null) return existing.future;
    final wait = Completer<void>();
    _importedWorkflowWait = wait;
    return wait.future;
  }

  void _signalImportedWorkflowProgress() {
    _importedWorkflowProgressVersion++;
    final wait = _importedWorkflowWait;
    _importedWorkflowWait = null;
    if (wait != null && !wait.isCompleted) wait.complete();
  }

  int? _settledNativeTransportSessionFor(De1Interface device) =>
      device is UnifiedDe1 && device.latestMachineState != null
      ? device.transportSessionGeneration
      : null;

  int? _settledNativeRecoveryStartIdentityFor(De1Interface device) =>
      device is UnifiedDe1 ? device.workflowImportRecoveryStartIdentity : null;

  void _settleNativeTransportSession(
    _ImportedWorkflowGroupBinding binding,
    De1Interface device,
  ) {
    if (binding.nativeSessionGeneration != null) return;
    if (device is UnifiedDe1 && device.latestMachineState != null) {
      binding.nativeSessionGeneration = device.transportSessionGeneration;
    }
  }

  bool _matchesNativeTransportSession(
    _ImportedWorkflowGroupBinding binding,
    De1Interface device,
  ) {
    final session = binding.nativeSessionGeneration;
    if (session != null &&
        (device is! UnifiedDe1 ||
            device.transportSessionGeneration != session)) {
      return false;
    }
    final recoveryIdentity = binding.nativeRecoveryStartIdentity;
    if (recoveryIdentity != null &&
        (device is! UnifiedDe1 ||
            device.workflowImportRecoveryStartIdentity != recoveryIdentity)) {
      return false;
    }
    return true;
  }

  bool _isImportedWorkflowBindingLive(
    _ImportedWorkflowGroupBinding binding,
    De1Interface device,
  ) =>
      binding.generation == _connectionGeneration &&
      identical(binding.device, device) &&
      identical(connectedDe1OrNull, device) &&
      _matchesNativeTransportSession(binding, device);

  void _removeImportedWorkflowGroupBinding(
    _ImportedWorkflowGroup group,
    _ImportedWorkflowGroupBinding binding,
  ) {
    if (!identical(_importedWorkflowGroupBindings[group], binding)) return;
    _pendingImportedWorkflowGroups.remove(group);
    _importedWorkflowGroupBindings.remove(group);
  }

  void _resetImportedWorkflowState() {
    _pendingImportedWorkflowGroups.clear();
    _claimedImportedWorkflowGroups.clear();
    _importedWorkflowGroupBindings.clear();
    _claimedImportedWorkflowGeneration = -1;
    _importedWorkflowLookup = null;
    _completeRestorationWait();
    _signalImportedWorkflowProgress();
  }
}
