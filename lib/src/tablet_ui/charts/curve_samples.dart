import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/device/machine.dart';

const int defaultCurveCapacity = 1200;
const double pressureFlowAxisMax = 12;
const double _temperatureMargin = 6;
const double _temperatureStep = 2;
const double _weightHeadroom = 1.15;
const double _weightStep = 5;
const List<double> _timeSpans = [30, 45, 60, 90, 120];

double timeSpanFor(double seconds) {
  for (final span in _timeSpans) {
    if (seconds <= span) return span;
  }
  return (seconds / 60).ceilToDouble() * 60;
}

@immutable
class CurveAxes {
  final double seconds;
  final double weightMax;
  final double weightTarget;
  final double temperatureMin;
  final double temperatureMax;
  final double temperatureTarget;

  const CurveAxes({
    required this.seconds,
    required this.weightMax,
    required this.weightTarget,
    required this.temperatureMin,
    required this.temperatureMax,
    required this.temperatureTarget,
  });

  factory CurveAxes.initial({
    double weightTarget = 0,
    double temperatureTarget = 0,
  }) => CurveAxes(
    seconds: _timeSpans.first,
    weightMax: weightTarget > 0 ? weightTarget * _weightHeadroom : _weightStep,
    weightTarget: weightTarget,
    temperatureMin: temperatureTarget > 0
        ? temperatureTarget - _temperatureMargin
        : double.nan,
    temperatureMax: temperatureTarget > 0
        ? temperatureTarget + _temperatureMargin
        : double.nan,
    temperatureTarget: temperatureTarget,
  );

  CurveAxes including({
    required double seconds,
    required double weight,
    required double temperature,
  }) => CurveAxes(
    seconds: seconds <= this.seconds ? this.seconds : timeSpanFor(seconds),
    weightMax: weight.isNaN || weight <= weightMax
        ? weightMax
        : (weight / _weightStep).ceilToDouble() * _weightStep,
    weightTarget: weightTarget,
    temperatureMin: _lowerTemperature(temperature),
    temperatureMax: _upperTemperature(temperature),
    temperatureTarget: temperatureTarget,
  );

  CurveAxes comparedWith(CurveAxes other) => CurveAxes(
    seconds: math.max(seconds, other.seconds),
    weightMax: math.max(weightMax, other.weightMax),
    weightTarget: 0,
    temperatureMin: _outermost(
      temperatureMin,
      other.temperatureMin,
      math.min<double>,
    ),
    temperatureMax: _outermost(
      temperatureMax,
      other.temperatureMax,
      math.max<double>,
    ),
    temperatureTarget: 0,
  );

  static double _outermost(
    double a,
    double b,
    double Function(double, double) pick,
  ) {
    if (a.isNaN) return b;
    return b.isNaN ? a : pick(a, b);
  }

  double _lowerTemperature(double value) {
    if (value.isNaN) return temperatureMin;
    if (temperatureMin.isNaN) {
      return value.roundToDouble() - _temperatureMargin;
    }
    if (value >= temperatureMin) return temperatureMin;
    return (value / _temperatureStep).floorToDouble() * _temperatureStep;
  }

  double _upperTemperature(double value) {
    if (value.isNaN) return temperatureMax;
    if (temperatureMax.isNaN) {
      return value.roundToDouble() + _temperatureMargin;
    }
    if (value <= temperatureMax) return temperatureMax;
    return (value / _temperatureStep).ceilToDouble() * _temperatureStep;
  }

  @override
  bool operator ==(Object other) =>
      other is CurveAxes &&
      other.seconds == seconds &&
      other.weightMax == weightMax &&
      other.weightTarget == weightTarget &&
      _same(other.temperatureMin, temperatureMin) &&
      _same(other.temperatureMax, temperatureMax) &&
      other.temperatureTarget == temperatureTarget;

  @override
  int get hashCode => Object.hash(
    seconds,
    weightMax,
    weightTarget,
    temperatureMin,
    temperatureMax,
    temperatureTarget,
  );

  static bool _same(double a, double b) => a == b || (a.isNaN && b.isNaN);
}

class CurveSamples extends ChangeNotifier {
  final int capacity;
  final Float32List seconds;
  final Float32List pressure;
  final Float32List flow;
  final Float32List temperature;
  final Float32List weight;
  final Float32List targetPressure;
  final Float32List targetFlow;
  final Float32List targetTemperature;
  late final List<Float32List> _columns = [
    seconds,
    pressure,
    flow,
    temperature,
    weight,
    targetPressure,
    targetFlow,
    targetTemperature,
  ];
  final ValueNotifier<CurveAxes> _axes = ValueNotifier(CurveAxes.initial());

  int _length = 0;
  int _stride = 1;
  int _skipped = 0;

  CurveSamples({this.capacity = defaultCurveCapacity})
    : assert(capacity >= 2),
      seconds = Float32List(capacity),
      pressure = Float32List(capacity),
      flow = Float32List(capacity),
      temperature = Float32List(capacity),
      weight = Float32List(capacity),
      targetPressure = Float32List(capacity),
      targetFlow = Float32List(capacity),
      targetTemperature = Float32List(capacity);

  factory CurveSamples.fromMeasurements(
    List<ShotSnapshot> measurements, {
    double weightTarget = 0,
    double temperatureTarget = 0,
  }) {
    final samples = CurveSamples(capacity: math.max(2, measurements.length))
      ..reset(weightTarget: weightTarget, temperatureTarget: temperatureTarget);
    final first = firstFlowIndex(measurements);
    if (measurements.isEmpty) return samples;
    final start = measurements[first].machine.timestamp;
    for (final sample in measurements.skip(first)) {
      final machine = sample.machine;
      samples.add(
        seconds: machine.timestamp.difference(start).inMilliseconds / 1000,
        pressure: machine.pressure,
        flow: machine.flow,
        temperature: machine.groupTemperature,
        weight: sample.scale?.weight,
        targetPressure: machine.targetPressure,
        targetFlow: machine.targetFlow,
        targetTemperature: machine.targetGroupTemperature,
      );
    }
    return samples;
  }

  int get length => _length;

  bool get isEmpty => _length == 0;

  ValueListenable<CurveAxes> get axes => _axes;

  bool get hasWeight {
    for (var i = 0; i < _length; i++) {
      if (!weight[i].isNaN) return true;
    }
    return false;
  }

  bool get hasPressureOrFlow => _reads(pressure) || _reads(flow);

  bool get hasTemperature => _reads(temperature);

  bool _reads(Float32List column) {
    for (var i = 0; i < _length; i++) {
      if (column[i] > 0) return true;
    }
    return false;
  }

  int? indexAt(double moment) {
    if (_length == 0) return null;
    final end = seconds[_length - 1];
    final slack = _length < 2 ? 0 : end - seconds[_length - 2];
    if (moment < 0 || moment > end + slack) return null;
    var low = 0;
    var high = _length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (seconds[middle] < moment) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    final before = math.max(0, low - 1);
    return moment - seconds[before] < seconds[low] - moment ? before : low;
  }

  void reset({double weightTarget = 0, double temperatureTarget = 0}) {
    _length = 0;
    _stride = 1;
    _skipped = 0;
    _axes.value = CurveAxes.initial(
      weightTarget: weightTarget,
      temperatureTarget: temperatureTarget,
    );
    notifyListeners();
  }

  void retarget({double weightTarget = 0, double temperatureTarget = 0}) {
    var axes = CurveAxes.initial(
      weightTarget: weightTarget,
      temperatureTarget: temperatureTarget,
    );
    for (var i = 0; i < _length; i++) {
      axes = _including(axes, i);
    }
    _axes.value = axes;
  }

  void add({
    required double seconds,
    required double pressure,
    required double flow,
    required double temperature,
    double? weight,
    double targetPressure = 0,
    double targetFlow = 0,
    double targetTemperature = 0,
  }) {
    if (++_skipped < _stride) return;
    _skipped = 0;
    if (_length == capacity) _thin();
    final index = _length++;
    this.seconds[index] = seconds;
    this.pressure[index] = pressure;
    this.flow[index] = flow;
    this.temperature[index] = temperature;
    this.weight[index] = weight ?? double.nan;
    this.targetPressure[index] = _controlled(targetPressure);
    this.targetFlow[index] = _controlled(targetFlow);
    this.targetTemperature[index] = _controlled(targetTemperature);
    _axes.value = _including(_axes.value, index);
    notifyListeners();
  }

  CurveAxes _including(CurveAxes axes, int index) => axes
      .including(
        seconds: seconds[index],
        weight: weight[index],
        temperature: temperature[index],
      )
      .including(
        seconds: seconds[index],
        weight: double.nan,
        temperature: targetTemperature[index],
      );

  static double _controlled(double target) => target > 0 ? target : double.nan;

  void _thin() {
    final kept = (_length + 1) ~/ 2;
    for (final column in _columns) {
      for (var i = 1; i < kept; i++) {
        column[i] = column[i * 2];
      }
    }
    _length = kept;
    _stride *= 2;
  }

  @override
  void dispose() {
    _axes.dispose();
    super.dispose();
  }
}

bool isFlowingSubstate(MachineSubstate substate) => switch (substate) {
  MachineSubstate.preinfusion || MachineSubstate.pouring => true,
  _ => false,
};

int firstFlowIndex(List<ShotSnapshot> measurements) {
  final index = measurements.indexWhere(
    (sample) => isFlowingSubstate(sample.machine.state.substate),
  );
  return index < 0 ? 0 : index;
}

Duration? extractionDuration(List<ShotSnapshot> measurements) {
  if (measurements.length < 2) return null;
  final first = firstFlowIndex(measurements);
  final last = measurements.lastIndexWhere(
    (sample) => sample.machine.state.state == MachineState.espresso,
  );
  final end = last > first ? last : measurements.length - 1;
  return measurements[end].machine.timestamp.difference(
    measurements[first].machine.timestamp,
  );
}
