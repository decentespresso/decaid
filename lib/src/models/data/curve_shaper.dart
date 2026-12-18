import 'package:equatable/equatable.dart';
import 'package:flutter/widgets.dart';

const double _gridTolerance = 1e-9;

enum CurveDirection { both, rise, fall }

@immutable
class CurvePoint extends Equatable {
  final double pressure;
  final double flow;

  CurvePoint({required double pressure, required double flow})
    : pressure = _canonicalGridValue(
        pressure,
        name: 'pressure',
        min: 0.5,
        max: 13.5,
        unitsPerWhole: 10,
        resolutionDescription: '0.1 bar',
      ),
      flow = _canonicalGridValue(
        flow,
        name: 'flow',
        min: 0,
        max: 20,
        unitsPerWhole: 10,
        resolutionDescription: '0.1 mL/s',
      );

  @override
  List<Object?> get props => [pressure, flow];
}

@immutable
class PumpCurve extends Equatable {
  static const int _maxPoints = 8;

  final List<CurvePoint> points;

  PumpCurve(Iterable<CurvePoint> points) : points = _snapshotPoints(points) {
    for (var index = 1; index < this.points.length; index++) {
      final previous = this.points[index - 1];
      final current = this.points[index];
      final previousPressure = _gridUnits(previous.pressure, 10);
      final currentPressure = _gridUnits(current.pressure, 10);
      if (currentPressure - previousPressure < 5) {
        throw ArgumentError(
          'Curve points must rise in pressure by at least 0.5 bar',
        );
      }
      final previousFlow = _gridUnits(previous.flow, 10);
      final currentFlow = _gridUnits(current.flow, 10);
      if (currentFlow > previousFlow) {
        throw ArgumentError('Curve points must have non-increasing flow');
      }
    }
  }

  static List<CurvePoint> _snapshotPoints(Iterable<CurvePoint> points) {
    final snapshot = points.take(_maxPoints + 1).toList(growable: false);
    if (snapshot.length > _maxPoints) {
      throw ArgumentError.value(
        snapshot.length,
        'points',
        'must contain at most $_maxPoints points',
      );
    }
    return List<CurvePoint>.unmodifiable(snapshot);
  }

  @override
  List<Object?> get props => [points];
}

@immutable
class CurveSmoothing extends Equatable {
  final CurveDirection flowDirection;
  final CurveDirection pressureDirection;
  final double fastFlowTimeConstant;
  final double fastPressureTimeConstant;
  final double extraFastPressureFilter;
  final double smoothPressureRamp;
  final double smoothFlowRamp;

  CurveSmoothing({
    this.flowDirection = CurveDirection.both,
    this.pressureDirection = CurveDirection.both,
    double fastFlowTimeConstant = 0,
    double fastPressureTimeConstant = 0,
    double extraFastPressureFilter = 0,
    double smoothPressureRamp = 0,
    double smoothFlowRamp = 0,
  }) : fastFlowTimeConstant = _canonicalTime(
         fastFlowTimeConstant,
         'fastFlowTimeConstant',
       ),
       fastPressureTimeConstant = _canonicalTime(
         fastPressureTimeConstant,
         'fastPressureTimeConstant',
       ),
       extraFastPressureFilter = _canonicalTime(
         extraFastPressureFilter,
         'extraFastPressureFilter',
       ),
       smoothPressureRamp = _canonicalTime(
         smoothPressureRamp,
         'smoothPressureRamp',
       ),
       smoothFlowRamp = _canonicalTime(smoothFlowRamp, 'smoothFlowRamp');

  @override
  List<Object?> get props => [
    flowDirection,
    pressureDirection,
    fastFlowTimeConstant,
    fastPressureTimeConstant,
    extraFastPressureFilter,
    smoothPressureRamp,
    smoothFlowRamp,
  ];
}

@immutable
class CurveShaper extends Equatable {
  final PumpCurve pumpCurve;
  final CurveSmoothing smoothing;

  CurveShaper({PumpCurve? pumpCurve, CurveSmoothing? smoothing})
    : pumpCurve = pumpCurve ?? PumpCurve(const []),
      smoothing = smoothing ?? CurveSmoothing();

  @override
  List<Object?> get props => [pumpCurve, smoothing];
}

double _canonicalTime(double value, String name) => _canonicalGridValue(
  value,
  name: name,
  min: 0,
  max: 5,
  unitsPerWhole: 50,
  resolutionDescription: '0.02 second',
);

double _canonicalGridValue(
  double value, {
  required String name,
  required double min,
  required double max,
  required int unitsPerWhole,
  required String resolutionDescription,
}) {
  if (!value.isFinite) {
    throw ArgumentError.value(value, name, 'must be finite');
  }
  final valueTolerance = _gridTolerance / unitsPerWhole;
  if (value < min - valueTolerance || value > max + valueTolerance) {
    throw ArgumentError.value(value, name, 'must be between $min and $max');
  }
  final scaled = value * unitsPerWhole;
  final units = scaled.round();
  if ((scaled - units).abs() > _gridTolerance) {
    throw ArgumentError.value(
      value,
      name,
      'must use $resolutionDescription resolution',
    );
  }
  return units / unitsPerWhole;
}

int _gridUnits(double value, int unitsPerWhole) =>
    (value * unitsPerWhole).round();
