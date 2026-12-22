import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/connection/connection_timings.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/home_feature/forms/hot_water_form.dart';
import 'package:reaprime/src/home_feature/forms/steam_form.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/de1_rawmessage.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_identity.dart';
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/device/guarded_state_session.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_session.dart';
import 'package:reaprime/src/settings/machine_settings_store.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:rxdart/subjects.dart';

part 'de1_controller.defaults.dart';
part 'de1_controller.governor.dart';
part 'de1_controller.workflow_import.dart';

/// The controller connection, device and transport session a managed firmware
/// upload was admitted on, re-checked before the write starts and again at the
/// device's erase boundary.
final class _ManagedFirmwareBinding {
  _ManagedFirmwareBinding({
    required this.device,
    required this.boundary,
    required this.guard,
    required this.admittedGeneration,
  });

  final De1Interface device;
  final FirmwareManagedEraseBoundary boundary;
  final FirmwareManagedPreEraseGuard guard;
  final int admittedGeneration;

  /// Whether this upload's own cancellation was already requested through its
  /// admission, so a second request cannot reach another upload.
  bool cancellationRequested = false;
}

final class _PendingPistonPurgeStart {
  _PendingPistonPurgeStart({
    required this.device,
    required this.ticket,
    required this.controllerGeneration,
  });

  final De1Interface device;
  final PistonPurgeStartTicket ticket;
  final int controllerGeneration;
}

final class GuardedScaleSource {
  const GuardedScaleSource({
    required this.role,
    required this.deviceId,
    required this.connectionId,
    required this.selectionId,
  });

  final String role;
  final String deviceId;
  final String connectionId;
  final String selectionId;
}

final class GuardedMachineAction {
  const GuardedMachineAction({
    required this.targetState,
    required this.expectedMachineId,
    required this.expectedMachineGeneration,
    required this.expectedState,
    required this.requireInactiveGhc,
    required this.sourceScale,
  });

  final MachineState targetState;
  final String expectedMachineId;
  final int expectedMachineGeneration;
  final MachineState expectedState;
  final bool requireInactiveGhc;
  final GuardedScaleSource sourceScale;
}

class De1Controller {
  final DeviceController _deviceController;
  final MachineSettingsStore _machineSettings;
  final DeviceOperationAdmission? _admission;

  Workflow? defaultWorkflow;

  DeviceOperationAdmission? get admission => _admission;

  De1Interface? _de1;
  final Set<String> _seenSerials = {};
  final Logger _log = Logger("De1Controller");

  List<String> get seenSerials => List.unmodifiable(_seenSerials);

  final BehaviorSubject<De1Interface?> _de1Controller = BehaviorSubject.seeded(
    null,
  );

  Stream<De1Interface?> get de1 => _de1Controller.stream;

  final BehaviorSubject<SteamSettings> _steamDataController =
      BehaviorSubject.seeded(
        SteamSettings(targetTemperature: 0, flow: 0, duration: 0),
      );

  Stream<SteamSettings> get steamData => _steamDataController.stream;

  final BehaviorSubject<HotWaterData> _hotWaterDataController =
      BehaviorSubject.seeded(
        HotWaterData(targetTemperature: 0, flow: 0, duration: 0, volume: 0),
      );

  Stream<HotWaterData> get hotWaterData => _hotWaterDataController.stream;

  final BehaviorSubject<RinseData> _rinseStream = BehaviorSubject.seeded(
    RinseData(duration: 5, targetTemperature: 90, flow: 2.5),
  );

  Stream<RinseData> get rinseData => _rinseStream.stream;

  final BehaviorSubject<ShotStateEvent> _shotStateSubject =
      BehaviorSubject.seeded(ShotStateEvent.idle());

  Stream<ShotStateEvent> get shotState => _shotStateSubject.stream;
  ShotStateEvent get currentShotState => _shotStateSubject.value;

  static final Logger _shotStateLog = Logger('ShotState');

  void publishShotEvent(ShotStateEvent event) {
    _shotStateLog.fine(
      '[shot ${event.shotId ?? '-'}] ${event.event}: ${event.state.name}'
      '${event.decision != null ? ' (${event.decision!.reason.name})' : ''}',
    );
    if (!_shotStateSubject.isClosed) {
      _shotStateSubject.add(event);
    }
  }

  static const Duration _stopIntentWindow = Duration(seconds: 5);
  static const int _maxSteamDurationSeconds = 255;
  ShotDecisionReason? _pendingStopIntent;
  DateTime? _pendingStopIntentAt;

  void recordStopIntent(ShotDecisionReason reason) {
    assert(
      reason == ShotDecisionReason.apiStop ||
          reason == ShotDecisionReason.appStop,
      'stop intent must name a command source (apiStop/appStop)',
    );
    _pendingStopIntent = reason;
    _pendingStopIntentAt = clock.now();
  }

  ShotDecisionReason? consumeStopIntent({Duration window = _stopIntentWindow}) {
    final intent = _pendingStopIntent;
    final at = _pendingStopIntentAt;
    _pendingStopIntent = null;
    _pendingStopIntentAt = null;
    if (intent == null || at == null) return null;
    if (clock.now().difference(at) > window) return null;
    return intent;
  }

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  bool _dataInitialized = false;
  Timer? _shotSettingsDebounce;
  final Queue<_PendingDe1Write<dynamic>> _pendingDeviceWrites = Queue();
  _PendingDe1Write<dynamic>? _activeDeviceWrite;
  bool _firmwareUpdatePending = false;
  bool _firmwareUpdateStarted = false;
  bool _firmwareCancellationRequested = false;
  _PendingDe1Write<dynamic>? _pendingFirmwareWrite;
  _ManagedFirmwareBinding? _activeManagedUpload;
  _PendingPistonPurgeStart? _pendingPistonPurgeStart;

  int _connectionGeneration = 0;
  String _connectionMachineIdentity = '';
  int _guardedStartEpoch = 0;
  int _guardedGeneration = 0;
  int? _guardedGenerationControllerValue;
  int? _guardedGenerationTransportValue;
  String _settingsMachineIdentity = '';
  MachineState? _latestMachineState;
  final Set<_ImportedWorkflowGroup> _pendingImportedWorkflowGroups = {};
  final Set<_ImportedWorkflowGroup> _claimedImportedWorkflowGroups = {};
  final Map<_ImportedWorkflowGroup, _ImportedWorkflowGroupBinding>
  _importedWorkflowGroupBindings = {};
  final Map<_ImportedWorkflowGroup, int>
  _importedWorkflowDispatchExclusionCounts = {};
  int _importedWorkflowGroupVersionCounter = 0;
  int _importedWorkflowProgressVersion = 0;
  int _claimedImportedWorkflowGeneration = -1;
  Workflow Function()? _importedWorkflowLookup;
  Future<void>? _importedWorkflowDrain;
  Completer<void>? _importedWorkflowWait;
  Completer<void>? _restorationWait;
  StreamSubscription<MachineSnapshot>? _importObservationSubscription;
  int _importObservationGeneration = -1;
  De1Interface? _importObservationDevice;
  StreamSubscription<void>? _restorationCompletedSubscription;

  final BehaviorSubject<int?> _initSettledSubject = BehaviorSubject.seeded(
    null,
  );

  Stream<int?> get initSettled => _initSettledSubject.stream;

  int get connectionGeneration => _connectionGeneration;

  /// Generation guarded machine actions are fenced to. It advances with the
  /// adopted connection and with every machine transport session change, so
  /// tokens captured before an in-place BLE recovery are stale afterwards.
  int get guardedConnectionGeneration {
    final device = _de1;
    final transportValue = device is GuardedStateSession
        ? device.transportSessionGeneration
        : null;
    if (_guardedGenerationControllerValue != _connectionGeneration ||
        _guardedGenerationTransportValue != transportValue) {
      _guardedGenerationControllerValue = _connectionGeneration;
      _guardedGenerationTransportValue = transportValue;
      _guardedGeneration++;
    }
    return _guardedGeneration;
  }

  final Duration machineReplacementTimeout;
  final int maxPendingDeviceWrites;

  De1Controller({
    required DeviceController controller,
    MachineSettingsStore? machineSettings,
    this._admission,
    this.machineReplacementTimeout =
        ConnectionTimings.machineReplacementTimeout,
    this.maxPendingDeviceWrites = 32,
  }) : assert(maxPendingDeviceWrites >= 0),
       _deviceController = controller,
       _machineSettings = machineSettings ?? const NoopMachineSettingsStore() {
    _log.info("checking ${_deviceController.devices}");
  }

  Future<void> connectToDe1(De1Interface de1Interface) async {
    if (de1Interface == _de1) {
      _log.fine("trying to connect to existing de1, exit early");
      return;
    }
    _onDisconnect();
    final generation = _connectionGeneration;
    _log.fine("found de1, connecting");
    try {
      await de1Interface.onConnect();
    } catch (e, st) {
      _log.warning(
        'Failed to connect to ${de1Interface.name} '
        '(${de1Interface.deviceId}): $e',
        e,
        st,
      );
      if (generation == _connectionGeneration) {
        _onDisconnect();
      }
      rethrow;
    }
    if (generation != _connectionGeneration) return;
    _de1 = de1Interface;
    _connectionMachineIdentity = _machineIdentity(de1Interface);
    _settingsMachineIdentity = _captureMachineSettingsIdentity(de1Interface);
    _de1Controller.add(_de1);

    _subscriptions.add(
      _de1!.ready.listen((ready) {
        if (ready) {
          _initializeData();
        }
      }),
    );

    _subscriptions.add(
      _de1!.connectionState.listen((connectionData) {
        switch (connectionData) {
          case ConnectionState.discovered:
            _log.info("device $_de1 discovered");
          case ConnectionState.connecting:
            _log.info("device $_de1 connecting");
          case ConnectionState.connected:
            _log.info("device $_de1 connected");
          case ConnectionState.disconnecting:
            _log.info("device $_de1 disconnecting");
          case ConnectionState.disconnected:
            _log.info("device $_de1 disconnected, resetting");
            _onDisconnect();
        }
      }),
    );
  }

  void invalidatePendingConnectionAttempt() {
    _connectionGeneration++;
  }

  void retireConnectedDevice(De1Interface device) {
    if (identical(_de1, device)) _onDisconnect();
  }

  void adoptDevice(De1Interface de1Interface) {
    if (de1Interface == _de1) {
      _log.fine('adoptDevice: already connected to this device, exit early');
      return;
    }
    _log.info('adopting de1 (${de1Interface.deviceId})');
    _resetForNewDevice();
    _de1 = de1Interface;
    _connectionMachineIdentity = _machineIdentity(de1Interface);
    _settingsMachineIdentity = _captureMachineSettingsIdentity(de1Interface);
    _de1Controller.add(_de1);

    _subscriptions.add(
      _de1!.ready.listen((ready) {
        if (ready) {
          _initializeData();
        }
      }),
    );

    _subscriptions.add(
      _de1!.connectionState.listen((connectionData) {
        switch (connectionData) {
          case ConnectionState.disconnected:
            _log.info('device $_de1 disconnected (adopted), resetting');
            _onDisconnect();
          default:
            break;
        }
      }),
    );
  }

  void _recordSerial(De1Interface device) {
    final String serial;
    try {
      serial = device.machineInfo.serialNumber;
    } catch (_) {
      return;
    }
    if (serial.isNotEmpty && serial != '0') {
      _seenSerials.add(serial);
    }
  }

  void recordResolvedSerial(String serial) {
    if (serial.isNotEmpty && serial != '0') {
      _seenSerials.add(serial);
    }
  }

  void _clearLatestMachineState(De1Interface device, int generation) {
    if (generation != _connectionGeneration || !identical(_de1, device)) return;
    _latestMachineState = null;
    _signalImportedWorkflowProgress();
  }

  void _resetForNewDevice() {
    _resetPendingPistonPurgeStart();
    _resetImportedWorkflowState();
    unawaited(_cancelImportedWorkflowObservation());
    _connectionGeneration++;
    _dataInitialized = false;
    _initSettledSubject.add(null);
    _shotSettingsDebounce?.cancel();
    _shotSettingsDebounce = null;
    _settingsMachineIdentity = '';
    for (var sub in _subscriptions) {
      sub.cancel();
    }
    _subscriptions.clear();
    _signalImportedWorkflowProgress();
  }

  void _onDisconnect() {
    _log.info("resetting de1");
    _resetForNewDevice();
    _de1 = null;
    _de1Controller.add(_de1);
  }

  Future<void> _initializeData() async {
    if (_dataInitialized) {
      _log.warning("Data already initialized, skipping");
      return;
    }
    final generation = _connectionGeneration;
    final device = connectedDe1();

    bool stillCurrent() =>
        generation == _connectionGeneration &&
        identical(device, connectedDe1OrNull);

    _log.info("Initializing DE1 data");
    _dataInitialized = true;
    _recordSerial(device);

    try {
      _subscriptions.add(device.shotSettings.listen(_shotSettingsUpdate));
      try {
        final settings = await _readShotSettings(device);
        if (!stillCurrent()) return;
        _shotSettingsUpdate(settings);
      } on TimeoutException catch (e, st) {
        _log.warning(
          'Initial shot settings unavailable; deferring startup defaults',
          e,
          st,
        );
        _deferStartupDefaults(device, stillCurrent);
        return;
      } on EndpointUnavailableException catch (e, st) {
        _log.warning(
          'Initial shot settings unavailable; skipping startup defaults',
          e,
          st,
        );
        return;
      } on DeviceNotConnectedException catch (e, st) {
        _log.warning(
          'Initial shot settings unavailable; skipping startup defaults',
          e,
          st,
        );
        return;
      }

      try {
        await _setDe1DefaultsFor(device, stillCurrent);
      } catch (e, st) {
        _log.warning(
          'DE1 startup defaults failed; profile sync will still proceed',
          e,
          st,
        );
      }
    } finally {
      if (stillCurrent()) {
        _initSettledSubject.add(generation);
        _signalImportedWorkflowProgress();
      }
    }
  }

  void _deferStartupDefaults(
    De1Interface device,
    bool Function() stillCurrent,
  ) {
    unawaited(
      device.shotSettings.first
          .then((settings) async {
            if (!stillCurrent()) return;
            _log.info('Shot settings arrived late; applying startup defaults');
            _shotSettingsUpdate(settings);
            await runDeviceWrite((queued) async {
              if (!identical(queued, device) || !stillCurrent()) return;
              await _setDe1DefaultsFor(device, stillCurrent);
            });
          })
          .catchError((Object e, StackTrace st) {
            _log.warning('Deferred startup defaults failed', e, st);
          }),
    );
  }

  Future<void> _shotSettingsUpdate(De1ShotSettings data) async {
    _shotSettingsDebounce?.cancel();
    final generation = _connectionGeneration;
    final device = _de1;
    if (device == null) return;
    bool stillCurrent() =>
        generation == _connectionGeneration && identical(_de1, device);
    _shotSettingsDebounce = Timer(
      ConnectionTimings.shotSettingsDebounce,
      () async {
        if (!stillCurrent()) {
          _log.fine(
            'Shot settings debounce fired after disconnect '
            '(gen=$generation, current=$_connectionGeneration) — skipping',
          );
          return;
        }
        _log.info('Processing shot settings update (debounced)');
        try {
          await _processShotSettingsUpdate(data, device, stillCurrent);
        } on DeviceNotConnectedException catch (e) {
          _log.fine('Shot settings update aborted by disconnect: $e');
        } on MmrTimeoutException catch (e) {
          _log.warning(
            'Shot settings update MMR read timed out '
            '(treating as disconnect): $e',
          );
        }
      },
    );
  }

  Future<void> _processShotSettingsUpdate(
    De1ShotSettings data,
    De1Interface device,
    bool Function() stillCurrent,
  ) async {
    final steamFlow = await device.getSteamFlow();
    if (!stillCurrent()) return;
    _steamDataController.add(
      SteamSettings(
        duration: data.targetSteamDuration,
        targetTemperature: data.targetSteamTemp,
        flow: steamFlow,
      ),
    );
    final hwFlow = await device.getHotWaterFlow();
    if (!stillCurrent()) return;
    _hotWaterDataController.add(
      HotWaterData(
        volume: data.targetHotWaterVolume,
        flow: hwFlow,
        targetTemperature: data.targetHotWaterTemp,
        duration: data.targetHotWaterDuration,
      ),
    );
    final flow = await device.getFlushFlow();
    if (!stillCurrent()) return;
    final time = await device.getFlushTimeout();
    if (!stillCurrent()) return;
    final temp = await device.getFlushTemperature();
    if (!stillCurrent()) return;
    _rinseStream.add(
      RinseData(
        flow: flow,
        duration: time.toInt(),
        targetTemperature: temp.toInt(),
      ),
    );
  }

  De1Interface connectedDe1() {
    if (_de1 == null) {
      throw const DeviceNotConnectedException.machine();
    }
    return _de1!;
  }

  De1Interface? get connectedDe1OrNull => _de1;

  int get pendingDeviceWriteCount => _pendingDeviceWrites.length;

  Future<T> runDeviceWrite<T>(
    Future<T> Function(De1Interface device) write, {
    De1ReplayPolicy replayPolicy = De1ReplayPolicy.never,
    bool firmwareDiagnostic = false,
  }) {
    return _enqueueDeviceWrite(
      write,
      replayPolicy: replayPolicy,
      firmwareDiagnostic: firmwareDiagnostic,
    );
  }

  Future<void> runReplaceableDeviceWrite(
    String key,
    Future<void> Function(De1Interface device) write,
  ) {
    return _enqueueDeviceWrite(
      write,
      replayPolicy: De1ReplayPolicy.sameMachine,
      coalescingKey: key,
    );
  }

  Future<De1ShotSettings> _readShotSettings(De1Interface device) async {
    try {
      return await device.shotSettings
          .timeout(ConnectionTimings.initialShotSettingsTimeout)
          .first;
    } on StateError {
      throw const DeviceNotConnectedException.machine();
    }
  }

  Future<SteamFormSettings> steamSettings() async {
    if (_de1 == null) {
      throw const DeviceNotConnectedException.machine();
    }
    De1ShotSettings shotSettings = await _readShotSettings(connectedDe1());
    double flowRate = await connectedDe1().getSteamFlow();

    return SteamFormSettings(
      steamEnabled: shotSettings.targetSteamTemp >= 135,
      targetTemp: shotSettings.targetSteamTemp,
      targetDuration: shotSettings.targetSteamDuration,
      targetFlow: flowRate,
    );
  }

  Future<void> updateSteamSettings(SteamFormSettings settings) async {
    await runReplaceableDeviceWrite(
      'workflow.steam',
      (device) => _writeSteamSettings(device, settings),
    );
    _publishSteamSettings(settings);
  }

  Future<void> _writeSteamSettings(
    De1Interface device,
    SteamFormSettings settings, {
    void Function()? guard,
  }) async {
    guard?.call();
    final shotSettings = await _readShotSettings(device);
    guard?.call();
    await device.setSteamFlow(settings.targetFlow);
    guard?.call();
    await device.updateShotSettings(
      shotSettings.copyWith(
        targetSteamTemp: settings.steamEnabled ? settings.targetTemp : 0,
        targetSteamDuration: settings.targetDuration,
      ),
    );
    guard?.call();
  }

  void _publishSteamSettings(SteamFormSettings settings) {
    _steamDataController.add(
      SteamSettings(
        targetTemperature: settings.steamEnabled ? settings.targetTemp : 0,
        duration: settings.targetDuration,
        flow: settings.targetFlow,
      ),
    );
  }

  Future<HotWaterFormSettings> hotWaterSettings() async {
    if (_de1 == null) {
      throw const DeviceNotConnectedException.machine();
    }
    De1ShotSettings shotSettings = await _readShotSettings(connectedDe1());
    double flowRate = await connectedDe1().getHotWaterFlow();
    return HotWaterFormSettings(
      targetTemperature: shotSettings.targetHotWaterTemp,
      flow: flowRate,
      volume: shotSettings.targetHotWaterVolume,
      duration: shotSettings.targetHotWaterDuration,
    );
  }

  Future<void> updateHotWaterSettings(HotWaterFormSettings settings) async {
    await runReplaceableDeviceWrite(
      'workflow.hotWater',
      (device) => _writeHotWaterSettings(device, settings),
    );
    _publishHotWaterSettings(settings);
  }

  Future<void> _writeHotWaterSettings(
    De1Interface device,
    HotWaterFormSettings settings, {
    void Function()? guard,
  }) async {
    guard?.call();
    await device.setHotWaterFlow(settings.flow);
    guard?.call();
    final shotSettings = await _readShotSettings(device);
    guard?.call();
    await device.updateShotSettings(
      shotSettings.copyWith(
        targetHotWaterTemp: settings.targetTemperature,
        targetHotWaterVolume: settings.volume,
        targetHotWaterDuration: settings.duration,
      ),
    );
    guard?.call();
  }

  void _publishHotWaterSettings(HotWaterFormSettings settings) {
    _hotWaterDataController.add(
      HotWaterData(
        targetTemperature: settings.targetTemperature,
        duration: settings.duration,
        volume: settings.volume,
        flow: settings.flow,
      ),
    );
  }

  Future<void> updateFlushSettings(RinseData settings) async {
    await runReplaceableDeviceWrite(
      'workflow.rinse',
      (device) => _writeFlushSettings(device, settings),
    );
    _rinseStream.add(settings);
  }

  Future<void> _writeFlushSettings(
    De1Interface device,
    RinseData settings, {
    void Function()? guard,
  }) async {
    guard?.call();
    await device.setFlushTimeout(settings.duration.toDouble());
    guard?.call();
    await device.setFlushFlow(settings.flow);
    guard?.call();
    await device.setFlushTemperature(settings.targetTemperature.toDouble());
    guard?.call();
  }

  Future<void> updateWorkflowSettings(
    Workflow previous,
    Workflow updated,
  ) async {
    final rinseChanged = previous.rinseData != updated.rinseData;
    final steamChanged =
        previous.steamSettings.targetTemperature !=
            updated.steamSettings.targetTemperature ||
        previous.steamSettings.duration != updated.steamSettings.duration ||
        previous.steamSettings.flow != updated.steamSettings.flow;
    final hotWaterChanged = previous.hotWaterData != updated.hotWaterData;
    if (!rinseChanged && !steamChanged && !hotWaterChanged) return;

    final steam = SteamFormSettings(
      steamEnabled: updated.steamSettings.targetTemperature >= 135,
      targetTemp: updated.steamSettings.targetTemperature,
      targetDuration: updated.steamSettings.duration,
      targetFlow: updated.steamSettings.flow,
    );
    final hotWater = HotWaterFormSettings(
      targetTemperature: updated.hotWaterData.targetTemperature,
      flow: updated.hotWaterData.flow,
      volume: updated.hotWaterData.volume,
      duration: updated.hotWaterData.duration,
    );
    _ensureReplaceableDeviceWriteCapacity([
      if (rinseChanged) 'workflow.rinse',
      if (steamChanged) 'workflow.steam',
      if (hotWaterChanged) 'workflow.hotWater',
    ]);
    await Future.wait([
      if (rinseChanged) updateFlushSettings(updated.rinseData),
      if (steamChanged) updateSteamSettings(steam),
      if (hotWaterChanged) updateHotWaterSettings(hotWater),
    ]);
  }

  Future<void> setSteamFlow(double newFlow) async {
    await runDeviceWrite((device) => device.setSteamFlow(newFlow));
    _publishSteamFlow(newFlow);
  }

  Future<int> extendSteamDuration(int seconds) {
    return runDeviceWrite((device) async {
      final settings = await _readShotSettings(device);
      final duration = math.min(
        settings.targetSteamDuration + seconds,
        _maxSteamDurationSeconds,
      );
      await device.updateShotSettings(
        settings.copyWith(targetSteamDuration: duration),
      );
      return duration;
    });
  }

  Future<void> setHotWaterFlow(double newFlow) async {
    await runDeviceWrite((device) => device.setHotWaterFlow(newFlow));
    _publishHotWaterFlow(newFlow);
  }

  Future<void> setFlushFlow(double newFlow) async {
    await runDeviceWrite((device) => device.setFlushFlow(newFlow));
    _publishFlushFlow(newFlow);
  }

  Future<void> updateMachineSettings({
    bool? usb,
    int? fan,
    double? flushTemp,
    double? flushFlow,
    double? flushTimeout,
    double? hotWaterFlow,
    double? steamFlow,
    int? tankTemp,
    int? steamPurgeMode,
  }) async {
    await runDeviceWrite((device) async {
      final identity = _machineSettingsIdentity(device);
      if (usb != null) await device.setUsbChargerMode(usb);
      if (fan != null) {
        await device.setFanThreshhold(fan);
        await _saveMachineSettings(identity, fanThreshold: fan);
      }
      if (flushTemp != null) await device.setFlushTemperature(flushTemp);
      if (flushFlow != null) await device.setFlushFlow(flushFlow);
      if (flushTimeout != null) await device.setFlushTimeout(flushTimeout);
      if (hotWaterFlow != null) await device.setHotWaterFlow(hotWaterFlow);
      if (steamFlow != null) await device.setSteamFlow(steamFlow);
      if (tankTemp != null) await device.setTankTempThreshold(tankTemp);
      if (steamPurgeMode != null) {
        await device.setSteamPurgeMode(steamPurgeMode);
      }
    });
    if (flushTemp != null || flushFlow != null || flushTimeout != null) {
      _publishRinseSettings(
        targetTemperature: flushTemp,
        flow: flushFlow,
        duration: flushTimeout,
      );
    }
    if (hotWaterFlow != null) _publishHotWaterFlow(hotWaterFlow);
    if (steamFlow != null) _publishSteamFlow(steamFlow);
  }

  Future<void> updateMachineCalibration(double? flowMultiplier) async {
    await runDeviceWrite((device) async {
      if (flowMultiplier == null) return;
      await device.setFlowEstimation(flowMultiplier);
    });
  }

  Future<void> updateRefillLevel(int? refillLevel) async {
    await runDeviceWrite((device) async {
      final identity = _machineSettingsIdentity(device);
      if (refillLevel == null) return;
      await device.setRefillLevel(refillLevel);
      await _saveMachineSettings(identity, refillLevel: refillLevel);
    });
  }

  Future<void> updateAdvancedMachineSettings({
    double? heaterPh1Flow,
    double? heaterPh2Flow,
    double? heaterIdleTemp,
    double? heaterPh2Timeout,
    De1HeaterVoltage? heaterVoltage,
    De1RefillKitSettings? refillKitSetting,
  }) async {
    await runDeviceWrite((device) async {
      final identity = _machineSettingsIdentity(device);
      if (heaterPh1Flow != null) {
        await device.setHeaterPhase1Flow(heaterPh1Flow);
      }
      if (heaterPh2Flow != null) {
        await device.setHeaterPhase2Flow(heaterPh2Flow);
      }
      if (heaterIdleTemp != null) {
        await device.setHeaterIdleTemp(heaterIdleTemp);
      }
      if (heaterPh2Timeout != null) {
        await device.setHeaterPhase2Timeout(heaterPh2Timeout);
      }
      if (heaterVoltage != null) await device.setHeaterVoltage(heaterVoltage);
      if (refillKitSetting != null) {
        await device.setRefillKitSettings(refillKitSetting);
        await _saveMachineSettings(
          identity,
          refillKitSetting: refillKitSetting,
        );
      }
    });
  }

  Future<void> _saveMachineSettings(
    String identity, {
    int? fanThreshold,
    De1RefillKitSettings? refillKitSetting,
    int? refillLevel,
  }) async {
    await _machineSettings.update(
      identity,
      fanThreshold: fanThreshold,
      refillKitSetting: refillKitSetting,
      refillLevel: refillLevel,
    );
  }

  String _machineSettingsIdentity(De1Interface device) {
    if (!identical(device, _de1)) return '';
    return _settingsMachineIdentity;
  }

  String _captureMachineSettingsIdentity(De1Interface device) {
    try {
      final info = device is UnifiedDe1
          ? device.rawMachineInfo
          : device.machineInfo;
      final serial = info.serialNumber.trim();
      if (serial.isNotEmpty && serial != '0') return 'serial:$serial';
    } catch (_) {}
    final deviceId = device.deviceId.trim();
    if (deviceId.isEmpty || isEphemeralDeviceIdentity(deviceId)) return '';
    return 'device:$deviceId';
  }

  void _publishSteamFlow(double newFlow) {
    final current = _steamDataController.valueOrNull;
    if (current != null) {
      _steamDataController.add(
        SteamSettings(
          targetTemperature: current.targetTemperature,
          duration: current.duration,
          flow: newFlow,
        ),
      );
    }
  }

  void _publishHotWaterFlow(double newFlow) {
    final current = _hotWaterDataController.valueOrNull;
    if (current != null) {
      _hotWaterDataController.add(
        HotWaterData(
          targetTemperature: current.targetTemperature,
          duration: current.duration,
          volume: current.volume,
          flow: newFlow,
        ),
      );
    }
  }

  void _publishFlushFlow(double newFlow) {
    _publishRinseSettings(flow: newFlow);
  }

  void _publishRinseSettings({
    double? targetTemperature,
    double? duration,
    double? flow,
  }) {
    final current = _rinseStream.valueOrNull;
    if (current != null) {
      _rinseStream.add(
        RinseData(
          targetTemperature:
              targetTemperature?.toInt() ?? current.targetTemperature,
          duration: duration?.toInt() ?? current.duration,
          flow: flow ?? current.flow,
        ),
      );
    }
  }

  Future<void> requestMachineState(MachineState state) =>
      _requestMachineState(state);

  Future<void> _requestMachineState(
    MachineState state, {
    bool Function()? guardedDispatch,
  }) {
    if (state == MachineState.pistonPurge) {
      return _requestPistonPurgeStart();
    }
    if (state == MachineState.idle) {
      final device = connectedDe1();
      Future<void> write() => guardedDispatch == null
          ? device.requestState(state)
          : _dispatchGuardedState(device, state, guardedDispatch);
      final admission = _admission;
      if (admission == null) {
        _cancelPendingPistonPurgeStart();
        _guardedStartEpoch++;
        return write();
      }
      final result = admission.tryAcquireCleanupOperation(
        HostOperationKind.idle,
      );
      final lease = result.value;
      if (lease == null) throw DeviceOperationAdmissionException(result.code!);
      _cancelPendingPistonPurgeStart();
      _guardedStartEpoch++;
      return admission.trackBackend(lease, Future.sync(write));
    }
    return runDeviceWrite(
      (device) => guardedDispatch == null
          ? device.requestState(state)
          : _dispatchGuardedState(device, state, guardedDispatch),
    );
  }

  Future<void> _dispatchGuardedState(
    De1Interface device,
    MachineState state,
    bool Function() stillCurrent,
  ) {
    if (device is GuardedStateSession) {
      return device.requestGuardedState(state, stillCurrent: stillCurrent);
    }
    if (!stillCurrent()) {
      throw const GuardedStateDispatchRejectedException();
    }
    return device.requestState(state);
  }

  Future<void> _requestPistonPurgeStart() async {
    final device = connectedDe1();
    final capability = device is PistonPurgeCapability
        ? device as PistonPurgeCapability
        : null;
    if (capability == null) {
      throw const PistonPurgeUnsupportedException();
    }
    if (_pendingPistonPurgeStart != null) {
      throw const PistonPurgeStartPendingException();
    }
    final ticket = capability.beginPistonPurgeStart();
    final binding = _PendingPistonPurgeStart(
      device: device,
      ticket: ticket,
      controllerGeneration: _connectionGeneration,
    );
    _pendingPistonPurgeStart = binding;
    final Future<void> operation;
    try {
      operation = _enqueueDeviceWrite(
        (queuedDevice) async {
          if (!identical(queuedDevice, binding.device) ||
              !identical(connectedDe1OrNull, binding.device) ||
              binding.controllerGeneration != _connectionGeneration) {
            throw const PistonPurgeStartCancelledException();
          }
          await capability.dispatchPistonPurgeStart(
            ticket,
            verifyOwner: () {
              if (!identical(connectedDe1OrNull, binding.device) ||
                  binding.controllerGeneration != _connectionGeneration) {
                throw const PistonPurgeStartCancelledException();
              }
            },
          );
        },
        replayPolicy: De1ReplayPolicy.never,
        pistonPurgeStart: ticket,
      );
    } catch (_) {
      _releasePendingPistonPurgeStart(binding);
      ticket.cancel();
      rethrow;
    }
    try {
      await operation;
    } catch (error) {
      final superseded =
          !identical(connectedDe1OrNull, binding.device) ||
          binding.controllerGeneration != _connectionGeneration;
      if (error is! PistonPurgeStartCancelledException &&
          !ticket.dispatched &&
          superseded) {
        throw const PistonPurgeStartCancelledException();
      }
      rethrow;
    } finally {
      _releasePendingPistonPurgeStart(binding);
      if (!ticket.dispatched) ticket.cancel();
    }
  }

  void _releasePendingPistonPurgeStart(_PendingPistonPurgeStart binding) {
    if (identical(_pendingPistonPurgeStart, binding)) {
      _pendingPistonPurgeStart = null;
    }
  }

  void _cancelPendingPistonPurgeStart() {
    final binding = _pendingPistonPurgeStart;
    if (binding == null || binding.ticket.dispatched) return;
    _pendingPistonPurgeStart = null;
    binding.ticket.cancel();
    final queued = _pendingDeviceWrites
        .where(
          (operation) => identical(operation.pistonPurgeStart, binding.ticket),
        )
        .toList(growable: false);
    for (final operation in queued) {
      if (!_pendingDeviceWrites.remove(operation)) continue;
      if (!operation.completer.isCompleted) {
        operation.completer.completeError(
          const PistonPurgeStartCancelledException(),
        );
      }
      final lease = operation.admissionLease;
      if (lease != null) _admission?.release(lease);
    }
  }

  void _resetPendingPistonPurgeStart() {
    final binding = _pendingPistonPurgeStart;
    if (binding == null) return;
    _pendingPistonPurgeStart = null;
    if (!binding.ticket.dispatched) binding.ticket.cancel();
  }

  Future<bool> requestGuardedMachineState(
    GuardedMachineAction action, {
    required bool Function() sourceStillValid,
    required bool Function() startStillAllowed,
  }) async {
    if (action.targetState != MachineState.espresso &&
        action.targetState != MachineState.idle) {
      return false;
    }
    if ((action.targetState == MachineState.espresso &&
            (action.expectedState != MachineState.idle ||
                !action.requireInactiveGhc)) ||
        (action.targetState == MachineState.idle &&
            (action.expectedState != MachineState.espresso ||
                action.requireInactiveGhc))) {
      return false;
    }
    final device = connectedDe1OrNull;
    final generation = guardedConnectionGeneration;
    final startEpoch = _guardedStartEpoch;
    if (device == null ||
        device.deviceId != action.expectedMachineId ||
        generation != action.expectedMachineGeneration ||
        !sourceStillValid()) {
      return false;
    }
    if (action.targetState == MachineState.espresso && !startStillAllowed()) {
      return false;
    }

    final MachineState? observedState;
    try {
      observedState = await _guardedMachineState(device);
    } catch (_) {
      return false;
    }
    if (!_guardedStateMatches(device, observedState, action) ||
        !sourceStillValid() ||
        (action.targetState == MachineState.espresso &&
            startEpoch != _guardedStartEpoch)) {
      return false;
    }
    if (generation != guardedConnectionGeneration ||
        !identical(device, connectedDe1OrNull)) {
      return false;
    }

    MachineState? currentState() => _guardedStateNow(device, observedState);

    bool current(MachineState? current) =>
        generation == guardedConnectionGeneration &&
        identical(device, connectedDe1OrNull) &&
        _guardedStateMatches(device, current, action) &&
        sourceStillValid();

    if (action.targetState == MachineState.idle) {
      try {
        await _requestMachineState(
          MachineState.idle,
          guardedDispatch: () => current(currentState()),
        );
        return true;
      } on GuardedStateDispatchRejectedException {
        return false;
      } on UnsupportedError {
        return false;
      }
    }

    try {
      return await runDeviceWrite((queued) async {
        bool startCurrent() =>
            startEpoch == _guardedStartEpoch &&
            startStillAllowed() &&
            current(currentState());
        if (!identical(queued, device) || !startCurrent()) return false;
        try {
          await _dispatchGuardedState(
            queued,
            MachineState.espresso,
            startCurrent,
          );
        } on GuardedStateDispatchRejectedException {
          return false;
        } on UnsupportedError {
          return false;
        }
        return true;
      });
    } on StateError catch (error) {
      if (error.message.startsWith('Machine changed')) return false;
      rethrow;
    }
  }

  /// State evidence for a guarded action: the live session's freshest state
  /// when the machine exposes one, otherwise its current shot sample.
  Future<MachineState?> _guardedMachineState(De1Interface device) async =>
      device is GuardedStateSession
      ? device.latestMachineState
      : (await device.currentSnapshot.first).state.state;

  /// Synchronous recheck of that evidence immediately before a dispatch. A
  /// machine without live-session evidence can only be rechecked against the
  /// value observed when the action was validated.
  MachineState? _guardedStateNow(De1Interface device, MachineState? observed) =>
      device is GuardedStateSession ? device.latestMachineState : observed;

  bool _guardedStateMatches(
    De1Interface device,
    MachineState? state,
    GuardedMachineAction action,
  ) {
    try {
      if (state != action.expectedState) return false;
      if (!action.requireInactiveGhc) return true;
      final info = device.machineInfo;
      if (info.version.isEmpty ||
          info.model.isEmpty ||
          info.serialNumber.isEmpty ||
          info.version == '0' ||
          info.model == 'Unknown' ||
          info.serialNumber == '0') {
        return false;
      }
      return !info.groupHeadControllerPresent;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestMachineStateIf(
    MachineState state,
    bool Function() stillApplicable,
  ) {
    if (state == MachineState.pistonPurge) {
      return Future.error(
        const PistonPurgeUnsupportedException(
          'pistonPurge requires requestMachineState admission',
        ),
      );
    }
    return runDeviceWrite((device) async {
      if (!stillApplicable()) return false;
      await device.requestState(state);
      return true;
    });
  }

  Future<void> sendUserPresent() {
    return runDeviceWrite((device) => device.sendUserPresent());
  }

  Future<void> sendRawMessage(De1RawMessage message) async {
    final device = connectedDe1();
    final admission = _admission;
    if (admission == null) {
      device.sendRawMessage(message);
      return;
    }
    final result = admission.tryAcquireHostOperation(
      HostOperationKind.machineWrite,
    );
    final lease = result.value;
    if (lease == null) throw DeviceOperationAdmissionException(result.code!);
    await admission.trackBackend(
      lease,
      Future.sync(() => device.sendRawMessage(message)),
    );
  }

  Future<bool> requestShotStepSkip(bool Function() stillApplicable) {
    return requestMachineStateIf(MachineState.skipStep, stillApplicable);
  }

  Future<void> updateFirmware(
    Uint8List image, {
    required void Function(double progress) onProgress,
    void Function()? onStart,
  }) => _startFirmwareUpload(image, onProgress: onProgress, onStart: onStart);

  /// Starts a managed upload that evaluates [guard] once at the device's own
  /// erase dispatch boundary.
  ///
  /// The upload uses the same exclusive device-write queue, cancellation and
  /// terminal state as [updateFirmware]. It refuses a device without
  /// [ManagedFirmwareUploadCapability] or without an active session, and the
  /// admitted controller connection, device and session are re-checked before
  /// the write starts and again at the erase boundary, so a replaced connection
  /// can neither start nor approve the erase.
  ///
  /// The returned admission's cancel reaches this upload only: it does nothing
  /// after this upload ended, so a later raw, bundled or managed upload on the
  /// same machine is never cancelled by it.
  FirmwareManagedUploadAdmission updateFirmwareManaged(
    Uint8List image, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
    void Function()? onStart,
  }) {
    final device = connectedDe1();
    final boundary = _managedUploadOn(device).managedFirmwareBoundary;
    if (boundary == null) {
      throw StateError(
        'updateFirmwareManaged requires an active transport session',
      );
    }
    final managed = _ManagedFirmwareBinding(
      device: device,
      boundary: boundary,
      guard: guard,
      admittedGeneration: _connectionGeneration,
    );
    final done = _startFirmwareUpload(
      image,
      onProgress: onProgress,
      onStart: onStart,
      managed: managed,
    );
    return FirmwareManagedUploadAdmission(
      done: done,
      cancel: () => _cancelManagedFirmwareUpload(managed),
    );
  }

  ManagedFirmwareUploadCapability _managedUploadOn(De1Interface device) {
    final Object target = device;
    if (target is ManagedFirmwareUploadCapability) return target;
    throw ManagedFirmwareUploadUnsupportedException(device.deviceId);
  }

  /// Refuses a managed upload whose admitted device or transport session is no
  /// longer the one that would dispatch, before the write or `onStart` runs.
  void _refuseReassignedManagedUpload(
    De1Interface device,
    _ManagedFirmwareBinding managed,
  ) {
    if (!identical(device, managed.device)) {
      throw ManagedFirmwareUploadUnsupportedException(device.deviceId);
    }
    if (managed.admittedGeneration != _connectionGeneration) {
      throw StateError('Machine changed during device write');
    }
    if (!_sameManagedBoundary(
      _managedUploadOn(device).managedFirmwareBoundary,
      managed.boundary,
    )) {
      throw StateError(
        'The transport session changed before the managed erase was armed',
      );
    }
  }

  /// Binds the caller's guard to the admitted connection, device and session, so
  /// a guard armed for one of them cannot approve an erase dispatched after any
  /// of them was replaced or after this upload's own cancellation was requested.
  FirmwareManagedPreEraseGuard _boundManagedEraseGuard(
    De1Interface device,
    _ManagedFirmwareBinding managed,
  ) {
    return (boundary) {
      if (managed.cancellationRequested) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.cancelled,
          'the admitted managed upload was cancelled before its erase',
        );
      }
      if (managed.admittedGeneration != _connectionGeneration ||
          !identical(device, connectedDe1OrNull) ||
          !_sameManagedBoundary(boundary, managed.boundary) ||
          !_sameManagedBoundary(
            _managedUploadOn(device).managedFirmwareBoundary,
            managed.boundary,
          )) {
        throw const FirmwareManagedPreEraseRejected(
          FirmwareManagedPreEraseRejection.sessionMismatch,
          'the admitted connection is no longer bound to this erase',
        );
      }
      managed.guard(boundary);
    };
  }

  static bool _sameManagedBoundary(
    FirmwareManagedEraseBoundary? left,
    FirmwareManagedEraseBoundary? right,
  ) =>
      left != null &&
      right != null &&
      left.sessionId == right.sessionId &&
      left.connectionGeneration == right.connectionGeneration &&
      left.durableMachineId == right.durableMachineId;

  /// Cancels [managed]'s own upload and nothing else.
  ///
  /// A managed upload that the controller no longer holds is stale, so this is a
  /// no-op: an upload admitted after it, and any raw or bundled update, keeps
  /// running. The device is only asked to cancel while it is still the admitted
  /// device on the admitted connection and transport session, so a session the
  /// device replaced internally is never cancelled through the replacement.
  void _cancelManagedFirmwareUpload(_ManagedFirmwareBinding managed) {
    if (!identical(_activeManagedUpload, managed) ||
        managed.cancellationRequested) {
      return;
    }
    managed.cancellationRequested = true;
    if (_firmwareUpdatePending && !_firmwareUpdateStarted) {
      _firmwareCancellationRequested = true;
      final pending = _pendingFirmwareWrite;
      _pendingFirmwareWrite = null;
      if (pending != null && _pendingDeviceWrites.remove(pending)) {
        pending.completer.completeError(
          const FirmwareUpdateCancelledException(),
        );
      }
      return;
    }
    if (!_firmwareUpdateStarted) return;
    final device = connectedDe1OrNull;
    if (device == null ||
        !identical(device, managed.device) ||
        managed.admittedGeneration != _connectionGeneration ||
        !_sameManagedBoundary(
          _managedUploadOn(device).managedFirmwareBoundary,
          managed.boundary,
        )) {
      return;
    }
    unawaited(device.cancelFirmwareUpload().catchError((Object _) {}));
  }

  Future<void> _startFirmwareUpload(
    Uint8List image, {
    required void Function(double progress) onProgress,
    void Function()? onStart,
    _ManagedFirmwareBinding? managed,
  }) {
    if (_firmwareUpdatePending ||
        connectedDe1().firmwareUpdateState != FirmwareUpdateState.idle) {
      throw FirmwareUpdateInProgressException();
    }
    if (_activeDeviceWrite != null &&
        _pendingDeviceWrites.length >= maxPendingDeviceWrites) {
      throw De1WriteQueueFullException(maxPendingDeviceWrites);
    }
    _firmwareUpdatePending = true;
    _firmwareUpdateStarted = false;
    _firmwareCancellationRequested = false;
    _activeManagedUpload = managed;
    final firmwareStopwatch = Stopwatch()..start();
    final queued = _activeDeviceWrite != null;
    _log.fine(
      'firmware stage=admission '
      'generation=$_connectionGeneration elapsed=0ms queued=$queued',
    );
    final Future<void> operation;
    try {
      operation = runDeviceWrite((device) {
        _pendingFirmwareWrite = null;
        if (_firmwareCancellationRequested) {
          throw const FirmwareUpdateCancelledException();
        }
        if (managed != null) _refuseReassignedManagedUpload(device, managed);
        _firmwareUpdateStarted = true;
        _log.fine(
          'firmware stage=onStart '
          'generation=$_connectionGeneration '
          'elapsed=${firmwareStopwatch.elapsedMilliseconds}ms',
        );
        onStart?.call();
        if (managed == null) {
          return device.updateFirmware(image, onProgress: onProgress);
        }
        return _managedUploadOn(device).updateFirmwareManaged(
          image,
          onProgress: onProgress,
          guard: _boundManagedEraseGuard(device, managed),
        );
      }, firmwareDiagnostic: true);
      if (queued) _pendingFirmwareWrite = _pendingDeviceWrites.last;
    } catch (_) {
      _firmwareUpdatePending = false;
      _firmwareUpdateStarted = false;
      _firmwareCancellationRequested = false;
      _activeManagedUpload = null;
      rethrow;
    }
    void clearState() {
      _firmwareUpdatePending = false;
      _firmwareUpdateStarted = false;
      _firmwareCancellationRequested = false;
      _activeManagedUpload = null;
    }

    operation.then(
      (_) => clearState(),
      onError: (Object _, StackTrace _) => clearState(),
    );
    return operation;
  }

  Future<void> cancelFirmwareUpload() {
    if (_firmwareUpdatePending && !_firmwareUpdateStarted) {
      _firmwareCancellationRequested = true;
      final pending = _pendingFirmwareWrite;
      _pendingFirmwareWrite = null;
      if (pending != null && _pendingDeviceWrites.remove(pending)) {
        pending.completer.completeError(
          const FirmwareUpdateCancelledException(),
        );
        final admission = _admission;
        final lease = pending.admissionLease;
        if (admission != null && lease != null) admission.release(lease);
      }
      return Future.value();
    }
    return connectedDe1().cancelFirmwareUpload();
  }

  Future<void> dispose() async {
    _resetPendingPistonPurgeStart();
    _resetImportedWorkflowState();
    await _cancelImportedWorkflowObservation();
    _connectionGeneration++;
    _shotSettingsDebounce?.cancel();
    _shotSettingsDebounce = null;
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();
    await _de1?.dispose();
    _de1 = null;
    _settingsMachineIdentity = '';
    if (!_initSettledSubject.isClosed) _initSettledSubject.close();
    if (!_de1Controller.isClosed) _de1Controller.close();
    if (!_steamDataController.isClosed) _steamDataController.close();
    if (!_hotWaterDataController.isClosed) _hotWaterDataController.close();
    if (!_rinseStream.isClosed) _rinseStream.close();
    if (!_shotStateSubject.isClosed) _shotStateSubject.close();
  }
}
