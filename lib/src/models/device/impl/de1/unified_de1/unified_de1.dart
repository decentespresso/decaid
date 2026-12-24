import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/connection/connection_timings.dart';
import 'package:reaprime/src/models/data/pump_shaping.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/device/de1_firmwaremodel.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/de1_rawmessage.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/device_identity.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/firmware_update_state.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.utils.dart';
import 'package:reaprime/src/models/device/impl/de1/mmr_address.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/calibration_codec.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1_transport.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/cup_warmer.dart';
import 'package:reaprime/src/models/firmware_wake_window.dart';
import 'package:reaprime/src/models/device/scale_calibration.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/led_strip.dart';
import 'package:reaprime/src/models/device/managed_firmware_upload.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/ble_service_identifier.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';
import 'package:reaprime/src/models/device/transport/data_transport.dart';
import 'package:reaprime/src/models/device/transport/logical_endpoint.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/services/firmware/de1_firmware_header.dart';
import 'package:reaprime/src/services/firmware/firmware_managed_apply.dart';
import 'package:rxdart/rxdart.dart';
import 'package:uuid/uuid.dart';

part 'firmware_mmr_gate.dart';
part 'unified_de1.mmr.dart';
part 'unified_de1.calibration.dart';
part 'unified_de1.parsing.dart';
part 'unified_de1.profile.dart';
part 'unified_de1.firmware.dart';
part 'unified_de1.raw.dart';
part 'unified_de1.piston_purge.dart';
part 'integrated_scale_capability.dart';
part 'led_strip_capability.dart';
part 'scale_calibration_capability.dart';
part 'cup_warmer_capability.dart';
part 'wake_schedule_capability.dart';

enum _ProfileUploadPolicy { standard, maintenance }

final class _FirmwareCancellationToken {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get cancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

class UnifiedDe1
    implements
        De1Interface,
        CanonicalDeviceIdentity,
        ManagedFirmwareUploadCapability {
  static final BleServiceIdentifier advertisingIdentifier =
      BleServiceIdentifier.short('ffff');
  late final UnifiedDe1Transport _transport;
  final CanonicalDeviceIdentity? _transportIdentity;
  final _firmwareMmrGate = _FirmwareMmrGate();
  final Duration firmwareEraseTimeout;
  final Duration firmwareVerificationTimeout;
  final Duration calibrationTimeout;
  Future<void> _calibrationQueue = Future<void>.value();
  Future<void> _flowEstimationQueue = Future<void>.value();

  final Logger _log = Logger("DE1");

  UnifiedDe1({
    required DataTransport transport,
    this.firmwareEraseTimeout = const Duration(seconds: 60),
    this.firmwareVerificationTimeout = const Duration(seconds: 120),
    this.calibrationTimeout = const Duration(seconds: 4),
  }) : _transportIdentity = transport is CanonicalDeviceIdentity
           ? transport as CanonicalDeviceIdentity
           : null {
    _transport = UnifiedDe1Transport(
      transport: transport,
      onNotification: notifyFrom,
      onStateInfoIngress: _onRawStateInfoIngress,
      onSessionRecoveryStarted: _onTransportRecoveryStarted,
      onSessionRecovered: _onTransportRecovered,
      onSessionInvalidated: _onTransportSessionInvalidated,
    );
  }

  @override
  Stream<ConnectionState> get connectionState => _transport.connectionState;

  @visibleForTesting
  bool get debugHasCalibrationListener =>
      _transport.debugHasCalibrationListener;

  Stream<MachineSnapshot>? _snapshot;
  int _snapshotGeneration = -1;

  Stream<MachineSnapshot> _buildSnapshotStream(
    Stream<ByteData> source,
    MachineSnapshot? Function(ByteData, ByteData) parse,
  ) {
    MachineSnapshot? latestSnapshot;
    final sourceDone = Completer<void>();
    final parsed = source
        .withLatestFrom(_transport.state, (shot, state) {
          final parsed = parse(state, shot);
          final snapshot = parsed?.copyWith(
            pumpPurgeRequired: _pumpPurgeRequired,
          );
          if (snapshot != null) {
            _log.finest("new state: ${snapshot.toJson()}");
            latestSnapshot = snapshot;
          }
          return snapshot;
        })
        .where((snapshot) => snapshot != null)
        .map((snapshot) => snapshot!)
        .doOnDone(() {
          if (!sourceDone.isCompleted) sourceDone.complete();
        });
    final requirementUpdates = _pumpPurgeRequirementChanges.stream
        .map((_) {
          final latest = latestSnapshot;
          if (latest == null) return null;
          if (latest.pumpPurgeRequired == _pumpPurgeRequired) return null;
          final updated = latest.copyWith(
            pumpPurgeRequired: _pumpPurgeRequired,
          );
          latestSnapshot = updated;
          return updated;
        })
        .where((snapshot) => snapshot != null)
        .map((snapshot) => snapshot!)
        .takeUntil(sourceDone.future.asStream());
    return Rx.merge([parsed, requirementUpdates]).shareReplay(maxSize: 1);
  }

  @override
  Stream<MachineSnapshot> get currentSnapshot {
    final generation = _transport.connectionGeneration;
    if (_snapshotGeneration != generation) {
      _snapshotGeneration = generation;
      _snapshot = implementation == .bengle
          ? _buildSnapshotStream(
              _transport.bengleShotSample,
              _parseStateAndBengleShotSample,
            )
          : _buildSnapshotStream(
              _transport.shotSample,
              _parseStateAndShotSample,
            );
    }
    return _snapshot!;
  }

  MachineState? get latestMachineState {
    final stateInfo = _transport.latestStateInfo;
    if (stateInfo == null || stateInfo.lengthInBytes == 0) return null;
    return mapDe1StateInfoToMachineStateSnapshot(
      stateByte: stateInfo.getUint8(0),
      substateByte: stateInfo.lengthInBytes > 1 ? stateInfo.getUint8(1) : 0,
      bengle: implementation == .bengle,
    ).state;
  }

  @override
  String get deviceId => _transport.id;

  @override
  String? get canonicalDeviceId => _transportIdentity?.canonicalDeviceId;

  @override
  DeviceImplementation get implementation => DeviceImplementation.unifiedDe1;

  @override
  TransportType get transportType => _transport.transportType;

  bool get supportsGuardedWorkflowDispatch =>
      _transport.supportsGuardedDispatch;

  int get transportSessionGeneration => _transport.connectionGeneration;

  int get workflowImportRecoveryStartIdentity => _recoveryToken;

  MachineInfo? _info;
  MachineInfo? _rawInfo;

  MachineInfo get rawMachineInfo => _rawInfo ?? machineInfo;

  int? get rawModelValue => _connectedModelValue;

  @override
  MachineInfo get machineInfo =>
      _info ??
      MachineInfo(
        version: "0",
        model: "Unknown",
        serialNumber: "0",
        groupHeadControllerPresent: false,
        extra: {},
      );

  void applyEffectiveIdentity({required String serial, required String model}) {
    final info = _info;
    if (info == null) return;
    _rawInfo ??= info;
    _info = MachineInfo(
      version: info.version,
      model: model,
      serialNumber: serial,
      groupHeadControllerPresent: info.groupHeadControllerPresent,
      extra: info.extra,
    );
  }

  void clearEffectiveIdentity() {
    _info = _rawInfo ?? _info;
    _rawInfo = null;
  }

  @override
  Future<void> disconnect() async {
    _clearPistonPurgeSession();
    await cancelFirmwareUpload();
    await onDisconnect();
    await _transport.disconnect();
  }

  @override
  Future<void> dispose() async {
    try {
      await disconnect();
    } catch (_) {}
    _disposePumpPurgeFreshness();
    if (!_rawMessageController.isClosed) {
      _rawMessageController.close();
    }
    await _transport.dispose();
  }

  @override
  Future<int> getFanThreshhold() async {
    return await _readMMRInt(MMRItem.fanThreshold);
  }

  @override
  Future<double> getFlushFlow() async {
    return await _readMMRScaled(MMRItem.flushFlowRate);
  }

  @override
  Future<double> getFlushTemperature() async {
    return await _readMMRScaled(MMRItem.flushTemp);
  }

  @override
  Future<double> getFlushTimeout() async {
    return await _readMMRScaled(MMRItem.flushTimeout);
  }

  @override
  Future<double> getHeaterIdleTemp() async {
    return await _readMMRScaled(MMRItem.waterHeaterIdleTemp);
  }

  @override
  Future<double> getHeaterPhase1Flow() async {
    return await _readMMRScaled(MMRItem.heaterUp1Flow);
  }

  @override
  Future<double> getHeaterPhase2Flow() async {
    return await _readMMRScaled(MMRItem.heaterUp2Flow);
  }

  @override
  Future<double> getHeaterPhase2Timeout() async {
    return await _readMMRScaled(MMRItem.heaterUp2Timeout);
  }

  @override
  Future<double> getHotWaterFlow() async {
    return await _readMMRScaled(MMRItem.hotWaterFlowRate);
  }

  @override
  Future<double> getSteamFlow() async {
    return await _readMMRScaled(MMRItem.targetSteamFlow);
  }

  @override
  Future<int> getTankTempThreshold() async {
    return await _readMMRInt(MMRItem.tankTemp);
  }

  @override
  Future<bool> getUsbChargerMode() async {
    final result = await _readMMRInt(MMRItem.allowUSBCharging);
    return result == 1;
  }

  @override
  Future<double> getFlowEstimation() async {
    final generation = _transport.connectionGeneration;
    final epoch = _flowEstimationEpoch;
    final double value;
    try {
      value = await _readMMRScaled(MMRItem.calFlowEst);
    } catch (_) {
      if (_flowEstimationSessionUnchanged(generation, epoch)) {
        _cachedFlowEstimation = null;
        _cachedFlowEstimationGeneration = generation;
      }
      rethrow;
    }
    if (_flowEstimationSessionUnchanged(generation, epoch)) {
      _rememberFlowEstimation(value, generation);
    }
    return value;
  }

  @override
  double? get cachedFlowEstimation {
    if (_cachedFlowEstimationGeneration != _transport.connectionGeneration) {
      return null;
    }
    return _cachedFlowEstimation;
  }

  bool _flowEstimationSessionUnchanged(int generation, int epoch) =>
      generation == _transport.connectionGeneration &&
      epoch == _flowEstimationEpoch;

  void _rememberFlowEstimation(double value, int generation) {
    _cachedFlowEstimation = value;
    _cachedFlowEstimationGeneration = generation;
  }

  void _forgetFlowEstimation() {
    ++_flowEstimationEpoch;
    _cachedFlowEstimation = null;
    _cachedFlowEstimationGeneration = -1;
    _recoveryStartOwner = null;
    _recoveredGeneration = -1;
  }

  Future<void> _refreshFlowEstimation() async {
    try {
      await getFlowEstimation();
    } catch (e) {
      _log.warning('Could not read flow calibration: $e');
    }
  }

  bool _automaticObservationLive(Object? owner, int generation) =>
      _sessionActive &&
      identical(_sessionOwner, owner) &&
      generation >= 0 &&
      generation == _transport.connectionGeneration;

  Future<bool> _observeFlowEstimationAutomatically() async {
    if (!_sessionActive) return false;
    final owner = _sessionOwner;
    final generation = _recoveredGeneration;
    try {
      return await _firmwareMmrGate.runMmr(() async {
        if (!_automaticObservationLive(owner, generation)) return false;
        final List<int> response;
        try {
          response = await _mmrReadRawPermitted(
            MMRItem.calFlowEst.address,
            label: MMRItem.calFlowEst.name,
          );
        } catch (_) {
          if (_automaticObservationLive(owner, generation)) {
            _cachedFlowEstimation = null;
            _cachedFlowEstimationGeneration = generation;
          }
          rethrow;
        }
        if (!_automaticObservationLive(owner, generation)) return false;
        _rememberFlowEstimation(
          _unpackMMRInt(response).toDouble() * MMRItem.calFlowEst.readScale,
          generation,
        );
        return true;
      });
    } catch (e) {
      _log.warning('Could not read flow calibration automatically: $e');
      return false;
    }
  }

  static const _maxRecoveryRefreshAttempts = 2;

  bool _recoveryRefreshRunning = false;
  bool _recoveryRefreshQueued = false;

  void _onTransportSessionInvalidated() {
    _clearPistonPurgeSession();
  }

  void _onTransportRecoveryStarted(int token) {
    _clearPistonPurge();
    _resetPumpPurgeFreshness();
    if (!_sessionActive) return;
    _recoveryToken = token;
    _recoveryStartOwner = _sessionOwner;
    _recoveredGeneration = -1;
  }

  void _onTransportRecovered(int token) {
    if (token != _recoveryToken) return;
    if (!_sessionActive || !identical(_sessionOwner, _recoveryStartOwner)) {
      return;
    }
    _recoveredGeneration = _transport.connectionGeneration;
    ++_recoverySequence;
    final owner = _sessionOwner!;
    final generation = _recoveredGeneration;
    final epoch = _pistonPurgeEpoch;
    if (!identical(_connectingSessionOwner, owner)) {
      unawaited(_renegotiatePistonPurgeAfterRecovery(owner, generation, epoch));
    }
    if (_recoveryRefreshRunning) {
      _recoveryRefreshQueued = true;
      return;
    }
    unawaited(_runRecoveryRefresh());
  }

  Future<void> _runRecoveryRefresh() async {
    _recoveryRefreshRunning = true;
    var owner = _sessionOwner;
    var attempt = 0;
    try {
      while (true) {
        _recoveryRefreshQueued = false;
        ++attempt;
        final observed = await _observeFlowEstimationAutomatically();
        if (observed) return;
        if (!_recoveryRefreshQueued) return;
        if (!identical(_sessionOwner, owner)) {
          owner = _sessionOwner;
          attempt = 0;
          continue;
        }
        if (attempt >= _maxRecoveryRefreshAttempts) return;
      }
    } finally {
      _recoveryRefreshRunning = false;
      _recoveryRefreshQueued = false;
    }
  }

  @override
  Future<int> getSteamPurgeMode() async {
    return await _readMMRInt(MMRItem.steamPurgeMode);
  }

  Future<De1MachineSettings> getCoalescedMachineSettings({
    bool fanTank = true,
    bool flush = true,
    bool purgeUsb = false,
  }) async {
    assert(
      MMRItem.tankTemp.address == MMRItem.fanThreshold.address + 4,
      'fanThreshold/tankTemp are no longer consecutive MMR words',
    );
    assert(
      MMRItem.flushTemp.address == MMRItem.flushFlowRate.address + 4 &&
          MMRItem.flushTimeout.address == MMRItem.flushFlowRate.address + 8 &&
          MMRItem.hotWaterFlowRate.address ==
              MMRItem.flushFlowRate.address + 12,
      'flush/hot-water words are no longer consecutive MMR words',
    );
    assert(
      MMRItem.allowUSBCharging.address == MMRItem.steamPurgeMode.address + 4,
      'steam-purge/USB words are no longer consecutive MMR words',
    );
    final fanWords = fanTank
        ? await _mmrReadWords(
            MMRItem.fanThreshold.address,
            wordCount: 2,
            label: 'machineSettings/fan',
          )
        : null;
    final fanThreshold = fanWords?[0] ?? await getFanThreshhold();
    final tankTempThreshold = fanWords?[1] ?? await getTankTempThreshold();
    final steamWords = await _mmrReadWords(
      MMRItem.targetSteamFlow.address,
      wordCount: 1,
      label: 'machineSettings/steam',
    );
    final steamFlow = steamWords[0] * MMRItem.targetSteamFlow.readScale;
    final flushWords = flush
        ? await _mmrReadWords(
            MMRItem.flushFlowRate.address,
            wordCount: 4,
            label: 'machineSettings/flush',
          )
        : null;
    final flushFlow = flushWords == null
        ? await getFlushFlow()
        : flushWords[0] * MMRItem.flushFlowRate.readScale;
    final flushTemperature = flushWords == null
        ? await getFlushTemperature()
        : flushWords[1] * MMRItem.flushTemp.readScale;
    final flushTimeout = flushWords == null
        ? await getFlushTimeout()
        : flushWords[2] * MMRItem.flushTimeout.readScale;
    final hotWaterFlow = flushWords == null
        ? await getHotWaterFlow()
        : flushWords[3] * MMRItem.hotWaterFlowRate.readScale;
    final purgeWords = purgeUsb
        ? await _mmrReadWords(
            MMRItem.steamPurgeMode.address,
            wordCount: 2,
            label: 'machineSettings/purgeUsb',
          )
        : null;
    final steamPurgeMode = purgeWords?[0] ?? await getSteamPurgeMode();
    final usbChargerMode = purgeWords == null
        ? await getUsbChargerMode()
        : purgeWords[1] == 1;
    return De1MachineSettings(
      fanThreshold: fanThreshold,
      tankTempThreshold: tankTempThreshold,
      steamFlow: steamFlow,
      flushFlow: flushFlow,
      flushTemperature: flushTemperature,
      flushTimeout: flushTimeout,
      hotWaterFlow: hotWaterFlow,
      steamPurgeMode: steamPurgeMode,
      usbChargerMode: usbChargerMode,
    );
  }

  Future<De1AdvancedMachineSettings> getCoalescedAdvancedMachineSettings({
    bool heater = true,
  }) async {
    assert(
      MMRItem.heaterUp2Flow.address == MMRItem.heaterUp1Flow.address + 4 &&
          MMRItem.waterHeaterIdleTemp.address ==
              MMRItem.heaterUp1Flow.address + 8,
      'heater phase/idle words are no longer consecutive MMR words',
    );
    final heaterWords = heater
        ? await _mmrReadWords(
            MMRItem.heaterUp1Flow.address,
            wordCount: 3,
            label: 'advancedSettings/heater',
          )
        : null;
    final heaterPhase1Flow = heaterWords == null
        ? await getHeaterPhase1Flow()
        : heaterWords[0] * MMRItem.heaterUp1Flow.readScale;
    final heaterPhase2Flow = heaterWords == null
        ? await getHeaterPhase2Flow()
        : heaterWords[1] * MMRItem.heaterUp2Flow.readScale;
    final heaterIdleTemp = heaterWords == null
        ? await getHeaterIdleTemp()
        : heaterWords[2] * MMRItem.waterHeaterIdleTemp.readScale;
    final timeoutWords = await _mmrReadWords(
      MMRItem.heaterUp2Timeout.address,
      wordCount: 1,
      label: 'advancedSettings/heaterTimeout',
    );
    return De1AdvancedMachineSettings(
      heaterPhase1Flow: heaterPhase1Flow,
      heaterPhase2Flow: heaterPhase2Flow,
      heaterIdleTemp: heaterIdleTemp,
      heaterPhase2Timeout: timeoutWords[0] * MMRItem.heaterUp2Timeout.readScale,
    );
  }

  @override
  String get name => "DE1";
  int _voltage = -1;
  int _refillKitDetected = -1;
  De1RefillKitSettings _refillKitSetting = De1RefillKitSettings.auto;
  double? _cachedFlowEstimation;
  int _cachedFlowEstimationGeneration = -1;
  int _flowEstimationEpoch = 0;
  Object? _sessionOwner;
  Object? _connectingSessionOwner;
  String? _managedFirmwareSessionToken;
  int _recoveryToken = 0;
  Object? _recoveryStartOwner;
  int _recoveredGeneration = -1;
  int _recoverySequence = 0;
  int? _connectedModelValue;
  bool _pistonPurgeNegotiated = false;
  bool _pistonPurgeReady = false;
  Object? _pistonPurgeOwner;
  Object? _pistonPurgeInitOwner;
  int _pistonPurgeGeneration = -1;
  int _pistonPurgeSupportedEpoch = -1;
  int _pistonPurgeEpoch = 0;
  _UnifiedDe1PistonPurgeStartTicket? _pistonPurgeStart;
  Completer<void>? _pistonPurgeOptInDone;
  Object? _pistonPurgeOptInOwner;
  int _pistonPurgeOptInGeneration = -1;

  bool? _pumpPurgeRequired;
  int _pumpPurgeRequirementSeq = 0;
  int _pumpPurgeHintSeq = 0;
  MachineStateSnapshot? _pumpPurgeLatestIngressState;
  bool _pumpPurgeInRawPurgeState = false;
  bool _pumpPurgeInRawAirPurge = false;
  int? _pumpPurgeLastRawSubstateByte;
  Future<PistonPurgeStatus>? _pumpPurgeStatusInFlight;
  _PumpPurgeStatusAttempt? _pumpPurgeStatusAttempt;
  bool _pumpPurgeRefreshQueued = false;
  bool _pumpPurgeStatusQuarantined = false;
  Object? _pumpPurgeQuarantineOwner;
  int _pumpPurgeQuarantineGeneration = -1;
  StreamSubscription<ByteData>? _pumpPurgeLateReplySub;
  Timer? _pumpPurgeParkTimer;
  bool _pumpPurgeSnapshotUpdateScheduled = false;
  final StreamController<void> _pumpPurgeRequirementChanges =
      StreamController<void>.broadcast();

  bool get _sessionActive => _sessionOwner != null;

  @protected
  int get connectedModelValue => _connectedModelValue!;

  /// True when this machine should be driven as a Bengle — by the class picked
  /// at discovery OR by the v13Model the firmware reported. Either alone is
  /// insufficient: a `Bengle` instance has not read v13Model before onConnect,
  /// and a name-picked `UnifiedDe1` that turns out to report v13Model >= 128
  /// still speaks protocol v2 on the wire. Reads false until onConnect has
  /// learned the model, which is why the profile gate is fail-closed.
  bool get isBengle =>
      isBengleModelValue(_connectedModelValue ?? 0) ||
      implementation == DeviceImplementation.bengle;

  @protected
  Object? get currentPistonPurgeSessionOwner => _sessionOwner;

  void _ensureConnectOwner(Object owner) {
    if (!identical(_sessionOwner, owner)) {
      throw const PistonPurgeSessionChangedException();
    }
  }

  @override
  Future<void> onConnect() => connectSession(Object());

  @protected
  Future<void> connectSession(Object owner) async {
    initRawStream();
    _sessionOwner = owner;
    _connectingSessionOwner = owner;
    _managedFirmwareSessionToken = const Uuid().v4();
    _forgetFlowEstimation();
    _clearPistonPurgeSession();
    try {
      await _transport.connect();
      _ensureConnectOwner(owner);

      _currentProfile = null;
      clearEffectiveIdentity();

      if (_info != null) {
        if (_sessionActive) await _refreshFlowEstimation();
        _ensureConnectOwner(owner);
        if (_sessionActive && _shouldNegotiatePistonPurge()) {
          await _negotiatePistonPurgeOnConnect(
            owner: owner,
            generation: _transport.connectionGeneration,
            epoch: _pistonPurgeEpoch,
            alwaysWritePresence: false,
          );
        }
        return;
      }

      final model = _unpackMMRInt(await _mmrRead(MMRItem.v13Model));
      _connectedModelValue = model;
      if (isBengleModelValue(model) && implementation != .bengle) {
        _log.warning(
          'Device model $model indicates Bengle hardware; '
          'continuing in degraded DE1-compatible mode.',
        );
      }
      final ghcInfo = _unpackMMRInt(await _mmrRead(MMRItem.ghcInfo));
      final serial = _unpackMMRInt(await _mmrRead(MMRItem.serialN));
      final firmware = _unpackMMRInt(await _mmrRead(MMRItem.cpuFirmwareBuild));
      _voltage = _unpackMMRInt(await _mmrRead(MMRItem.heaterV));
      _refillKitDetected = _unpackMMRInt(
        await _mmrRead(MMRItem.refillKitPresent),
      );
      // Per-frame Power/Lever/HOLD/power-exit capability bitmask. Only firmware
      // that implements the new pump modes defines this register; stock firmware
      // and every DE1 do not. ANY failure — timeout, short buffer, or a stray word
      // with bits outside 0xF — must yield 0, so the read can never hang or fail
      // the connect flow and the arm-time refusal gate then fail-closes on any
      // new-mode step.
      final profileModeCaps = isBengle ? await _readProfileModeCaps() : 0;
      if (_sessionActive) await _refreshFlowEstimation();
      _ensureConnectOwner(owner);

      _info = MachineInfo(
        version: "$firmware",
        model: DecentMachineModel.fromInt(model).name,
        serialNumber: "$serial",
        groupHeadControllerPresent: (ghcInfo & 0x04) > 1,
        extra: {
          'refillKit': (_refillKitDetected & 0x01) != 0,
          'voltage': _voltage,
          // Surfaced through /api/v1/machine/info and read by the
          // profile-upload refusal gate.
          'profileModeCaps': profileModeCaps,
        },
      );

      _log.info("Info: ${_info!.toJson()}");

      await _mmrWrite(MMRItem.refillKitPresent, [
        De1RefillKitSettings.auto.hex,
      ]);
      _refillKitSetting = De1RefillKitSettings.auto;

      if (_shouldNegotiatePistonPurge()) {
        await _negotiatePistonPurgeOnConnect(
          owner: owner,
          generation: _transport.connectionGeneration,
          epoch: _pistonPurgeEpoch,
          alwaysWritePresence: true,
        );
      } else {
        await enableUserPresenceFeature();
      }
    } catch (_) {
      if (identical(_sessionOwner, owner)) {
        _sessionOwner = null;
        _managedFirmwareSessionToken = null;
        _forgetFlowEstimation();
        _clearPistonPurgeSession();
      }
      rethrow;
    } finally {
      if (identical(_connectingSessionOwner, owner)) {
        _connectingSessionOwner = null;
      }
    }
  }

  static const _profileModeCapsAttemptTimeout = Duration(seconds: 4);

  /// Outer bound on the ProfileModeCaps read, longer than the one attempt.
  static const _profileModeCapsReadTimeout = Duration(milliseconds: 4500);

  /// Read the ProfileModeCaps bitmask, fail-closed to 0.
  /// Every failure mode collapses to 0 (no new modes offered): a missing
  /// register (timeout/omit on firmware without the capability), a short
  /// buffer, or a stray word with bits outside the defined 0xF mask. The source
  /// read's late retry-timeout is swallowed (`catchError`) so it can never
  /// surface as an unhandled async error after the outer timeout wins.
  ///
  /// The mask is 0xF (bit0 Power / bit1 Lever / bit2 HOLD / bit3 power exit) and
  /// MUST track the highest defined capability bit: a power-exit-capable machine
  /// returns 0xF, and a mask left at 0x7 would treat that legitimate word as
  /// garbage and zero it, hiding Power/Lever/HOLD/power-exit entirely. This is
  /// why the mask MUST widen to 0xF before any firmware advertises bit3. Bits
  /// above 0xF remain undefined and still fail-close to 0.
  Future<int> _readProfileModeCaps() async {
    try {
      final caps =
          await _mmrRead(
                MMRItem.profileModeCaps,
                timeout: _profileModeCapsAttemptTimeout,
                retries: 0,
              )
              .then(_unpackMMRInt)
              .catchError((Object _) => 0)
              .timeout(_profileModeCapsReadTimeout, onTimeout: () => 0);
      if (caps < 0 || (caps & ~0xF) != 0) return 0;
      return caps;
    } catch (_) {
      return 0;
    }
  }

  Future<void> onDisconnect() async {
    _sessionOwner = null;
    _managedFirmwareSessionToken = null;
    _forgetFlowEstimation();
    _clearPistonPurgeSession();
  }

  final StreamController<De1RawMessage> _rawMessageController =
      StreamController.broadcast();

  @override
  Stream<De1RawMessage> get rawOutStream => _rawMessageController.stream;

  @override
  Stream<bool> get ready => _transport.connectionState
      .map((state) => state == ConnectionState.connected)
      .asBroadcastStream();

  static const int _kColdMaintenancePromotionMinFwBuild = 1356;

  static const Profile _onestepColdProfile = Profile(
    version: '1.0',
    title: 'onestep_cold',
    notes: 'cold maintenance workaround (reaprime)',
    author: 'reaprime',
    beverageType: BeverageType.espresso,
    steps: [
      ProfileStepPressure(
        name: 'onestep_cold',
        transition: TransitionType.fast,
        volume: 0.0,
        seconds: 1.0,
        temperature: 1.0,
        sensor: TemperatureSensor.coffee,
        pressure: 0.0,
      ),
    ],
    targetVolumeCountStart: 0,
    tankTemperature: 0,
  );

  @override
  Future<void> requestState(MachineState newState) async {
    if (newState == MachineState.pistonPurge) {
      throw const PistonPurgeUnsupportedException();
    }
    if (newState == MachineState.idle) {
      _cancelOwnedPistonPurgeStart();
    }
    await _prepareColdMaintenanceWorkaround(newState);
    final Uint8List data = Uint8List(1);
    data[0] = De1StateEnum.fromMachineState(newState).hexValue;
    await _transport.writeWithResponse(Endpoint.requestedState, data);
  }

  Future<void> _prepareColdMaintenanceWorkaround(MachineState state) async {
    final isMaintenance =
        state == MachineState.airPurge ||
        state == MachineState.descaling ||
        state == MachineState.cleaning;
    if (!isMaintenance) return;
    final snapshot = await currentSnapshot.first;
    final s = snapshot.state.state;
    final isCold =
        s == MachineState.preheating ||
        s == MachineState.heating ||
        snapshot.state.substate == MachineSubstate.preparingForShot;
    final ghcPresent = machineInfo.groupHeadControllerPresent;
    final fwBuild = int.tryParse(machineInfo.version) ?? 0;
    if (!(isCold &&
        ghcPresent &&
        fwBuild < _kColdMaintenancePromotionMinFwBuild)) {
      return;
    }
    _log.info(
      'Cold maintenance ($state) on GHC + old FW build $fwBuild: '
      'applying onestep_cold workaround (1C profile, tank threshold 0 via '
      'profile.tankTemperature)',
    );
    await _enqueueProfileUpload(
      _onestepColdProfile,
      _ProfileUploadPolicy.maintenance,
    );
    await Future.delayed(const Duration(seconds: 1));
  }

  final StreamController<De1RawMessage> _rawInputController =
      StreamController();

  bool _rawStreamInitialized = false;
  @override
  void sendRawMessage(De1RawMessage message) {
    _rawInputController.add(message);
  }

  @override
  Future<void> setFanThreshhold(int temp) async {
    await _writeMMRInt(MMRItem.fanThreshold, temp);
  }

  @override
  Future<void> setFlushFlow(double newFlow) async {
    await _writeMMRScaled(MMRItem.flushFlowRate, newFlow);
  }

  @override
  Future<void> setFlushTemperature(double newTemp) async {
    await _writeMMRScaled(MMRItem.flushTemp, newTemp);
  }

  @override
  Future<void> setFlushTimeout(double newTimeout) async {
    await _writeMMRScaled(MMRItem.flushTimeout, newTimeout);
  }

  @override
  Future<void> setHeaterIdleTemp(double val) async {
    await _writeMMRScaled(MMRItem.waterHeaterIdleTemp, val);
  }

  @override
  Future<void> setHeaterPhase1Flow(double val) async {
    await _writeMMRScaled(MMRItem.heaterUp1Flow, val);
  }

  @override
  Future<void> setHeaterPhase2Flow(double val) async {
    await _writeMMRScaled(MMRItem.heaterUp2Flow, val);
  }

  @override
  Future<void> setHeaterPhase2Timeout(double val) async {
    await _writeMMRScaled(MMRItem.heaterUp2Timeout, val);
  }

  @override
  Future<void> setHotWaterFlow(double newFlow) async {
    await _writeMMRScaled(MMRItem.hotWaterFlowRate, newFlow);
  }

  Profile? _currentProfile;

  _ProfileUploadPolicy? _currentProfilePolicy;

  Future<void> _profileUploadQueue = Future.value();

  @override
  Future<void> setProfile(Profile profile) =>
      _enqueueProfileUpload(profile, _ProfileUploadPolicy.standard);

  Future<void> _enqueueProfileUpload(
    Profile profile,
    _ProfileUploadPolicy policy,
  ) {
    final upload = _profileUploadQueue.then(
      (_) => _uploadProfileLocked(profile, policy),
    );
    _profileUploadQueue = upload.catchError((_) {});
    return upload;
  }

  /// Refuse to upload a profile that uses a per-frame Power/Lever step, a HOLD
  /// transition, or a cross-variable power exit to a machine that cannot run it
  /// — either the device is not a Bengle (the modes reinterpret the base-frame
  /// U8D1 SetVal as watts / P0, latch a live measurement for HOLD, or compare
  /// hydraulic watts for a power exit — all protocol-v2 semantics) or its
  /// firmware did not advertise the matching capability bit (bit0 Power, bit1
  /// Lever, bit2 HOLD, bit3 power exit). A HOLD-capable machine returns 0x7, a
  /// power-exit-capable machine 0xF; stock firmware and every DE1 return 0 (see
  /// [onConnect]), so this fail-closes. A power exit is an orthogonal per-step
  /// property (any step type can carry one), so it gets its own predicate and
  /// its own bit — pressure/flow cross-exits stay ungated, since they already
  /// run on a stock DE1. Thrown as a [ProfileModeUnsupportedException] (a
  /// PERMANENT refusal for the connection) so the REST boundary surfaces a clean
  /// 400 instead of a silent mis-command (watts read as bar, a P0 as constant
  /// pressure), and so `WorkflowDeviceSync` parks instead of retrying forever.
  void _assertProfileModeSupported(Profile profile) {
    final leverHoldIndex = profile.steps.indexWhere(
      (s) => s is ProfileStepLever && s.transition == TransitionType.hold,
    );
    if (leverHoldIndex >= 0) {
      final step = profile.steps[leverHoldIndex];
      throw ProfileModeUnsupportedException(
        'Step ${leverHoldIndex + 1} ("${step.name}") of profile '
        '"${profile.title}" is a Lever step with a HOLD transition. A Lever '
        'step sets its own pressure curve and cannot latch the previous '
        'step\'s value. Use the smooth or fast transition on a Lever step.',
      );
    }
    final hasPower = profile.steps.any((s) => s is ProfileStepPower);
    final hasLever = profile.steps.any((s) => s is ProfileStepLever);
    // A HOLD step is any pressure/flow/power step with `transition:hold`. A
    // LEVER step never takes HOLD (the editor forces JUMP on lever, and the
    // encoder writes it as a plain lever), so it is covered by [hasLever].
    final hasHold = profile.steps.any(
      (s) => s.transition == TransitionType.hold && s is! ProfileStepLever,
    );
    // A power exit is orthogonal to the step type: any step may carry one.
    final hasPowerExit = profile.steps.any(
      (s) => s.exit?.type == ExitType.power,
    );
    if (!hasPower && !hasLever && !hasHold && !hasPowerExit) return;

    // HOLD on the FIRST step is invalid on EVERY machine — there is no previous
    // step whose achieved value could be latched. Refuse it up front (before
    // the caps/Bengle checks); the editor also disables HOLD on step 1, and the
    // firmware falls back to the benign base frame as a last resort.
    if (hasHold &&
        profile.steps.isNotEmpty &&
        profile.steps.first.transition == TransitionType.hold &&
        profile.steps.first is! ProfileStepLever) {
      throw ProfileModeUnsupportedException(
        'The first step of profile "${profile.title}" uses a HOLD transition, '
        'but HOLD latches the value achieved at the exit of the PREVIOUS step '
        'and the first step has no previous step. Remove HOLD from the first '
        'step (it can only follow another step).',
      );
    }

    // "Power", "Power and Lever", "Power, Lever and HOLD".
    String andJoin(List<String> xs) => xs.length <= 1
        ? xs.join()
        : '${xs.sublist(0, xs.length - 1).join(', ')} and ${xs.last}';
    // Describe each refused capability with the RIGHT noun: Power and Lever are
    // pump MODES, HOLD is a TRANSITION, a power exit is an EXIT CONDITION (never
    // a "pump mode"). e.g. "Power and Lever pump modes and the HOLD transition
    // and the power exit condition".
    String describe(List<String> pumpModes, bool hold, bool powerExit) {
      final parts = <String>[
        if (pumpModes.isNotEmpty)
          '${andJoin(pumpModes)} pump mode${pumpModes.length > 1 ? 's' : ''}',
        if (hold) 'HOLD transition',
        if (powerExit) 'power exit condition',
      ];
      return parts.join(' and the ');
    }

    // Refuse a non-Bengle BEFORE any BLE write — these modes are protocol-v2 by
    // definition. This also closes a garbage-caps hole: a stock DE1 whose
    // out-of-range MMR read of the register happened to answer with a mask that
    // passes the check below would otherwise reach the encoder's ext-loop guard
    // only AFTER header + base frames were on the wire, stranding a half-written
    // profile. The ext-loop isBengle guard stays as belt-and-suspenders.
    if (!isBengle) {
      final desc = describe(
        [if (hasPower) 'Power', if (hasLever) 'Lever'],
        hasHold,
        hasPowerExit,
      );
      final count =
          (hasPower ? 1 : 0) +
          (hasLever ? 1 : 0) +
          (hasHold ? 1 : 0) +
          (hasPowerExit ? 1 : 0);
      throw ProfileModeUnsupportedException(
        'This machine is not a Bengle; the $desc used by profile '
        '"${profile.title}" require${count == 1 ? 's' : ''} Bengle firmware '
        '(protocol v2).',
      );
    }
    _assertPowerStepCapsEncodable(profile);
    _assertPowerExitsInRange(profile);
    final caps = (machineInfo.extra['profileModeCaps'] as int?) ?? 0;
    final missingModes = <String>[];
    if (hasPower && (caps & 0x1) == 0) missingModes.add('Power');
    if (hasLever && (caps & 0x2) == 0) missingModes.add('Lever');
    final missingHold = hasHold && (caps & 0x4) == 0;
    final missingPowerExit = hasPowerExit && (caps & 0x8) == 0;
    if (missingModes.isEmpty && !missingHold && !missingPowerExit) return;
    throw ProfileModeUnsupportedException(
      'This machine does not support the '
      '${describe(missingModes, missingHold, missingPowerExit)} '
      'used by profile "${profile.title}" — the firmware did not advertise the '
      'capability (ProfileModeCaps bit missing). Update the machine firmware '
      'to run these profiles.',
    );
  }

  void _assertPowerStepCapsEncodable(Profile profile) {
    for (var i = 0; i < profile.steps.length; i++) {
      final step = profile.steps[i];
      if (step is! ProfileStepPower) continue;
      final cap = step.limiter?.value ?? 0;
      if (!cap.isFinite || _encodeFlowPressure(cap) == 0) {
        throw ProfileModeUnsupportedException(
          'The pressure cap of power step ${i + 1} "${step.name}" in profile '
          '"${profile.title}" is $cap bar. It must be a finite number of at '
          'least 0.05 bar, or the machine gets a pressure cap of 0.',
        );
      }
    }
  }

  void _assertPowerExitsInRange(Profile profile) {
    const maxPowerExitWatts = 25.5;
    for (var i = 0; i < profile.steps.length; i++) {
      final exit = profile.steps[i].exit;
      if (exit == null || exit.type != ExitType.power) continue;
      final watts = exit.value;
      if (!(watts >= 0 && watts <= maxPowerExitWatts)) {
        throw ProfileModeUnsupportedException(
          'The power exit value of step ${i + 1} '
          '"${profile.steps[i].name}" in profile "${profile.title}" is '
          '$watts W. It must be in the range 0 to $maxPowerExitWatts W.',
        );
      }
    }
  }

  Future<void> _uploadProfileLocked(
    Profile profile,
    _ProfileUploadPolicy policy,
  ) async {
    // Fail-closed before any BLE write.
    _assertProfileModeSupported(profile);
    if (_currentProfile == profile && _currentProfilePolicy == policy) {
      return;
    }
    _currentProfile = null;
    _currentProfilePolicy = null;
    await _sendProfile(profile, policy);
    _currentProfile = profile;
    _currentProfilePolicy = policy;
    await Future.delayed(ConnectionTimings.profileDownloadGuard);
  }

  @override
  Future<void> setSteamFlow(double newFlow) async {
    await _writeMMRScaled(MMRItem.targetSteamFlow, newFlow);
  }

  @override
  Future<void> setTankTempThreshold(int temp) async {
    await _writeMMRInt(MMRItem.tankTemp, temp);
  }

  @override
  Future<void> setUsbChargerMode(bool t) async {
    await _writeMMRInt(MMRItem.allowUSBCharging, t ? 1 : 0);
  }

  @override
  Future<void> setFlowEstimation(double multiplier) {
    ++_flowEstimationEpoch;
    final operation = _flowEstimationQueue.then(
      (_) => _setFlowEstimationLocked(multiplier),
    );
    _flowEstimationQueue = operation.catchError((_) {});
    return operation;
  }

  Future<void> _setFlowEstimationLocked(double multiplier) async {
    final epoch = _flowEstimationEpoch;
    final rawValue = _scaledClampedMMRInt(MMRItem.calFlowEst, multiplier);
    final effective = rawValue.toDouble() * MMRItem.calFlowEst.readScale;
    var dispatchGeneration = -1;
    var dispatchRecoverySequence = 0;
    await _firmwareMmrGate.runMmr(() async {
      dispatchGeneration = _transport.connectionGeneration;
      dispatchRecoverySequence = _recoverySequence;
      await _mmrWriteRawPermitted(
        MMRItem.calFlowEst.address,
        _packMMRInt(rawValue),
        label: MMRItem.calFlowEst.name,
      );
    });
    if (epoch != _flowEstimationEpoch) return;
    ++_flowEstimationEpoch;
    if (dispatchRecoverySequence != _recoverySequence) {
      await _observeFlowEstimationAutomatically();
      return;
    }
    if (dispatchGeneration == _transport.connectionGeneration) {
      _rememberFlowEstimation(effective, dispatchGeneration);
    }
  }

  @override
  Future<De1Calibration> readCalibration(
    De1CalibrationTarget target, {
    De1CalibrationSource source = De1CalibrationSource.current,
  }) async {
    final factory = source == De1CalibrationSource.factory;
    final command = factory
        ? De1CalibrationCodec.factoryReadCommand
        : De1CalibrationCodec.readCommand;
    final packet = await _calibrationRequest(
      De1CalibrationCodec.encodeRead(target, factory: factory),
      command: command,
      target: target,
    );
    return De1Calibration(
      target: packet.target,
      de1ReportedValue: packet.de1ReportedValue,
      measuredValue: packet.measuredValue,
    );
  }

  @override
  Future<void> writeCalibration(De1Calibration calibration) async {
    // DE1app unblocks its command queue on the BLE write event, not on an
    // A012 notification; mirror that by completing on the transport write
    // acknowledgement. A012 frames are processed only by read requests.
    await _transport.writeWithResponse(
      Endpoint.calibration,
      De1CalibrationCodec.encodeWrite(calibration),
    );
  }

  @override
  Future<void> setSteamPurgeMode(int mode) async {
    await _writeMMRInt(MMRItem.steamPurgeMode, mode);
  }

  @override
  Future<void> enableUserPresenceFeature() async {
    if (implementation != DeviceImplementation.bengle) {
      await _writeMMRInt(
        MMRItem.appFeatureFlags,
        _appFeatureFlagsWord(includePistonPurge: false),
      );
      return;
    }
    final owner = _sessionOwner;
    if (owner == null) {
      throw const DeviceNotConnectedException.machine();
    }
    final generation = _transport.connectionGeneration;
    final epoch = _pistonPurgeEpoch;
    final pendingOptIn = _pistonPurgeOptInDone;
    if (pendingOptIn != null &&
        identical(_pistonPurgeOptInOwner, owner) &&
        _pistonPurgeOptInGeneration == generation) {
      await pendingOptIn.future;
    }
    if (!identical(_sessionOwner, owner) ||
        _transport.connectionGeneration != generation) {
      throw const PistonPurgeSessionChangedException();
    }
    final includePistonPurge =
        _pistonPurgeNegotiatedSessionCurrent &&
        identical(_pistonPurgeOwner, owner) &&
        _pistonPurgeGeneration == generation &&
        _pistonPurgeSupportedEpoch == epoch;
    await _writeAppFeatureFlagsBound(
      owner,
      generation,
      epoch,
      _appFeatureFlagsWord(includePistonPurge: includePistonPurge),
      allowUnguardedDispatch: !includePistonPurge,
    );
  }

  @override
  Future<void> sendUserPresent() async {
    await _writeMMRInt(MMRItem.userPresent, 1);
  }

  @override
  Future<void> setRefillLevel(int newRefillLevel) async {
    ByteData value = ByteData(4);
    try {
      value.setUint16(0, 0, Endian.big);
      value.setUint16(2, newRefillLevel * 256, Endian.big);
      await _transport.writeWithResponse(
        Endpoint.waterLevels,
        value.buffer.asUint8List(),
      );
    } catch (e) {
      _log.severe("failed to set water warning", e);
      rethrow;
    }
  }

  @override
  Stream<De1ShotSettings> get shotSettings =>
      _transport.shotSettings.map(_parseShotSettings).distinct();

  @override
  DeviceType get type => DeviceType.machine;

  _FirmwareCancellationToken? _fwCancelToken;
  FirmwareUpdateState _firmwareUpdateState = FirmwareUpdateState.idle;

  @override
  FirmwareUpdateState get firmwareUpdateState => _firmwareUpdateState;

  @override
  Future<void> updateFirmware(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
  }) => _startFirmwareUpload(fwImage, onProgress);

  @override
  FirmwareManagedEraseBoundary? get managedFirmwareBoundary {
    final sessionToken = _managedFirmwareSessionToken;
    if (sessionToken == null) return null;
    return FirmwareManagedEraseBoundary(
      sessionId: sessionToken,
      connectionGeneration: _transport.connectionGeneration,
      durableMachineId: _reportedDurableMachineId(),
    );
  }

  @override
  Future<void> updateFirmwareManaged(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
    required FirmwareManagedPreEraseGuard guard,
  }) {
    if (managedFirmwareBoundary == null) {
      throw StateError(
        'updateFirmwareManaged requires an active transport session',
      );
    }
    return _startFirmwareUpload(fwImage, onProgress, managedEraseGuard: guard);
  }

  Future<void> _startFirmwareUpload(
    Uint8List fwImage,
    void Function(double progress) onProgress, {
    FirmwareManagedPreEraseGuard? managedEraseGuard,
  }) {
    if (_firmwareUpdateState != FirmwareUpdateState.idle) {
      throw FirmwareUpdateInProgressException();
    }
    _firmwareUpdateState = FirmwareUpdateState.erasing;
    final token = _FirmwareCancellationToken();
    _fwCancelToken = token;
    return _updateFirmware(
      fwImage,
      onProgress,
      token,
      managedEraseGuard,
    ).whenComplete(() {
      if (identical(_fwCancelToken, token)) {
        _fwCancelToken = null;
        _firmwareUpdateState = FirmwareUpdateState.idle;
      }
    });
  }

  /// The exact durable identity the machine itself reported, or null when it
  /// reported no identity.
  ///
  /// The reported value is kept verbatim: only the exact absent sentinel means
  /// absent, so normalizing a positive identity here cannot turn a real
  /// mismatch into a match.
  String? _reportedDurableMachineId() {
    final reported = rawMachineInfo.serialNumber;
    if (reported.isEmpty || reported == '0') return null;
    return reported;
  }

  @override
  Future<void> cancelFirmwareUpload() async {
    if (_firmwareUpdateState == FirmwareUpdateState.idle) return;
    _firmwareUpdateState = FirmwareUpdateState.cancelling;
    _fwCancelToken?.cancel();
    try {
      await requestState(MachineState.sleeping);
    } catch (e) {
      _log.warning(
        'cancelFirmwareUpload: failed to request sleeping state: $e',
      );
    }
  }

  Uint8List _encodeShotSettings(De1ShotSettings newSettings) {
    Uint8List data = Uint8List(9);

    int index = 0;
    data[index] = newSettings.steamSetting;
    index++;
    data[index] = newSettings.targetSteamTemp;
    index++;
    data[index] = newSettings.targetSteamDuration;
    index++;
    data[index] = newSettings.targetHotWaterTemp;
    index++;
    data[index] = newSettings.targetHotWaterVolume;
    index++;
    data[index] = newSettings.targetHotWaterDuration;
    index++;
    data[index] = newSettings.targetShotVolume;
    index++;

    data[index] = newSettings.groupTemp.toInt();
    index++;
    data[index] =
        ((newSettings.groupTemp - newSettings.groupTemp.floor()) * 256.0)
            .toInt();
    return data;
  }

  @override
  Future<void> updateShotSettings(De1ShotSettings newSettings) async {
    final data = _encodeShotSettings(newSettings);
    await _transport.writeWithResponse(Endpoint.shotSettings, data);
    _transport.recordLocalShotSettings(ByteData.sublistView(data));
  }

  Future<void> writeSteamFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) => UnifiedDe1MMR(this)._writeWorkflowImportScaled(
    MMRItem.targetSteamFlow,
    value,
    beforeDispatch: beforeDispatch,
    shouldRetryAfterRecovery: shouldRetryAfterRecovery,
  );

  Future<void> writeHotWaterFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) => UnifiedDe1MMR(this)._writeWorkflowImportScaled(
    MMRItem.hotWaterFlowRate,
    value,
    beforeDispatch: beforeDispatch,
    shouldRetryAfterRecovery: shouldRetryAfterRecovery,
  );

  Future<void> writeFlushFlowForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) => UnifiedDe1MMR(this)._writeWorkflowImportScaled(
    MMRItem.flushFlowRate,
    value,
    beforeDispatch: beforeDispatch,
    shouldRetryAfterRecovery: shouldRetryAfterRecovery,
  );

  Future<void> writeFlushTimeoutForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) => UnifiedDe1MMR(this)._writeWorkflowImportScaled(
    MMRItem.flushTimeout,
    value,
    beforeDispatch: beforeDispatch,
    shouldRetryAfterRecovery: shouldRetryAfterRecovery,
  );

  Future<void> writeFlushTemperatureForWorkflowImport(
    double value, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) => UnifiedDe1MMR(this)._writeWorkflowImportScaled(
    MMRItem.flushTemp,
    value,
    beforeDispatch: beforeDispatch,
    shouldRetryAfterRecovery: shouldRetryAfterRecovery,
  );

  Future<void> writeShotSettingsForWorkflowImport(
    De1ShotSettings newSettings, {
    required void Function() beforeDispatch,
    required bool Function() shouldRetryAfterRecovery,
  }) async {
    final data = _encodeShotSettings(newSettings);
    await _transport.writeWithResponse(
      Endpoint.shotSettings,
      data,
      beforeDispatch: beforeDispatch,
      shouldRetryAfterRecovery: shouldRetryAfterRecovery,
    );
    _transport.recordLocalShotSettings(ByteData.sublistView(data));
  }

  @override
  Stream<De1WaterLevels> get waterLevels =>
      _transport.waterLevels.map(_parseWaterLevels);

  @protected
  Logger get log => _log;

  @protected
  Future<void> beforeFirmwareUpload() async {}

  @protected
  int get firmwareUploadBatchSize {
    return switch (_transport.transportType) {
      TransportType.serial => 8,
      _ => 8,
    };
  }

  @protected
  Duration get firmwareUploadBatchPause {
    return switch (_transport.transportType) {
      TransportType.serial => const Duration(milliseconds: 400),
      _ => Duration.zero,
    };
  }

  @protected
  Future<void> enableBengleShotSample() =>
      _transport.subscribeBengleShotSample();

  @protected
  Future<void> writeEndpoint(
    LogicalEndpoint endpoint,
    Uint8List data, {
    bool withResponse = true,
  }) async {
    if (withResponse) {
      return _transport.writeWithResponse(endpoint, data);
    }
    return _transport.write(endpoint, data);
  }

  @protected
  Future<ByteData> readEndpoint(
    LogicalEndpoint endpoint, {
    Duration? timeout,
  }) async {
    if (endpoint.uuid == null) {
      throw StateError(
        'UnifiedDe1.readEndpoint: endpoint ${endpoint.name} has no BLE read path',
      );
    }
    return _transport.read(endpoint, timeout: timeout);
  }

  @protected
  Stream<ByteData> notificationsFor(LogicalEndpoint endpoint) {
    if (endpoint is Endpoint) {
      switch (endpoint) {
        case Endpoint.shotSample:
          return _transport.shotSample;
        case Endpoint.stateInfo:
          return _transport.state;
        case Endpoint.waterLevels:
          return _transport.waterLevels;
        case Endpoint.shotSettings:
          return _transport.shotSettings;
        case Endpoint.readFromMMR:
          return _mmr;
        case Endpoint.fwMapRequest:
          return _transport.fwMapRequest;
        case Endpoint.bengleShotSample:
          return _transport.bengleShotSample;
        case Endpoint.calibration:
          return _transport.calibration;
        default:
          throw UnimplementedError(
            'UnifiedDe1.notificationsFor: Endpoint.${endpoint.name} is '
            'not a notifying characteristic on UnifiedDe1',
          );
      }
    }
    throw UnimplementedError(
      'UnifiedDe1.notificationsFor: runtime subscription for ${endpoint.name} '
      'lands with capability impl',
    );
  }

  /// Fresh read of one memory-mapped word the machine itself reports.
  ///
  /// This is the seam for identity and installed-readback evidence that must
  /// not come from the identity cached at connect time. It reads the machine and
  /// caches nothing.
  Future<int> readReportedWord(MmrAddress addr) => readMmrInt(addr);

  @protected
  Future<int> readMmrInt(MmrAddress addr) async {
    _assertKind(addr, const {
      MmrValueKind.int32,
      MmrValueKind.int16,
      MmrValueKind.boolean,
    }, 'readMmrInt');
    if (addr is MMRItem) return _readMMRInt(addr);
    final raw = await _mmrReadRaw(addr.address);
    return _unpackMMRInt(raw);
  }

  @protected
  Future<double> readMmrScaled(MmrAddress addr) async {
    _assertKind(addr, const {MmrValueKind.scaledFloat}, 'readMmrScaled');
    if (addr is MMRItem) return _readMMRScaled(addr);
    final raw = await _mmrReadRaw(addr.address);
    return _unpackMMRInt(raw).toDouble() * addr.readScale;
  }

  @protected
  Future<void> writeMmrInt(MmrAddress addr, int value) async {
    _assertKind(addr, const {
      MmrValueKind.int32,
      MmrValueKind.int16,
      MmrValueKind.boolean,
    }, 'writeMmrInt');
    if (addr is MMRItem) return _writeMMRInt(addr, value);
    final clamped = (addr.min != null && addr.max != null)
        ? value.clamp(addr.min!, addr.max!)
        : value;
    return _mmrWriteRaw(addr.address, _packMMRInt(clamped));
  }

  @protected
  Future<void> writeMmrScaled(MmrAddress addr, double value) async {
    _assertKind(addr, const {MmrValueKind.scaledFloat}, 'writeMmrScaled');
    final scaled = (value * addr.writeScale).round();
    if (addr is MMRItem) return _writeMMRInt(addr, scaled);
    final clamped = (addr.min != null && addr.max != null)
        ? scaled.clamp(addr.min!, addr.max!)
        : scaled;
    return _mmrWriteRaw(addr.address, _packMMRInt(clamped));
  }

  @protected
  Future<List<int>> readMmrRaw(MmrAddress addr) async {
    if (addr is MMRItem) return _mmrRead(addr);
    return _mmrReadRaw(addr.address);
  }

  @protected
  Future<void> writeMmrRaw(MmrAddress addr, List<int> data) async {
    if (addr is MMRItem) return _mmrWrite(addr, data);
    return _mmrWriteRaw(addr.address, data);
  }

  void _assertKind(MmrAddress addr, Set<MmrValueKind> allowed, String helper) {
    if (!allowed.contains(addr.kind)) {
      throw StateError(
        'UnifiedDe1.$helper: called on ${addr.name} (kind=${addr.kind.name}); '
        'expected one of $allowed',
      );
    }
  }

  Stream<ByteData> get _mmr => _transport.mmr;

  @override
  Future<De1HeaterVoltage> getHeaterVoltage() async {
    return De1HeaterVoltage.fromInt(_voltage);
  }

  @override
  Future<De1RefillKitSettings> getRefillKitSettings() async {
    return _refillKitSetting;
  }

  @override
  Future<void> setHeaterVoltage(De1HeaterVoltage voltage) async {
    await _writeMMRInt(MMRItem.heaterV, voltage.voltage);
    _voltage = voltage.voltage;
  }

  @override
  Future<void> setRefillKitSettings(De1RefillKitSettings settings) async {
    await _writeMMRInt(MMRItem.refillKitPresent, settings.hex);
    _refillKitSetting = settings;
  }
}
