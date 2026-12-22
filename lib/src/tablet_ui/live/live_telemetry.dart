import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

const Duration liveReadoutInterval = Duration(milliseconds: 200);

@immutable
class LiveTargets {
  final double seconds;
  final double weight;
  final double temperature;

  const LiveTargets({
    required this.seconds,
    this.weight = 0,
    this.temperature = 0,
  });

  @override
  bool operator ==(Object other) =>
      other is LiveTargets &&
      other.seconds == seconds &&
      other.weight == weight &&
      other.temperature == temperature;

  @override
  int get hashCode => Object.hash(seconds, weight, temperature);
}

@immutable
class LiveReadout {
  final String value;
  final String elapsed;
  final String pressure;
  final String flow;
  final String temperature;
  final String weightFlow;

  const LiveReadout({
    required this.value,
    required this.elapsed,
    required this.pressure,
    required this.flow,
    required this.temperature,
    required this.weightFlow,
  });

  static const empty = LiveReadout(
    value: '',
    elapsed: '',
    pressure: '-',
    flow: '-',
    temperature: '-',
    weightFlow: '-',
  );

  @override
  bool operator ==(Object other) =>
      other is LiveReadout &&
      other.value == value &&
      other.elapsed == elapsed &&
      other.pressure == pressure &&
      other.flow == flow &&
      other.temperature == temperature &&
      other.weightFlow == weightFlow;

  @override
  int get hashCode =>
      Object.hash(value, elapsed, pressure, flow, temperature, weightFlow);
}

class LiveTelemetry {
  final DateTime Function() clock;
  final CurveSamples samples;
  final ValueNotifier<LiveReadout> _readout = ValueNotifier(LiveReadout.empty);
  final ValueNotifier<double> _progress = ValueNotifier(0);

  LiveMode? _mode;
  LiveTargets _targets = const LiveTargets(seconds: 1);
  DateTime? _startedAt;
  Duration _finalElapsed = Duration.zero;
  double? _weight;
  double _weightFlow = 0;
  MachineSnapshot? _machine;
  Timer? _ticker;

  LiveTelemetry({
    this.clock = DateTime.now,
    int capacity = defaultCurveCapacity,
  }) : samples = CurveSamples(capacity: capacity);

  ValueListenable<LiveReadout> get readout => _readout;

  ValueListenable<double> get progress => _progress;

  double? get weight => _weight;

  bool get isWeighing =>
      _weight != null &&
      _targets.weight > 0 &&
      (_mode == LiveMode.espresso || _mode == LiveMode.hotWater);

  Duration get elapsed {
    if (_ticker == null) return _finalElapsed;
    final started = _startedAt;
    if (started == null) return Duration.zero;
    final elapsed = clock().difference(started);
    return elapsed.isNegative ? Duration.zero : elapsed;
  }

  double get _elapsedSeconds => elapsed.inMilliseconds / 1000;

  void begin(LiveMode mode, LiveTargets targets, {double? weight}) {
    _mode = mode;
    _targets = targets;
    _startedAt = mode == LiveMode.espresso ? null : clock();
    _finalElapsed = Duration.zero;
    _weight = weight;
    _weightFlow = 0;
    _machine = null;
    samples.reset(
      weightTarget: targets.weight,
      temperatureTarget: targets.temperature,
    );
    _ticker?.cancel();
    _ticker = Timer.periodic(liveReadoutInterval, (_) => _publish());
    _publish();
  }

  void addMachine(MachineSnapshot snapshot) {
    final mode = _mode;
    if (mode == null || _ticker == null) return;
    _machine = snapshot;
    if (_startedAt == null && isFlowingSubstate(snapshot.state.substate)) {
      _startedAt = clock();
    }
    if (_startedAt == null) return;
    final espresso = mode == LiveMode.espresso;
    samples.add(
      seconds: _elapsedSeconds,
      pressure: snapshot.pressure,
      flow: snapshot.flow,
      temperature: _temperatureOf(mode, snapshot),
      weight: _weight,
      targetPressure: espresso ? snapshot.targetPressure : 0,
      targetFlow: espresso ? snapshot.targetFlow : 0,
      targetTemperature: espresso ? snapshot.targetGroupTemperature : 0,
    );
    _progress.value = _progressNow();
  }

  void addWeight(WeightSnapshot snapshot) {
    if (_ticker == null) return;
    _weight = snapshot.weight;
    _weightFlow = snapshot.weightFlow;
    _progress.value = _progressNow();
  }

  void clearWeight() {
    if (_ticker == null) return;
    _weight = null;
    _weightFlow = 0;
  }

  void retarget(LiveTargets targets) {
    if (_ticker == null) return;
    _targets = targets;
    samples.retarget(
      weightTarget: targets.weight,
      temperatureTarget: targets.temperature,
    );
  }

  void extendTo(double seconds) {
    if (_ticker == null) return;
    _targets = LiveTargets(
      seconds: seconds,
      weight: _targets.weight,
      temperature: _targets.temperature,
    );
  }

  void end() {
    if (_ticker == null) return;
    _publish();
    _finalElapsed = elapsed;
    _ticker?.cancel();
    _ticker = null;
  }

  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    samples.dispose();
    _readout.dispose();
    _progress.dispose();
  }

  void _publish() {
    final machine = _machine;
    final mode = _mode!;
    _progress.value = _progressNow();
    _readout.value = LiveReadout(
      value: _valueLabel(mode),
      elapsed: '${_elapsedSeconds.toStringAsFixed(1)} s',
      pressure: machine?.pressure.toStringAsFixed(1) ?? '-',
      flow: machine?.flow.toStringAsFixed(1) ?? '-',
      temperature: machine == null
          ? '-'
          : _temperatureOf(mode, machine).toStringAsFixed(1),
      weightFlow: _weight == null ? '-' : _weightFlow.toStringAsFixed(1),
    );
  }

  double _progressNow() {
    if (_startedAt == null) return 0;
    final weight = _weight;
    if (isWeighing && weight != null) {
      return (weight / _targets.weight).clamp(0.0, 1.0);
    }
    return (_elapsedSeconds / _targets.seconds).clamp(0.0, 1.0);
  }

  String _valueLabel(LiveMode mode) {
    final weight = _weight;
    if (isWeighing && weight != null) {
      final shown = _startedAt == null || weight < 0 ? 0.0 : weight;
      return mode == LiveMode.espresso
          ? '${shown.toStringAsFixed(1)} g'
          : '${shown.round()} ml';
    }
    if (mode == LiveMode.espresso) {
      return '${(_progressNow() * 100).round()}%';
    }
    final remaining = (_targets.seconds - _elapsedSeconds).ceil();
    return '${remaining < 0 ? 0 : remaining} s left';
  }

  static double _temperatureOf(LiveMode mode, MachineSnapshot snapshot) =>
      switch (mode) {
        LiveMode.steam => snapshot.steamTemperature.toDouble(),
        LiveMode.hotWater => snapshot.mixTemperature,
        LiveMode.espresso || LiveMode.flush => snapshot.groupTemperature,
      };
}
