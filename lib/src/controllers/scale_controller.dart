import 'dart:async';

import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/weight_flow_calculator.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/util/kalman_flow_estimator.dart';
import 'package:reaprime/src/util/moving_average.dart';
import 'package:rxdart/rxdart.dart';

class ScaleController {
  Scale? _scale;

  StreamSubscription<ConnectionState>? _scaleConnection;
  StreamSubscription<ScaleSnapshot>? _scaleSnapshot;
  StreamSubscription<String>? _measurementDiscontinuities;

  String? _lastConnectedDeviceId;
  String? get lastConnectedDeviceId => _lastConnectedDeviceId;
  int _connectionGeneration = 0;
  int get connectionGeneration => _connectionGeneration;
  bool _snapshotSessionActive = false;
  WeightSnapshot? _currentWeightSnapshot;
  WeightSnapshot? get currentWeightSnapshot => _currentWeightSnapshot;

  final Logger log = Logger('ScaleController');
  final DeviceOperationAdmission? _admission;

  ScaleController({this._admission});

  DeviceOperationAdmission? get admission => _admission;

  void dispose() {
    _scaleSnapshot?.cancel();
    _scaleSnapshot = null;
    _scaleConnection?.cancel();
    _scaleConnection = null;
    _measurementDiscontinuities?.cancel();
    _measurementDiscontinuities = null;
    if (!_connectionController.isClosed) {
      _connectionController.close();
    }
    if (!_weightSnapshotController.isClosed) {
      _weightSnapshotController.close();
    }
    _snapshotSessionActive = false;
    _currentWeightSnapshot = null;
  }

  Future<void> connectToScale(Scale scale) async {
    final previous = _scale;
    _onDisconnect();
    final generation = _connectionGeneration;
    if (previous != null && previous.deviceId != scale.deviceId) {
      try {
        if (previous is TransportHandoffScale) {
          await (previous as TransportHandoffScale).disconnectForHandoff();
        } else {
          await previous.disconnect();
        }
      } catch (e) {
        log.warning(
          'Failed to disconnect previous scale ${previous.deviceId}',
          e,
        );
      }
    }
    if (generation != _connectionGeneration) return;
    final snapshotSubscription = scale.currentSnapshot.listen(_processSnapshot);
    _scaleSnapshot = snapshotSubscription;
    try {
      await scale.onConnect();
    } catch (e) {
      log.warning('Scale failed to connect (onConnect threw)', e);
      await _releaseSnapshotSubscription(snapshotSubscription);
      if (generation == _connectionGeneration) {
        _connectionController.add(ConnectionState.disconnected);
      }
      rethrow;
    }
    if (generation != _connectionGeneration) {
      await _releaseSnapshotSubscription(snapshotSubscription);
      return;
    }
    final state = await scale.connectionState.first;
    if (generation != _connectionGeneration) {
      await _releaseSnapshotSubscription(snapshotSubscription);
      return;
    }
    if (state != ConnectionState.connected) {
      log.warning('Scale failed to connect (state: ${state.name})');
      await _releaseSnapshotSubscription(snapshotSubscription);
      _connectionController.add(ConnectionState.disconnected);
      throw StateError('Scale failed to connect (state: ${state.name})');
    }
    _snapshotSessionActive = true;
    _scale = scale;
    _lastConnectedDeviceId = scale.deviceId;
    _scaleConnection = scale.connectionState.listen(_processConnection);
    _watchMeasurementDiscontinuities(scale);
    if (scale is ScaleSnapshotHandoff) {
      (scale as ScaleSnapshotHandoff).activateSnapshots();
    }
  }

  void invalidatePendingConnectionAttempt() {
    _connectionGeneration++;
  }

  void retireConnectedScale(Scale scale) {
    if (identical(_scale, scale)) {
      _onDisconnect();
      _connectionController.add(ConnectionState.disconnected);
    }
  }

  Future<void> _releaseSnapshotSubscription(
    StreamSubscription<ScaleSnapshot> subscription,
  ) async {
    await subscription.cancel();
    if (identical(_scaleSnapshot, subscription)) _scaleSnapshot = null;
  }

  Future<void> adoptScale(Scale scale) async {
    final previous = _scale;
    _onDisconnect();
    if (previous != null && previous.deviceId != scale.deviceId) {
      try {
        if (previous is TransportHandoffScale) {
          await (previous as TransportHandoffScale).disconnectForHandoff();
        } else {
          await previous.disconnect();
        }
      } catch (e) {
        log.warning(
          'Failed to disconnect previous scale ${previous.deviceId}',
          e,
        );
      }
    }
    _scaleSnapshot = scale.currentSnapshot.listen(_processSnapshot);
    final state = await scale.connectionState.first;
    if (state != ConnectionState.connected) {
      log.warning('Adopted scale not connected (state: ${state.name})');
      _scaleSnapshot?.cancel();
      _scaleSnapshot = null;
      _connectionController.add(ConnectionState.disconnected);
      throw StateError('Adopted scale not connected (state: ${state.name})');
    }
    _snapshotSessionActive = true;
    _scale = scale;
    _lastConnectedDeviceId = scale.deviceId;
    _scaleConnection = scale.connectionState.listen(_processConnection);
    _watchMeasurementDiscontinuities(scale);
    if (scale is ScaleSnapshotHandoff) {
      (scale as ScaleSnapshotHandoff).activateSnapshots();
    }
  }

  void _onDisconnect() {
    _snapshotSessionActive = false;
    _scaleSnapshot?.cancel();
    _scaleConnection?.cancel();
    _measurementDiscontinuities?.cancel();
    _scale = null;
    _scaleConnection = null;
    _measurementDiscontinuities = null;
    _startNewMeasurementSeries();
  }

  void _startNewMeasurementSeries() {
    _connectionGeneration++;
    _currentWeightSnapshot = null;
    _resetDisplayEstimator();
    _kalmanEstimator = null;
    _lastSnapshotTime = null;
    _flowSettleUntil = null;
  }

  void _watchMeasurementDiscontinuities(Scale scale) {
    if (scale is! MeasurementDiscontinuityScale) return;
    _measurementDiscontinuities = (scale as MeasurementDiscontinuityScale)
        .measurementDiscontinuities
        .listen(_onMeasurementDiscontinuity);
  }

  void _onMeasurementDiscontinuity(String reason) {
    log.info('Scale measurement discontinuity: $reason');
    _startNewMeasurementSeries();
  }

  Scale connectedScale() {
    if (_scale == null) {
      throw const DeviceNotConnectedException.scale();
    }
    return _scale!;
  }

  static const Duration defaultTareRetryInterval = Duration(seconds: 1);

  Duration get tareRetryInterval {
    final Scale scale;
    try {
      scale = connectedScale();
    } on Object {
      return defaultTareRetryInterval;
    }
    return scale is TareRetryIntervalScale
        ? (scale as TareRetryIntervalScale).tareRetryInterval
        : defaultTareRetryInterval;
  }

  final BehaviorSubject<ConnectionState> _connectionController =
      BehaviorSubject.seeded(ConnectionState.discovered);

  Stream<ConnectionState> get connectionState => _connectionController.stream;
  ConnectionState get currentConnectionState => _connectionController.value;

  final StreamController<WeightSnapshot> _weightSnapshotController =
      StreamController.broadcast();

  Stream<WeightSnapshot> get weightSnapshot => _weightSnapshotController.stream;

  static const defaultSmoothingWindow = Duration(milliseconds: 600);
  static const defaultMovingAverageSamples = 10;
  static const minSmoothingWindowMs = 100;
  static const maxSmoothingWindowMs = 2000;
  static const minMovingAverageSamples = 1;
  static const maxMovingAverageSamples = 50;

  Duration _smoothingWindow = defaultSmoothingWindow;
  int _movingAverageSamples = defaultMovingAverageSamples;

  int get flowSmoothingWindowMs => _smoothingWindow.inMilliseconds;
  int get flowSmoothingSamples => _movingAverageSamples;

  MovingAverage weightFlowAverage = MovingAverage(defaultMovingAverageSamples);
  FlowCalculator _flowCalculator = FlowCalculator(
    windowDuration: defaultSmoothingWindow,
  );

  DateTime? _lastSnapshotTime;

  DateTime? _flowSettleUntil;

  KalmanFlowEstimator? _kalmanEstimator;

  Future<void> connectAddressedScale(Scale scale) =>
      _runScaleBackend(scale, HostOperationKind.connection, scale.onConnect);

  Future<void> disconnectAddressedScale(Scale scale) => _runScaleBackend(
    scale,
    HostOperationKind.disconnect,
    scale.disconnect,
    cleanup: true,
  );

  Future<void> tareAddressedScale(Scale scale) async {
    await _runScaleCommandOn(scale, (scale) => scale.tare());
  }

  Future<void> wakeDisplayOnScale(Scale scale) =>
      _runScaleCommandOn(scale, (scale) => scale.wakeDisplay());

  Future<void> sleepDisplayOnScale(Scale scale) =>
      _runScaleCommandOn(scale, (scale) => scale.sleepDisplay());

  Future<void> startTimerOnScale(Scale scale) =>
      _runScaleCommandOn(scale, (scale) => scale.startTimer());

  Future<void> stopTimerOnScale(Scale scale) =>
      _runScaleCommandOn(scale, (scale) => scale.stopTimer());

  Future<void> resetTimerOnScale(Scale scale) =>
      _runScaleCommandOn(scale, (scale) => scale.resetTimer());

  Future<void> tare() async {
    await tareAddressedScale(connectedScale());
    resetFlowEstimation();
  }

  Future<void> startTimer() => _runScaleCommand((scale) => scale.startTimer());

  Future<void> stopTimer() => _runScaleCommand((scale) => scale.stopTimer());

  Future<void> resetTimer() => _runScaleCommand((scale) => scale.resetTimer());

  Future<void> _runScaleCommand(Future<void> Function(Scale scale) command) {
    return _runScaleCommandOn(connectedScale(), command);
  }

  Future<void> _runScaleCommandOn(
    Scale scale,
    Future<void> Function(Scale scale) command,
  ) {
    return _runScaleBackend(scale, HostOperationKind.scaleCommand, () {
      return command(scale);
    });
  }

  Future<void> _runScaleBackend(
    Scale scale,
    HostOperationKind kind,
    Future<void> Function() command, {
    bool cleanup = false,
  }) {
    final admission = _admission;
    if (admission == null) return Future.sync(command);
    final result = cleanup
        ? admission.tryAcquireCleanupOperation(kind)
        : admission.tryAcquireHostOperation(kind);
    final lease = result.value;
    if (lease == null) {
      throw ScaleOperationException(
        'Scale operation refused',
        code: 'maintenance',
      );
    }
    return admission.trackBackend(lease, Future.sync(command));
  }

  void resetFlowEstimation() {
    _kalmanEstimator?.reset(0.0);
    _resetDisplayEstimator();
    _flowSettleUntil = _lastSnapshotTime?.add(_smoothingWindow);
  }

  void setFlowSmoothing({
    required int windowMs,
    required int movingAverageSamples,
  }) {
    if (windowMs < minSmoothingWindowMs || windowMs > maxSmoothingWindowMs) {
      throw RangeError.range(
        windowMs,
        minSmoothingWindowMs,
        maxSmoothingWindowMs,
        'windowMs',
      );
    }
    if (movingAverageSamples < minMovingAverageSamples ||
        movingAverageSamples > maxMovingAverageSamples) {
      throw RangeError.range(
        movingAverageSamples,
        minMovingAverageSamples,
        maxMovingAverageSamples,
        'movingAverageSamples',
      );
    }
    _smoothingWindow = Duration(milliseconds: windowMs);
    _movingAverageSamples = movingAverageSamples;
    _resetDisplayEstimator();
    _flowSettleUntil = null;
  }

  void _resetDisplayEstimator() {
    _flowCalculator = FlowCalculator(windowDuration: _smoothingWindow);
    weightFlowAverage = MovingAverage(_movingAverageSamples);
  }

  void _processSnapshot(ScaleSnapshot snapshot) {
    if (!_snapshotSessionActive) {
      return;
    }
    _lastSnapshotTime = snapshot.timestamp;

    // Control estimator is always fed the raw weight sample; the signed,
    // control-oriented flow it produces is what shot sequencing consumes.
    _kalmanEstimator ??= KalmanFlowEstimator(initialWeight: snapshot.weight);
    final (_, controlFlow) = _kalmanEstimator!.addSample(
      snapshot.timestamp,
      snapshot.weight,
    );

    // Display estimator stays warm as the fallback when the device provides
    // no flow of its own.
    final rawFlow = _flowCalculator.addSample(
      snapshot.timestamp,
      snapshot.weight,
    );
    weightFlowAverage.add(rawFlow);
    final settling =
        _flowSettleUntil != null &&
        snapshot.timestamp.isBefore(_flowSettleUntil!);
    final displayFlow =
        snapshot.flow ?? (settling ? 0.0 : weightFlowAverage.average);

    final weightSnapshot = WeightSnapshot(
      timestamp: snapshot.timestamp,
      weight: snapshot.weight,
      weightFlow: displayFlow,
      controlWeightFlow: controlFlow,
      battery: snapshot.batteryLevel,
      timerValue: snapshot.timerValue,
      connectionGeneration: _connectionGeneration,
    );
    _currentWeightSnapshot = weightSnapshot;
    _weightSnapshotController.add(weightSnapshot);
  }

  void _processConnection(ConnectionState d) {
    log.info('scale connection update: ${d.name}');
    _connectionController.add(d);
    if (d == ConnectionState.disconnected) {
      _onDisconnect();
    }
  }
}

class WeightSnapshot {
  final DateTime timestamp;
  final double weight;
  final double weightFlow;
  final double controlWeightFlow;
  final int? battery;
  final Duration? timerValue;
  final int connectionGeneration;
  WeightSnapshot({
    required this.timestamp,
    required this.weight,
    required this.weightFlow,
    double? controlWeightFlow,
    this.battery,
    this.timerValue,
    this.connectionGeneration = 0,
  }) : controlWeightFlow = controlWeightFlow ?? weightFlow;

  Map<String, dynamic> toJson() {
    return {
      "timestamp": timestamp.toIso8601String(),
      "weight": weight,
      "weightFlow": weightFlow,
      "battery": battery,
      "timerValue": timerValue?.inMilliseconds,
    };
  }

  factory WeightSnapshot.fromJson(Map<String, dynamic> json) {
    return WeightSnapshot(
      timestamp: DateTime.parse(json["timestamp"]),
      weight: json["weight"],
      weightFlow: json["weightFlow"],
      battery: json["battery"],
      timerValue: json["timerValue"] != null
          ? Duration(milliseconds: json["timerValue"])
          : null,
    );
  }
}
