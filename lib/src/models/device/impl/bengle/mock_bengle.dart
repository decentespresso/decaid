import 'dart:async';

import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/cup_warmer.dart';
import 'package:reaprime/src/models/firmware_wake_window.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/impl/simulated_shot_weight_model.dart';
import 'package:reaprime/src/models/device/led_strip.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_est_sample.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/scale_calibration.dart';
import 'package:reaprime/src/models/device/simulated_device.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:rxdart/rxdart.dart';

class MockBengle extends MockDe1
    implements BengleInterface, SimulatedDevice, PistonPurgeCapability {
  MockBengle({
    super.deviceId = 'MockBengle',
    bool probeAttached = true,
    bool? simulatePistonPurge,
  }) : _simulatePistonPurge =
           simulatePistonPurge ??
           const bool.fromEnvironment('simulatePistonPurge') {
    _probeAttachedSubject = BehaviorSubject<bool>.seeded(probeAttached);
  }

  final bool _simulatePistonPurge;
  bool _pistonPurgeConnected = false;
  bool _fixtureDelegatesToBase = false;
  bool _pistonPurgeRunning = false;
  bool _pistonPurgeParkPending = false;
  bool _pistonPurgeRequired = true;
  final int _pistonPurgeCause = 1;
  int _pistonPurgeStage = 0;
  int _pistonPurgeLastResult = 0;
  _MockPistonPurgeStartTicket? _pendingPistonPurgeStart;

  @override
  String get name => 'MockBengle';

  @override
  bool get pistonPurgeSupported =>
      _simulatePistonPurge && _pistonPurgeConnected;

  @override
  Future<PistonPurgeStatus> readPistonPurgeStatus() async {
    if (!pistonPurgeSupported) {
      throw const PistonPurgeUnsupportedException();
    }
    final stage = _pistonPurgeRunning
        ? (_pistonPurgeStage == 0 ? 1 : _pistonPurgeStage)
        : (_pistonPurgeParkPending ? _pistonPurgeStage : 0);
    return PistonPurgeStatus(
      requiredFlag: _pistonPurgeRequired,
      cause: _pistonPurgeCause,
      stage: stage,
      lastResult: _pistonPurgeLastResult,
    );
  }

  @override
  PistonPurgeStartTicket beginPistonPurgeStart() {
    if (!pistonPurgeSupported) {
      throw const PistonPurgeUnsupportedException();
    }
    if (_pendingPistonPurgeStart != null) {
      throw const PistonPurgeStartPendingException();
    }
    if (_pistonPurgeRunning ||
        _pistonPurgeParkPending ||
        _fixtureDelegatesToBase) {
      throw const PistonPurgeStateConflictException();
    }
    final ticket = _MockPistonPurgeStartTicket(this);
    _pendingPistonPurgeStart = ticket;
    return ticket;
  }

  @override
  Future<void> dispatchPistonPurgeStart(
    PistonPurgeStartTicket ticket, {
    void Function()? verifyOwner,
  }) async {
    if (ticket is! _MockPistonPurgeStartTicket ||
        !identical(ticket.device, this)) {
      throw const PistonPurgeStartCancelledException();
    }
    try {
      if (ticket.isCancelled || !identical(_pendingPistonPurgeStart, ticket)) {
        throw const PistonPurgeStartCancelledException();
      }
      if (!pistonPurgeSupported) {
        throw const PistonPurgeUnsupportedException();
      }
      if (_pistonPurgeRunning ||
          _pistonPurgeParkPending ||
          _fixtureDelegatesToBase) {
        throw const PistonPurgeStateConflictException();
      }
      verifyOwner?.call();
      ticket.markDispatched();
      _pistonPurgeRunning = true;
      _pistonPurgeParkPending = false;
      _pistonPurgeStage = 0;
      _pistonPurgeLastResult = 0;
    } finally {
      if (identical(_pendingPistonPurgeStart, ticket)) {
        _pendingPistonPurgeStart = null;
      }
    }
  }

  @override
  Future<void> requestState(MachineState newState) async {
    if (!_simulatePistonPurge) {
      await super.requestState(newState);
      return;
    }
    if (newState == MachineState.pistonPurge) {
      final ticket = beginPistonPurgeStart();
      await dispatchPistonPurgeStart(ticket);
      return;
    }
    if (newState == MachineState.idle) {
      _fixtureDelegatesToBase = false;
      _cancelPistonPurgeRunForStop();
      await super.requestState(newState);
      return;
    }
    if (_pistonPurgeRunning || _pistonPurgeParkPending) {
      _pistonPurgeRunning = false;
      _pistonPurgeParkPending = false;
      _pistonPurgeStage = 0;
      _pistonPurgeLastResult = 4;
    }
    _fixtureDelegatesToBase = true;
    await super.requestState(newState);
  }

  void _cancelPistonPurgeRunForStop() {
    if (!_pistonPurgeRunning && !_pistonPurgeParkPending) return;
    _pistonPurgeRunning = false;
    _pistonPurgeParkPending = false;
    _pistonPurgeStage = 0;
    _pistonPurgeLastResult = 3;
  }

  void _cancelPendingPistonPurgeStartForDisconnect() {
    final pending = _pendingPistonPurgeStart;
    _pendingPistonPurgeStart = null;
    pending?._markCancelledByDevice();
  }

  void _handlePistonPurgeDisconnect() {
    if (!_simulatePistonPurge) return;
    _cancelPendingPistonPurgeStartForDisconnect();
    if (_pistonPurgeRunning || _pistonPurgeParkPending) {
      _pistonPurgeRunning = false;
      _pistonPurgeParkPending = false;
      _pistonPurgeStage = 0;
      _pistonPurgeLastResult = 4;
    }
  }

  MachineSubstate _purgeSubstate(int stage) => switch (stage) {
    1 => MachineSubstate.purgeCheck,
    2 => MachineSubstate.purgeOpen,
    3 => MachineSubstate.purgeFill,
    4 => MachineSubstate.purgeFast,
    5 => MachineSubstate.purgeBottom,
    6 => MachineSubstate.purgeRetractM1,
    7 => MachineSubstate.purgeWalkM1,
    8 => MachineSubstate.purgeSeatM1,
    9 => MachineSubstate.purgeRetractM2,
    10 => MachineSubstate.purgeWalkM2,
    11 => MachineSubstate.purgeSeatM2,
    12 => MachineSubstate.purgeRetractSlow,
    13 => MachineSubstate.purgeFlush,
    14 => MachineSubstate.purgeDone,
    _ => MachineSubstate.purgeUnknown,
  };

  MachineSnapshot _fixtureSnapshot({
    required MachineState state,
    required MachineSubstate substate,
    required bool requiredFlag,
  }) => MachineSnapshot(
    timestamp: DateTime.now(),
    state: MachineStateSnapshot(state: state, substate: substate),
    flow: 0,
    pressure: 0,
    targetFlow: 0,
    targetPressure: 0,
    mixTemperature: 93,
    groupTemperature: 93,
    targetMixTemperature: 93,
    targetGroupTemperature: 93,
    profileFrame: 0,
    steamTemperature: 0,
    pumpPurgeRequired: requiredFlag,
  );

  @override
  MachineSnapshot? simulateCustomSnapshot() {
    if (!_simulatePistonPurge ||
        !_pistonPurgeConnected ||
        _fixtureDelegatesToBase) {
      return null;
    }
    if (_pistonPurgeRunning) {
      final nextStage = _pistonPurgeStage + 1;
      _pistonPurgeStage = nextStage;
      final snapshot = _fixtureSnapshot(
        state: MachineState.pistonPurge,
        substate: _purgeSubstate(nextStage),
        requiredFlag: _pistonPurgeRequired,
      );
      if (nextStage >= 14) {
        _pistonPurgeRunning = false;
        _pistonPurgeParkPending = true;
        _pistonPurgeLastResult = 1;
      }
      return snapshot;
    }
    if (_pistonPurgeParkPending) {
      _pistonPurgeParkPending = false;
      _pistonPurgeStage = 0;
      _pistonPurgeRequired = false;
      return _fixtureSnapshot(
        state: MachineState.idle,
        substate: MachineSubstate.idle,
        requiredFlag: _pistonPurgeRequired,
      );
    }
    return _fixtureSnapshot(
      state: MachineState.idle,
      substate: _pistonPurgeRequired
          ? MachineSubstate.pumpPurgeNeeded
          : MachineSubstate.idle,
      requiredFlag: _pistonPurgeRequired,
    );
  }

  @override
  DeviceImplementation get implementation => DeviceImplementation.bengle;

  ScaleCalibrationState _calState = const ScaleCalibrationState(
    step: ScaleCalibrationStep.idle,
    detectedCell: ScaleCalibrationCell.none,
    subState: ScaleCalibrationSubState.settling,
    secondsRemaining: 0,
    status: ScaleCalibrationStatus.none,
  );

  @override
  Future<ScaleCalibrationState> getScaleCalibrationState() async => _calState;

  @override
  Future<bool> startScaleCalibration(
    ScaleCalibrationCommand command, {
    double? weightGrams,
  }) async {
    switch (command) {
      case ScaleCalibrationCommand.abort:
        _calState = const ScaleCalibrationState(
          step: ScaleCalibrationStep.idle,
          detectedCell: ScaleCalibrationCell.none,
          subState: ScaleCalibrationSubState.settling,
          secondsRemaining: 0,
          status: ScaleCalibrationStatus.none,
        );
      case ScaleCalibrationCommand.zero:
        _calState = const ScaleCalibrationState(
          step: ScaleCalibrationStep.zeroing,
          detectedCell: ScaleCalibrationCell.none,
          subState: ScaleCalibrationSubState.settling,
          secondsRemaining: 15,
          status: ScaleCalibrationStatus.none,
        );
      case ScaleCalibrationCommand.latch:
        _calState = const ScaleCalibrationState(
          step: ScaleCalibrationStep.calLatch,
          detectedCell: ScaleCalibrationCell.none,
          subState: ScaleCalibrationSubState.settling,
          secondsRemaining: 15,
          status: ScaleCalibrationStatus.none,
        );
    }
    return true;
  }

  double _cupWarmerTemp = 0.0;
  bool _cupWarmerEnabled = false;
  bool _preheatEnabled = false;
  int _preheatLeadMinutes = 30;

  @override
  Future<void> setCupWarmerTemperature(double celsius) async {
    _cupWarmerTemp = celsius.clamp(0.0, 80.0).toDouble();
  }

  @override
  Future<double> getCupWarmerTemperature() async => _cupWarmerTemp;

  @override
  Future<void> setCupWarmerEnabled(bool enabled) async {
    _cupWarmerEnabled = enabled;
  }

  @override
  Future<bool> getCupWarmerEnabled() async => _cupWarmerEnabled;

  @override
  Future<double?> getCupWarmerCurrentTemperature() async {
    return _cupWarmerEnabled ? 42.0 : null;
  }

  @override
  Future<void> setCupWarmerPreheat({
    required bool enabled,
    required int leadMinutes,
  }) async {
    _preheatEnabled = enabled;
    _preheatLeadMinutes = leadMinutes.clamp(0, 120);
  }

  @override
  Future<CupWarmerPreheatState> getCupWarmerPreheatState() async =>
      CupWarmerPreheatState(
        enabled: _preheatEnabled,
        leadMinutes: _preheatLeadMinutes,
        active: _preheatEnabled && _cupWarmerTemp > 0,
      );

  int _inactivitySleepTimeout = 0;
  int? _pushedClockSeconds;
  List<FirmwareWakeWindow> _pushedWindows = const [];

  @override
  Future<void> setInactivitySleepTimeout(int minutes) async {
    _inactivitySleepTimeout = minutes.clamp(0, 240);
  }

  int get inactivitySleepTimeout => _inactivitySleepTimeout;

  @override
  Future<void> pushFirmwareWakeSchedule({
    required int secondsSinceSundayLocal,
    required List<FirmwareWakeWindow> windows,
  }) async {
    _pushedClockSeconds = secondsSinceSundayLocal;
    _pushedWindows = windows;
  }

  int? get pushedClockSeconds => _pushedClockSeconds;

  List<FirmwareWakeWindow> get pushedWakeWindows => _pushedWindows;

  final BehaviorSubject<LedStripState?> _ledState =
      BehaviorSubject<LedStripState?>.seeded(null);

  @override
  Stream<LedStripState?> get ledStripState => _ledState.stream;

  @override
  Future<LedStripState?> getLedStripState() async => _ledState.value;

  @override
  Future<void> setLedStrip(LedStripState state) async =>
      _ledState.add(state.canonical());

  @override
  Future<void> previewLedStrip({Color16? front, Color16? back}) async {}

  @override
  Future<void> clearLedStripPreview() async {}

  @override
  Future<void> commitLedStrip() async {}

  @override
  Future<LedStripState?> resetLedStrip() async => _ledState.value;

  final SimulatedShotWeightModel _weightModel = SimulatedShotWeightModel();
  final BehaviorSubject<ScaleSnapshot> _weight = BehaviorSubject();
  StreamSubscription<MachineSnapshot>? _flowSub;

  double _sawTarget = 0.0;
  final BehaviorSubject<double> _sawTargetSubject =
      BehaviorSubject<double>.seeded(0.0);

  double _stopAtTempTarget = 0.0;
  final BehaviorSubject<double> _stopAtTempTargetSubject =
      BehaviorSubject<double>.seeded(0.0);
  late final BehaviorSubject<bool> _probeAttachedSubject;
  final PublishSubject<double> _probeTemperatureSubject =
      PublishSubject<double>();
  final PublishSubject<BengleEstSample> _puckEstimatorSubject =
      PublishSubject<BengleEstSample>();

  static const double _probeStartTemp = 4.0;
  static const double _probeRiseRate = 5.0;
  double _probeTemp = _probeStartTemp;
  DateTime? _lastProbeTickAt;

  @override
  Stream<BengleEstSample> get puckEstimator => _puckEstimatorSubject.stream;

  @override
  Stream<bool> get puckEstimatorAvailable => Stream<bool>.value(true);

  /// Simulation hook: publish a decoded estimator frame as if the firmware had
  /// sent one. Nothing emits on its own -- a mock must never advertise observer
  /// data the real serial-only stream would not produce.
  void emitPuckEstimator(BengleEstSample sample) {
    if (!_puckEstimatorSubject.isClosed) _puckEstimatorSubject.add(sample);
  }

  @override
  Stream<ScaleSnapshot> get weightSnapshot => _weight.stream;

  @override
  Stream<double> get stopAtWeightTarget => _sawTargetSubject.stream;

  @override
  Future<void> setStopAtWeightTarget(double grams) async {
    _sawTarget = grams.clamp(0.0, 10000.0).toDouble();
    if (!_sawTargetSubject.isClosed) {
      _sawTargetSubject.add(_sawTarget);
    }
  }

  @override
  Future<double> getStopAtWeightTarget() async => _sawTarget;

  @override
  Stream<double> get stopAtTemperatureTarget => _stopAtTempTargetSubject.stream;

  @override
  Stream<bool> get probeAttached => _probeAttachedSubject.stream;

  @override
  Stream<double> get probeTemperature => _probeTemperatureSubject.stream;

  @override
  Future<void> setStopAtTemperatureTarget(double celsius) async {
    _stopAtTempTarget = celsius.clamp(0.0, 85.0).toDouble();
    if (!_stopAtTempTargetSubject.isClosed) {
      _stopAtTempTargetSubject.add(_stopAtTempTarget);
    }
  }

  @override
  Future<double> getStopAtTemperatureTarget() async => _stopAtTempTarget;

  void setProbeAttached(bool attached) {
    if (!_probeAttachedSubject.isClosed) {
      _probeAttachedSubject.add(attached);
    }
  }

  @override
  Future<void> tareIntegratedScale() async {
    _weightModel.tare();
    _emit();
  }

  void _emit() {
    if (_weight.isClosed) return;
    _weight.add(
      ScaleSnapshot(
        timestamp: DateTime.now(),
        weight: _weightModel.weight,
        batteryLevel: 100,
      ),
    );
  }

  @override
  Future<void> onConnect() async {
    _pistonPurgeConnected = true;
    _fixtureDelegatesToBase = false;
    if (_ledState.isClosed) {
      _ledState.add(null);
    }
    _ledState.add(
      const LedStripState(
        frontStrip: ZoneLedState(
          awake: Color16(0xFF00, 0xF000, 0x8000),
          sleeping: Color16(0x3000, 0x2000, 0x1000),
        ),
        backStrip: ZoneLedState(
          awake: Color16(0xFF00, 0xF000, 0x8000),
          sleeping: Color16(0x3000, 0x2000, 0x1000),
        ),
        frontSwitch: ZoneLedState(
          awake: Color16(0xFF00, 0xF000, 0x8000),
          sleeping: Color16(0x3000, 0x2000, 0x1000),
        ),
      ),
    );
    await super.onConnect();
    _weightModel.reset();
    _emit();
    await _flowSub?.cancel();
    _flowSub = currentSnapshot.listen(_integrateFlow);
  }

  void _integrateFlow(MachineSnapshot s) {
    _weightModel
      ..targetVolumeCountStart = targetVolumeCountStart
      ..ingest(s);
    _emit();
    _maybeTriggerSaw(s);
    _tickProbeTemperature(s, s.timestamp);
  }

  void _tickProbeTemperature(MachineSnapshot s, DateTime now) {
    if (!(_probeAttachedSubject.hasValue && _probeAttachedSubject.value)) {
      _lastProbeTickAt = null;
      _probeTemp = _probeStartTemp;
      return;
    }
    if (s.state.state != MachineState.steam) {
      _lastProbeTickAt = null;
      _probeTemp = _probeStartTemp;
      return;
    }
    final last = _lastProbeTickAt;
    _lastProbeTickAt = now;
    if (last == null) return;
    final dtSec = now.difference(last).inMilliseconds / 1000.0;
    if (dtSec <= 0) return;
    _probeTemp += _probeRiseRate * dtSec;
    if (!_probeTemperatureSubject.isClosed) {
      _probeTemperatureSubject.add(_probeTemp);
    }
    if (_stopAtTempTarget > 0.0 && _probeTemp >= _stopAtTempTarget) {
      // ignore: discarded_futures
      requestState(MachineState.idle);
    }
  }

  void _maybeTriggerSaw(MachineSnapshot s) {
    if (_sawTarget <= 0.0) return;
    if (s.state.state != MachineState.espresso) return;
    if (s.state.substate != MachineSubstate.preinfusion &&
        s.state.substate != MachineSubstate.pouring) {
      return;
    }
    if (_weightModel.weight >= _sawTarget) {
      // ignore: discarded_futures
      requestState(MachineState.idle);
    }
  }

  @override
  void simulateDisconnect() {
    _pistonPurgeConnected = false;
    _handlePistonPurgeDisconnect();
    final flowSub = _flowSub;
    _flowSub = null;
    if (flowSub != null) unawaited(flowSub.cancel());
    super.simulateDisconnect();
  }

  @override
  Future<void> dispose() async {
    _pistonPurgeConnected = false;
    _cancelPendingPistonPurgeStartForDisconnect();
    final flowSub = _flowSub;
    _flowSub = null;
    if (flowSub != null) await flowSub.cancel();
    stopSimulationTimer();
    await super.dispose();
  }

  @override
  Future<void> onDisconnect() async {
    _pistonPurgeConnected = false;
    _fixtureDelegatesToBase = false;
    _handlePistonPurgeDisconnect();
    await _flowSub?.cancel();
    _flowSub = null;
    if (!_ledState.isClosed) {
      await _ledState.close();
    }
    if (!_weight.isClosed) {
      await _weight.close();
    }
    if (!_sawTargetSubject.isClosed) {
      await _sawTargetSubject.close();
    }
    if (!_stopAtTempTargetSubject.isClosed) {
      await _stopAtTempTargetSubject.close();
    }
    if (!_probeAttachedSubject.isClosed) {
      await _probeAttachedSubject.close();
    }
    if (!_probeTemperatureSubject.isClosed) {
      await _probeTemperatureSubject.close();
    }
    if (!_puckEstimatorSubject.isClosed) {
      await _puckEstimatorSubject.close();
    }
    await super.onDisconnect();
  }

  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1.0',
    model: 'Bengle',
    serialNumber: 'mock-bengle',
    groupHeadControllerPresent: true,
    extra: {'voltage': 220, 'refillKit': false},
  );
}

final class _MockPistonPurgeStartTicket implements PistonPurgeStartTicket {
  _MockPistonPurgeStartTicket(this.device);

  final MockBengle device;
  bool _dispatched = false;
  bool _cancelled = false;

  @override
  bool get dispatched => _dispatched;

  @override
  bool get isCancelled => _cancelled;

  void markDispatched() {
    _dispatched = true;
  }

  void _markCancelledByDevice() {
    _cancelled = true;
  }

  @override
  void cancel() {
    _cancelled = true;
    if (_dispatched) return;
    if (identical(device._pendingPistonPurgeStart, this)) {
      device._pendingPistonPurgeStart = null;
    }
  }
}
