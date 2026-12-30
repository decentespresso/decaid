import 'dart:async';

import 'package:clock/clock.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/sensor_controller.dart';
import 'package:reaprime/src/controllers/step_exit_arbiter.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/shot_state_event.dart';
import 'package:reaprime/src/models/device/bengle_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/sensor.dart';
import 'package:reaprime/src/models/device/device.dart' as device;
import 'package:rxdart/rxdart.dart';

export 'package:reaprime/src/models/data/shot_state_event.dart'
    show ShotState, ShotDecision, ShotDecisionKind, ShotDecisionReason;

class ShotSequencer {
  static const _pourEndSubstates = {
    MachineSubstate.pouringDone,
    MachineSubstate.idle,
    ...benglePumpAndSwitchSubstates,
  };

  static bool _endsPour(MachineStateSnapshot machine) =>
      _pourEndSubstates.contains(machine.substate) ||
      (machine.state != MachineState.espresso &&
          machine.substate == MachineSubstate.errorNoAC);

  final De1Controller de1controller;
  final ScaleController scaleController;
  final PersistenceController persistenceController;
  final Profile targetProfile;

  /// Optional so every existing construction site keeps working; when absent,
  /// shots simply record no sensor channels, exactly as before.
  final SensorController? sensorController;

  /// deviceId -> that sensor's latest frame, refreshed as frames arrive and
  /// copied into each ShotSnapshot.
  final Map<String, Map<String, dynamic>> _latestSensorFrames = {};
  final Map<
    String,
    ({
      Sensor sensor,
      StreamSubscription<Map<String, dynamic>> subscription,
      StreamSubscription<device.ConnectionState> link,
    })
  >
  _sensorBindings = {};
  final Map<String, Stream<Map<String, dynamic>>> _endedSensorStreams = {};
  final Set<String> _disconnectedSensors = {};

  final Logger _log = Logger("ShotSequencer");

  final bool _bypassSAW;
  final bool _blockOnNoScale;
  final double _weightFlowMultiplier;
  final double _volumeFlowMultiplier;
  final bool _stepExitArbiterEnabled;

  final bool _machineHasAutonomousSAW;

  List<int> skippedSteps = [];
  final Set<int> _pendingSkipSteps = {};
  final StepExitArbiter _stepExitArbiter = StepExitArbiter();
  int _lastProfileFrame = -1;

  int _maxFrameSeen = -1;

  double _accumulatedVolume = 0.0;
  DateTime? _lastVolumeUpdateTime;
  bool _volumeCountingActive = false;

  static const double _settleFlowThreshold = 0.4;
  static const int _settleSampleCount = 10;
  static const double _removalFlowThreshold = 3.0;
  static const double _spikeFlowJump = 3.0;
  static const Duration _stoppingBackstop = Duration(seconds: 4);
  double? _trustedFinalYield;
  bool _stoppingYieldLocked = false;
  int _settleSamples = 0;
  double? _prevStoppingFlow;

  double? get trustedFinalYield => _trustedFinalYield == null
      ? null
      : (_trustedFinalYield! * 10).roundToDouble() / 10;

  ShotSequencer({
    required this.scaleController,
    required this.de1controller,
    required this.persistenceController,
    required this.targetProfile,
    this.sensorController,
    required this.targetYield,
    double? targetWaterVolume,
    required this._bypassSAW,
    required this._blockOnNoScale,
    required this._weightFlowMultiplier,
    required this._volumeFlowMultiplier,
    required this._stepExitArbiterEnabled,
  }) : targetWaterVolume = targetWaterVolume ?? targetProfile.targetVolume,
       _machineHasAutonomousSAW =
           de1controller.connectedDe1() is BengleInterface {
    _log.info(
      "Initializing ShotSequencer (weightFlowMultiplier: $_weightFlowMultiplier, volumeFlowMultiplier: $_volumeFlowMultiplier, machineHasAutonomousSAW: $_machineHasAutonomousSAW, stepExitArbiterEnabled: $_stepExitArbiterEnabled)",
    );

    _scaleTared = _bypassSAW;

    final scaleConnected =
        scaleController.currentConnectionState ==
        device.ConnectionState.connected;

    if (_blockOnNoScale && !scaleConnected) {
      _emitDecision(
        ShotDecisionKind.abort,
        ShotDecisionReason.noScale,
        details: 'No scale connected, blocking shot',
      );
      de1controller
          .requestMachineState(MachineState.idle)
          .catchError(
            (error) =>
                _log.warning("Failed to abort shot for blockOnNoScale: $error"),
          );
      return;
    }

    _scaleConnected = scaleConnected;
    _scaleConnectionGeneration = scaleController.connectionGeneration;
    _latestScale = scaleController.currentWeightSnapshot;
    _scaleConnectionSubscription = scaleController.connectionState.listen(
      _onScaleConnection,
    );
    _scaleWeightSubscription = scaleController.weightSnapshot.listen(
      _onScaleWeight,
    );
    _snapshotSubscription = de1controller.connectedDe1().currentSnapshot.listen(
      (machine) {
        _syncScaleConnectionGeneration();
        _syncSensorSubscriptions();
        _processSnapshot(
          ShotSnapshot(
            machine: machine,
            scale: _scaleFor(machine),
            sensors: _sensorFrames(),
          ),
        );
      },
      onError: (error) => _log.warning("Error processing DE1 snapshot: $error"),
    );
  }

  /// Attach to any sensor that has appeared and drop any that has gone.
  ///
  /// Re-checked per snapshot rather than once at start: a sensor can register
  /// MID-SHOT -- the Bengle puck estimator registers on its first decoded
  /// frame, so binding only at shot start would miss it on every shot where the
  /// observer had not yet spoken.
  void _syncSensorSubscriptions() {
    final controller = sensorController;
    if (controller == null) return;
    final current = controller.sensors;

    for (final entry in _sensorBindings.entries.toList()) {
      if (identical(current[entry.key], entry.value.sensor)) continue;
      _unbindSensor(entry.key);
    }

    for (final entry in current.entries) {
      if (_sensorBindings.containsKey(entry.key)) continue;
      final stream = entry.value.data;
      if (stream == _endedSensorStreams[entry.key]) continue;
      _bindSensor(entry.key, entry.value, stream);
    }
  }

  void _bindSensor(
    String id,
    Sensor sensor,
    Stream<Map<String, dynamic>> stream,
  ) {
    _endedSensorStreams.remove(id);
    Map<String, dynamic>? frameBeforeBind = _currentValue(stream);
    final subscription = stream.listen(
      (frame) {
        final replayed = identical(frame, frameBeforeBind);
        frameBeforeBind = null;
        if (replayed || _disconnectedSensors.contains(id)) return;
        _latestSensorFrames[id] = _finiteChannels(frame);
      },
      onError: (Object e) {
        frameBeforeBind = null;
        _log.warning('sensor $id data error, clearing its last frame: $e');
        _latestSensorFrames.remove(id);
      },
      onDone: () {
        _unbindSensor(id);
        _endedSensorStreams[id] = stream;
      },
    );
    final link = sensor.connectionState.listen(
      (state) => _onSensorConnection(id, state),
      onError: (Object e) =>
          _log.warning('sensor $id connection state error: $e'),
    );
    _sensorBindings[id] = (
      sensor: sensor,
      subscription: subscription,
      link: link,
    );
  }

  static Map<String, dynamic>? _currentValue(
    Stream<Map<String, dynamic>> stream,
  ) => stream is ValueStream<Map<String, dynamic>> ? stream.valueOrNull : null;

  void _onSensorConnection(String id, device.ConnectionState state) {
    if (state != device.ConnectionState.disconnected &&
        state != device.ConnectionState.disconnecting) {
      _disconnectedSensors.remove(id);
      return;
    }
    if (_disconnectedSensors.add(id)) {
      _log.info('sensor $id is $state, clearing its last frame');
    }
    _latestSensorFrames.remove(id);
  }

  void _unbindSensor(String id) {
    final binding = _sensorBindings.remove(id);
    binding?.subscription.cancel();
    binding?.link.cancel();
    _disconnectedSensors.remove(id);
    _latestSensorFrames.remove(id);
  }

  static Map<String, dynamic> _finiteChannels(Map<String, dynamic> frame) => {
    for (final entry in frame.entries) entry.key: _finiteValue(entry.value),
  };

  static Object? _finiteValue(Object? value) => switch (value) {
    double number when !number.isFinite => null,
    Map map => {
      for (final entry in map.entries) entry.key: _finiteValue(entry.value),
    },
    List list => [for (final item in list) _finiteValue(item)],
    _ => value,
  };

  Map<String, Map<String, dynamic>>? _sensorFrames() {
    if (_latestSensorFrames.isEmpty) return null;
    return {
      for (final e in _latestSensorFrames.entries)
        e.key: Map<String, dynamic>.from(e.value),
    };
  }

  void dispose() {
    _log.fine("dispose");
    for (final binding in _sensorBindings.values) {
      binding.subscription.cancel();
      binding.link.cancel();
    }
    _sensorBindings.clear();
    _disconnectedSensors.clear();
    _endedSensorStreams.clear();
    _cancelTareRetry();
    _snapshotSubscription?.cancel();
    _scaleConnectionSubscription?.cancel();
    _scaleWeightSubscription?.cancel();
    _rawShotDataStream.close();
    _shotDataStream.close();
    _decisionStream.close();
  }

  StreamSubscription<MachineSnapshot>? _snapshotSubscription;
  StreamSubscription<WeightSnapshot>? _scaleWeightSubscription;

  final StreamController<ShotSnapshot> _rawShotDataStream =
      StreamController.broadcast();
  Stream<ShotSnapshot> get rawData => _rawShotDataStream.stream;

  final StreamController<ShotSnapshot> _shotDataStream =
      StreamController.broadcast();

  Stream<ShotSnapshot> get shotData => _shotDataStream.stream;

  final StreamController<bool> _resetCommand = StreamController.broadcast();
  Stream<bool> get resetCommand => _resetCommand.stream;

  final BehaviorSubject<ShotState> _stateStream = BehaviorSubject.seeded(
    ShotState.idle,
  );
  Stream<ShotState> get state => _stateStream.stream;

  final BehaviorSubject<ShotDecision> _decisionStream = BehaviorSubject();
  Stream<ShotDecision> get decisions => _decisionStream.stream;

  static final Logger _decisionLog = Logger('ShotState');

  ShotDecisionReason? _finalStopReason;
  ShotDecisionReason? get finalStopReason => _finalStopReason;

  ShotState get currentState => _state;

  bool get scaleLost => _scaleLost;
  bool get machineHasAutonomousSAW => _machineHasAutonomousSAW;

  void _emitDecision(
    ShotDecisionKind kind,
    ShotDecisionReason reason, {
    String? details,
    Map<String, dynamic>? data,
  }) {
    final message =
        '${kind.name}/${reason.name}: ${details ?? ''}'
        '${data != null ? ' $data' : ''}';
    switch (kind) {
      case ShotDecisionKind.abort:
      case ShotDecisionKind.terminal:
        _decisionLog.warning(message);
      case ShotDecisionKind.finalize:
        _decisionLog.fine(message);
      case ShotDecisionKind.advance:
      case ShotDecisionKind.stop:
        _decisionLog.info(message);
    }
    if (!_decisionStream.isClosed) {
      _decisionStream.add(
        ShotDecision(kind: kind, reason: reason, details: details, data: data),
      );
    }
  }

  DateTime _shotStartTime = DateTime.now();
  DateTime get shotStartTime => _shotStartTime;

  final double targetYield;
  final double? targetWaterVolume;
  ShotState _state = ShotState.idle;
  bool _scaleLost = false;
  bool _scaleTimerStopped = false;
  Scale? _scaleTimerScale;
  bool _scaleConnected = false;
  bool _continueScaleless = false;
  int _scaleConnectionGeneration = 0;
  WeightSnapshot? _latestScale;
  static const Duration _scaleFreshWindow = Duration(seconds: 2);

  bool _scaleTared = false;
  static const double _tareConfirmGrams = 0.5;
  static const int _preheatTareMaxAttempts = 6;
  static const Duration _tareInFlightWindow = Duration(seconds: 2);
  static const double _lateTareDropGrams = 1.0;
  bool _awaitingTareConfirmation = false;
  bool _tareAborted = false;
  int _tareAttempts = 0;
  DateTime? _lastTareSentAt;
  DateTime? _lateTareGuardUntil;
  double? _lateTareGuardWeight;
  Timer? _tareRetryTimer;
  StreamSubscription<device.ConnectionState>? _scaleConnectionSubscription;

  Duration get _tareRetryInterval => scaleController.tareRetryInterval;

  bool get _tareTracked => !_bypassSAW && !_continueScaleless && !_scaleLost;

  void _startTareEpisode() {
    _awaitingTareConfirmation = true;
    _tareAttempts = 0;
    if (_tareRetryTimer != null) return;
    final lastSent = _lastTareSentAt;
    final wait = lastSent == null
        ? Duration.zero
        : _tareRetryInterval - clock.now().difference(lastSent);
    if (wait <= Duration.zero) {
      _sendTare();
    } else {
      _tareRetryTimer = Timer(wait, _retryTare);
    }
  }

  void _sendTare() {
    _tareAttempts++;
    _lastTareSentAt = clock.now();
    scaleController.tare().catchError(
      (e) => _log.warning("Failed to tare scale", e),
    );
    _tareRetryTimer = Timer(_tareRetryInterval, _retryTare);
  }

  void _retryTare() {
    _tareRetryTimer = null;
    if (!_awaitingTareConfirmation ||
        !_tareTracked ||
        _state != ShotState.preheating) {
      return;
    }
    if (_tareAttempts >= _preheatTareMaxAttempts) {
      _log.warning(
        'Scale tare not confirmed after $_tareAttempts attempts during preheat',
      );
      if (_blockOnNoScale) {
        _abortUnconfirmedTare();
      }
      return;
    }
    if (_tareAttempts > 0) {
      _log.info('Scale not at zero yet, taring again');
    }
    _sendTare();
  }

  void _abortUnconfirmedTare() {
    if (_tareAborted) return;
    _tareAborted = true;
    _cancelTareRetry();
    _volumeCountingActive = false;
    dataCollectionEnabled = false;
    _stopScaleTimer();
    de1controller
        .requestMachineState(MachineState.idle)
        .catchError(
          (error) =>
              _log.warning("Failed to abort shot for unconfirmed tare: $error"),
        );
    _emitDecision(
      ShotDecisionKind.abort,
      ShotDecisionReason.tareUnconfirmed,
      details:
          'Scale zero could not be confirmed before flow, aborting shot '
          '(state: ${_state.name}, attempts: $_tareAttempts)',
      data: {'attempts': _tareAttempts},
    );
  }

  void _confirmTare(WeightSnapshot snapshot) {
    _log.info(
      'Scale tare confirmed (reading ${snapshot.weight}g, '
      'attempt $_tareAttempts)',
    );
    _cancelTareRetry();
    scaleController.resetFlowEstimation();
    _latestScale = WeightSnapshot(
      timestamp: snapshot.timestamp,
      weight: snapshot.weight,
      weightFlow: 0,
      controlWeightFlow: 0,
      battery: snapshot.battery,
      timerValue: snapshot.timerValue,
      connectionGeneration: snapshot.connectionGeneration,
    );
    _scaleTared = true;
    _awaitingTareConfirmation = false;
  }

  void _cancelTareRetry() {
    _tareRetryTimer?.cancel();
    _tareRetryTimer = null;
    _awaitingTareConfirmation = false;
  }

  void _onPreheatReading(WeightSnapshot snapshot) {
    final nearZero = snapshot.weight.abs() <= _tareConfirmGrams;
    if (_awaitingTareConfirmation) {
      if (nearZero) _confirmTare(snapshot);
      return;
    }
    if (!nearZero) {
      _log.info(
        'Scale moved off zero during preheat (${snapshot.weight}g), taring again',
      );
      _scaleTared = false;
      _startTareEpisode();
    }
  }

  void _checkForLateTare(WeightSnapshot snapshot) {
    final until = _lateTareGuardUntil;
    if (until == null) return;
    if (!clock.now().isBefore(until)) {
      _lateTareGuardUntil = null;
      _lateTareGuardWeight = null;
      return;
    }
    final previous = _lateTareGuardWeight;
    _lateTareGuardWeight = snapshot.weight;
    if (previous != null && previous - snapshot.weight > _lateTareDropGrams) {
      _lateTareGuardUntil = null;
      _disableStopAtWeight(
        'Scale dropped from ${previous}g to ${snapshot.weight}g shortly after '
        'a tare was sent; a late tare may have zeroed coffee',
      );
    }
  }

  void _onScaleConnection(device.ConnectionState state) {
    _syncScaleConnectionGeneration();
    final connected = state == device.ConnectionState.connected;
    if (!connected) {
      _latestScale = null;
    }
    _scaleConnected = connected;
    if (!connected) {
      _continueWithoutScale();
    }
  }

  void _onScaleWeight(WeightSnapshot snapshot) {
    _syncScaleConnectionGeneration();
    if (_scaleConnected &&
        !_scaleLost &&
        snapshot.connectionGeneration == _scaleConnectionGeneration &&
        snapshot.connectionGeneration == scaleController.connectionGeneration) {
      _latestScale = snapshot;
      if (!_tareTracked || _tareAborted) return;
      if (_state == ShotState.preheating) {
        _onPreheatReading(snapshot);
      } else if (_state == ShotState.pouring && _scaleTared) {
        _checkForLateTare(snapshot);
      }
    }
  }

  void _syncScaleConnectionGeneration() {
    final generation = scaleController.connectionGeneration;
    if (generation == _scaleConnectionGeneration) {
      return;
    }
    _latestScale = null;
    _scaleConnectionGeneration = generation;
    _continueWithoutScale();
  }

  void _continueWithoutScale() {
    if (_scaleLost ||
        _tareAborted ||
        _state == ShotState.idle ||
        _state == ShotState.finished) {
      return;
    }
    if (_blockOnNoScale && !_bypassSAW && !_scaleTared) {
      _abortUnconfirmedTare();
      return;
    }
    _disableStopAtWeight(
      'Scale connection changed during shot (state: ${_state.name})',
    );
  }

  void _disableStopAtWeight(String reason) {
    if (_scaleLost) return;
    _cancelTareRetry();
    _scaleLost = true;
    _continueScaleless = true;
    _log.warning(
      '$reason. Stop-at-weight disabled for remainder of this shot.',
    );
  }

  WeightSnapshot? _scaleFor(MachineSnapshot machine) {
    final scale = _latestScale;
    if (_continueScaleless ||
        _scaleLost ||
        !_scaleConnected ||
        scale == null ||
        scale.connectionGeneration != _scaleConnectionGeneration ||
        scale.connectionGeneration != scaleController.connectionGeneration ||
        machine.timestamp.difference(scale.timestamp).abs() >=
            _scaleFreshWindow) {
      return null;
    }
    return scale;
  }

  void _processSnapshot(ShotSnapshot snapshot) {
    _log.finest("Processing snapshot");

    if (_tareAborted) return;

    if (!_scaleTared && snapshot.scale != null) {
      final raw = snapshot.scale!;
      snapshot = snapshot.copyWith(
        scale: WeightSnapshot(
          timestamp: raw.timestamp,
          weight: 0,
          weightFlow: 0,
          battery: raw.battery,
          timerValue: raw.timerValue,
          connectionGeneration: raw.connectionGeneration,
        ),
      );
    }

    final snapshotWithVolume = _updateVolume(snapshot);

    _rawShotDataStream.add(snapshotWithVolume);
    _handleStateTransition(snapshotWithVolume);
    if (dataCollectionEnabled) {
      _shotDataStream.add(snapshotWithVolume);
    }
  }

  ShotSnapshot _updateVolume(ShotSnapshot snapshot) {
    final MachineSnapshot machine = snapshot.machine;
    final int currentFrame = machine.profileFrame;

    if (_volumeCountingActive &&
        currentFrame >= targetProfile.targetVolumeCountStart) {
      final now = snapshot.machine.timestamp;

      if (_lastVolumeUpdateTime != null) {
        final timeDelta =
            now.difference(_lastVolumeUpdateTime!).inMilliseconds / 1000.0;

        final volumeDelta = machine.flow * timeDelta;
        _accumulatedVolume += volumeDelta;

        _log.finest(
          "Volume update: flow=${machine.flow} ml/s, delta=${timeDelta}s, "
          "volumeDelta=${volumeDelta}ml, total=${_accumulatedVolume}ml",
        );
      }

      _lastVolumeUpdateTime = now;
    }

    return snapshot.copyWith(volume: _accumulatedVolume);
  }

  bool dataCollectionEnabled = false;
  Future<void>? _stoppingStateFuture;

  void _handleStateTransition(ShotSnapshot snapshot) {
    final MachineSnapshot machine = snapshot.machine;
    final WeightSnapshot? scale = snapshot.scale;

    _log.finest(
      "recv: ${machine.state.substate.name}, ${machine.state.state.name}",
    );

    _log.finest("State in: ${_state.name}");

    if (machine.state.state == MachineState.error &&
        _state != ShotState.idle &&
        _state != ShotState.finished) {
      _finalStopReason ??= ShotDecisionReason.error;
      _emitDecision(
        ShotDecisionKind.terminal,
        ShotDecisionReason.error,
        details: 'Machine entered error state (${machine.state.substate.name})',
        data: {'substate': machine.state.substate.name},
      );
      _volumeCountingActive = false;
      dataCollectionEnabled = false;
      _stopScaleTimer();
      _state = ShotState.finished;
      _stateStream.add(_state);
      return;
    }

    switch (_state) {
      case ShotState.idle:
        if (machine.state.state == MachineState.espresso &&
            machine.state.substate == MachineSubstate.preparingForShot) {
          _scaleTimerStopped = false;
          _scaleTimerScale = null;
          _cancelTareRetry();
          _resetCommand.add(true);
          _shotStartTime = DateTime.now();

          _accumulatedVolume = 0.0;
          _lastVolumeUpdateTime = null;
          _volumeCountingActive = false;
          _trustedFinalYield = null;
          _stoppingYieldLocked = false;
          _settleSamples = 0;
          _prevStoppingFlow = null;
          skippedSteps.clear();
          _pendingSkipSteps.clear();
          _stepExitArbiter.reset();
          _lastProfileFrame = -1;
          _maxFrameSeen = -1;
          _finalStopReason = null;

          _scaleTared = _bypassSAW;
          _lastTareSentAt = null;
          _lateTareGuardUntil = null;
          _lateTareGuardWeight = null;
          final strictTare = _blockOnNoScale && !_bypassSAW && _scaleConnected;
          if (scale == null && !strictTare) {
            _continueScaleless = true;
            _log.info(
              'No fresh scale sample at shot start; continuing scaleless',
            );
          }

          if (_tareTracked && _scaleConnected) {
            _log.info(
              "Machine getting ready. Taring scale and resetting timer...",
            );
            _startTareEpisode();
            scaleController.resetTimer().catchError(
              (e) => _log.warning('Failed to reset scale timer', e),
            );
          }
          _state = ShotState.preheating;
          _stateStream.add(_state);
          dataCollectionEnabled = true;
        }
        break;

      case ShotState.preheating:
        if (machine.state.state != MachineState.espresso) {
          final intent = de1controller.consumeStopIntent();
          _emitDecision(
            ShotDecisionKind.abort,
            intent ?? ShotDecisionReason.machineEnded,
            details: 'Shot aborted during preheat, before the pour began',
          );
          break;
        }
        if (machine.state.substate == MachineSubstate.preinfusion ||
            machine.state.substate == MachineSubstate.pouring) {
          _cancelTareRetry();
          final zeroConfirmed =
              _scaleTared &&
              scale != null &&
              scale.weight.abs() <= _tareConfirmGrams;
          if (_tareTracked && !zeroConfirmed && _blockOnNoScale) {
            _abortUnconfirmedTare();
            break;
          }
          if (scale == null) {
            _continueScaleless = true;
          }
          if (_bypassSAW == false && scale != null && !_scaleLost) {
            _log.info("Flow started; starting scale timer.");
            _scaleTimerScale = scaleController.connectedScale();
            scaleController
                .startTimerOnScale(_scaleTimerScale!)
                .catchError(
                  (e) => _log.warning('Failed to start scale timer', e),
                );
          }
          if (_tareTracked && !zeroConfirmed) {
            _scaleTared = false;
            _disableStopAtWeight(
              'Scale zero not confirmed before flow started',
            );
          } else if (_tareTracked) {
            _log.info('Flow started with a confirmed scale zero');
            final lastSent = _lastTareSentAt;
            if (lastSent != null) {
              _lateTareGuardUntil = lastSent.add(_tareInFlightWindow);
              _lateTareGuardWeight = scale!.weight;
            }
          }

          _volumeCountingActive = true;
          _log.info(
            "Volume counting activated. Will start from frame ${targetProfile.targetVolumeCountStart}",
          );

          _state = ShotState.pouring;
          _stateStream.add(_state);
        }
        break;

      case ShotState.pouring:
        _trackFrameAdvance(machine.profileFrame);
        if (_bypassSAW == false && scale != null && !_scaleLost) {
          double currentWeight = scale.weight;
          double weightFlow = scale.controlWeightFlow;
          double projectedWeight =
              currentWeight + (weightFlow * _weightFlowMultiplier);

          _handleStepWeightExit(machine.profileFrame, projectedWeight, machine);
          if (!_machineHasAutonomousSAW &&
              targetYield > 0 &&
              projectedWeight >= targetYield) {
            _finalStopReason = ShotDecisionReason.targetWeight;
            _emitDecision(
              ShotDecisionKind.stop,
              ShotDecisionReason.targetWeight,
              details:
                  'Target weight ${targetYield}g reached '
                  '(projected: $projectedWeight). Stopping shot.',
              data: {
                'targetYield': targetYield,
                'projectedWeight': projectedWeight,
              },
            );
            de1controller.requestMachineState(MachineState.idle);
            _enterStopping(scale);
            break;
          }
        }
        if (!_bypassSAW &&
            !_machineHasAutonomousSAW &&
            (scale == null || _scaleLost) &&
            (targetWaterVolume ?? 0) > 0) {
          final projectedVolume =
              _accumulatedVolume + (machine.flow * _volumeFlowMultiplier);
          if (projectedVolume > targetWaterVolume!) {
            _finalStopReason = ShotDecisionReason.targetVolume;
            _emitDecision(
              ShotDecisionKind.stop,
              ShotDecisionReason.targetVolume,
              details:
                  'Target volume ${targetWaterVolume}ml reached '
                  '(projected: $projectedVolume). Stopping shot.',
              data: {
                'targetVolume': targetWaterVolume,
                'projectedVolume': projectedVolume,
              },
            );
            de1controller.requestMachineState(MachineState.idle);
            _enterStopping(scale);
            break;
          }
        }
        if (_endsPour(machine.state)) {
          final intent = de1controller.consumeStopIntent();
          final reason = intent ?? ShotDecisionReason.machineEnded;
          _finalStopReason ??= reason;
          _emitDecision(
            ShotDecisionKind.stop,
            reason,
            details: switch (reason) {
              ShotDecisionReason.apiStop => 'Shot stopped via REST API request',
              ShotDecisionReason.appStop => 'Shot stopped from the app UI',
              _ =>
                'Machine reported shot end '
                    '(${machine.state.substate.name})',
            },
          );
          _enterStopping(scale);
        }
        break;

      case ShotState.stopping:
        _volumeCountingActive = false;
        _stopScaleTimer();

        _refineStoppingYield(scale);
        if (_stoppingYieldLocked) {
          _log.info(
            "Final yield ${trustedFinalYield}g locked. "
            "Final volume: ${_accumulatedVolume}ml",
          );
          _finishStopping();
          break;
        }

        _stoppingStateFuture ??= Future.delayed(_stoppingBackstop, () {
          if (_state == ShotState.stopping) {
            _emitDecision(
              ShotDecisionKind.finalize,
              ShotDecisionReason.stoppingBackstop,
              details:
                  'Stopping backstop fired. '
                  'Final volume: ${_accumulatedVolume}ml',
              data: {'finalVolume': _accumulatedVolume},
            );
            _finishStopping();
          }
        });
        break;

      case ShotState.finished:
        dataCollectionEnabled = false;
        _stoppingStateFuture = null;
        _state = ShotState.idle;
        _stateStream.add(_state);
        break;
    }
    _log.finest("State out: ${_state.name}");
  }

  void _trackFrameAdvance(int profileFrame) {
    if (profileFrame != _lastProfileFrame) {
      _stepExitArbiter.onFrameAdvanced(profileFrame);
      _lastProfileFrame = profileFrame;
    }
    if (_maxFrameSeen < 0) {
      _maxFrameSeen = profileFrame;
      return;
    }
    if (profileFrame <= _maxFrameSeen) {
      return;
    }
    for (var frame = _maxFrameSeen; frame < profileFrame; frame++) {
      if (skippedSteps.contains(frame)) {
        continue;
      }
      _emitDecision(
        ShotDecisionKind.advance,
        ShotDecisionReason.profileAdvance,
        details: 'Firmware advanced from frame $frame to ${frame + 1}',
        data: {'fromFrame': frame, 'toFrame': frame + 1},
      );
    }
    _maxFrameSeen = profileFrame;
  }

  void _handleStepWeightExit(
    int profileFrame,
    double projectedWeight,
    MachineSnapshot machineSnapshot,
  ) {
    if (profileFrame < 0 || profileFrame >= targetProfile.steps.length) {
      return;
    }

    final step = targetProfile.steps[profileFrame];
    final stepExitWeight = step.weight;
    if (stepExitWeight == null || stepExitWeight <= 0) {
      return;
    }

    if (skippedSteps.contains(profileFrame) ||
        _pendingSkipSteps.contains(profileFrame)) {
      return;
    }

    if (projectedWeight < stepExitWeight) {
      return;
    }

    if (_stepExitArbiterEnabled && step.exit != null) {
      final verdict = _stepExitArbiter.evaluate(
        profileFrame: profileFrame,
        exit: step.exit!,
        currentPressure: machineSnapshot.pressure,
        currentFlow: machineSnapshot.flow,
      );
      if (verdict == StepExitVerdict.defer) {
        return;
      }
    }

    _pendingSkipSteps.add(profileFrame);
    de1controller
        .requestShotStepSkip(
          () =>
              _state == ShotState.pouring && _lastProfileFrame == profileFrame,
        )
        .then(
          (skipped) {
            _pendingSkipSteps.remove(profileFrame);
            if (!skipped) return;
            skippedSteps.add(profileFrame);
            _emitDecision(
              ShotDecisionKind.advance,
              ShotDecisionReason.profileSkip,
              details:
                  'Step weight ${stepExitWeight}g reached '
                  '(projected: $projectedWeight), skipping frame $profileFrame',
              data: {
                'frame': profileFrame,
                'stepExitWeight': stepExitWeight,
                'projectedWeight': projectedWeight,
              },
            );
          },
          onError: (Object error, StackTrace stackTrace) {
            _pendingSkipSteps.remove(profileFrame);
            _log.warning(
              'Failed to skip frame $profileFrame',
              error,
              stackTrace,
            );
          },
        );
  }

  void _stopScaleTimer() {
    if (_scaleTimerStopped || _bypassSAW) return;
    _scaleTimerStopped = true;

    final scale = _scaleTimerScale;
    if (scale == null) return;

    try {
      scaleController
          .stopTimerOnScale(scale)
          .catchError((e) => _log.warning('Failed to stop scale timer', e));
    } catch (e) {
      _log.warning('Failed to stop scale timer', e);
    }
  }

  void _enterStopping(WeightSnapshot? scale) {
    _latchTrustedFinalYield(scale);
    dataCollectionEnabled = false;
    _stopScaleTimer();
    _state = _trustedFinalYield != null
        ? ShotState.stopping
        : ShotState.finished;
    _stateStream.add(_state);
  }

  void _latchTrustedFinalYield(WeightSnapshot? scale) {
    final weight = scale?.weight;
    if (weight == null || weight <= 0 || !weight.isFinite) return;
    _trustedFinalYield = weight;
  }

  void _refineStoppingYield(WeightSnapshot? scale) {
    if (_stoppingYieldLocked) return;
    final weight = scale?.weight;
    if (weight == null || weight <= 0 || !weight.isFinite) return;
    final flow = scale!.controlWeightFlow.isFinite
        ? scale.controlWeightFlow
        : 0.0;
    final prevFlow = _prevStoppingFlow;
    _prevStoppingFlow = flow;

    if (flow < -_removalFlowThreshold) {
      _stoppingYieldLocked = true;
      return;
    }
    if (prevFlow != null && flow > prevFlow + _spikeFlowJump) {
      _stoppingYieldLocked = true;
      return;
    }

    if (_trustedFinalYield == null || weight > _trustedFinalYield!) {
      _trustedFinalYield = weight;
    }

    if (flow.abs() < _settleFlowThreshold) {
      if (++_settleSamples >= _settleSampleCount) {
        _trustedFinalYield = weight;
        _stoppingYieldLocked = true;
      }
    } else {
      _settleSamples = 0;
    }
  }

  void _finishStopping() {
    _state = ShotState.finished;
    _stateStream.add(_state);
  }
}
