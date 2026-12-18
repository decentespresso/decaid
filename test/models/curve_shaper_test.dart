import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/curve_shaper.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_hash.dart';

CurveSmoothing _sampleSmoothing({
  CurveDirection flowDirection = CurveDirection.rise,
  CurveDirection pressureDirection = CurveDirection.fall,
  double fastFlowTimeConstant = 0.4,
  double fastPressureTimeConstant = 0.6,
  double extraFastPressureFilter = 0.1,
  double smoothPressureRamp = 1.2,
  double smoothFlowRamp = 0.8,
}) => CurveSmoothing(
  flowDirection: flowDirection,
  pressureDirection: pressureDirection,
  fastFlowTimeConstant: fastFlowTimeConstant,
  fastPressureTimeConstant: fastPressureTimeConstant,
  extraFastPressureFilter: extraFastPressureFilter,
  smoothPressureRamp: smoothPressureRamp,
  smoothFlowRamp: smoothFlowRamp,
);

CurveShaper _sampleShaper() => CurveShaper(
  pumpCurve: PumpCurve([
    CurvePoint(pressure: 6.0, flow: 4.0),
    CurvePoint(pressure: 9.0, flow: 2.0),
  ]),
  smoothing: _sampleSmoothing(),
);

Profile _sampleProfile() => Profile(
  version: '2',
  title: 'Shaped profile',
  notes: 'Notes',
  author: 'Author',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'preinfusion',
      transition: TransitionType.fast,
      volume: 0,
      seconds: 10,
      temperature: 93,
      sensor: TemperatureSensor.coffee,
      pressure: 3,
    ),
    ProfileStepFlow(
      name: 'pour',
      transition: TransitionType.smooth,
      volume: 36,
      seconds: 25,
      temperature: 93,
      sensor: TemperatureSensor.coffee,
      flow: 2,
    ),
  ],
  targetVolume: 36,
  targetWeight: 36,
  targetVolumeCountStart: 0,
  tankTemperature: 93,
);

Map<String, CurveSmoothing Function(double)> _timeFieldBuilders() => {
  'fastFlowTimeConstant': (value) =>
      CurveSmoothing(fastFlowTimeConstant: value),
  'fastPressureTimeConstant': (value) =>
      CurveSmoothing(fastPressureTimeConstant: value),
  'extraFastPressureFilter': (value) =>
      CurveSmoothing(extraFastPressureFilter: value),
  'smoothPressureRamp': (value) => CurveSmoothing(smoothPressureRamp: value),
  'smoothFlowRamp': (value) => CurveSmoothing(smoothFlowRamp: value),
};

void main() {
  group('CurveShaper defaults', () {
    test('defaults to both directions, zero times and no curve points', () {
      final shaper = CurveShaper();

      expect(shaper.pumpCurve.points, isEmpty);
      expect(shaper.smoothing.flowDirection, CurveDirection.both);
      expect(shaper.smoothing.pressureDirection, CurveDirection.both);
      expect(shaper.smoothing.fastFlowTimeConstant, 0.0);
      expect(shaper.smoothing.fastPressureTimeConstant, 0.0);
      expect(shaper.smoothing.extraFastPressureFilter, 0.0);
      expect(shaper.smoothing.smoothPressureRamp, 0.0);
      expect(shaper.smoothing.smoothFlowRamp, 0.0);
      expect(
        shaper,
        equals(
          CurveShaper(
            pumpCurve: PumpCurve(const []),
            smoothing: CurveSmoothing(),
          ),
        ),
      );
    });

    test('Profile defaults curveShaper to absent with const constructor', () {
      const profile = Profile(
        version: '2',
        title: 'Default',
        notes: '',
        author: '',
        beverageType: BeverageType.espresso,
        steps: [],
        targetVolumeCountStart: 0,
        tankTemperature: 93,
      );

      expect(profile.curveShaper, isNull);
    });

    test('Profile equality includes curveShaper', () {
      final base = _sampleProfile();
      final shaped = base.copyWith(curveShaper: _sampleShaper());
      final sameShaper = base.copyWith(curveShaper: _sampleShaper());
      final otherShaper = base.copyWith(
        curveShaper: CurveShaper(
          pumpCurve: PumpCurve([CurvePoint(pressure: 6.0, flow: 4.0)]),
        ),
      );

      expect(shaped, equals(sameShaper));
      expect(shaped, isNot(equals(base)));
      expect(shaped, isNot(equals(otherShaper)));
    });
  });

  group('CurveShaper components', () {
    test('PumpCurve defensively snapshots the supplied point list', () {
      final source = [CurvePoint(pressure: 6.0, flow: 4.0)];
      final curve = PumpCurve(source);

      source.add(CurvePoint(pressure: 9.0, flow: 2.0));
      source[0] = CurvePoint(pressure: 7.0, flow: 3.0);

      expect(curve.points, equals([CurvePoint(pressure: 6.0, flow: 4.0)]));
      expect(curve.points, hasLength(1));
    });

    test('PumpCurve exposes an unmodifiable points list', () {
      final curve = PumpCurve([CurvePoint(pressure: 6.0, flow: 4.0)]);

      expect(
        () => curve.points.add(CurvePoint(pressure: 9.0, flow: 2.0)),
        throwsUnsupportedError,
      );
      expect(
        () => curve.points[0] = CurvePoint(pressure: 9.0, flow: 2.0),
        throwsUnsupportedError,
      );
    });

    test('CurvePoint equality compares pressure and flow', () {
      expect(
        CurvePoint(pressure: 9.0, flow: 2.0),
        equals(CurvePoint(pressure: 9.0, flow: 2.0)),
      );
      expect(
        CurvePoint(pressure: 9.0, flow: 2.0),
        isNot(equals(CurvePoint(pressure: 9.1, flow: 2.0))),
      );
      expect(
        CurvePoint(pressure: 9.0, flow: 2.0),
        isNot(equals(CurvePoint(pressure: 9.0, flow: 2.1))),
      );
    });

    test(
      'CurveShaper equality compares pump curve and every smoothing field',
      () {
        final baseCurve = PumpCurve([
          CurvePoint(pressure: 6.0, flow: 4.0),
          CurvePoint(pressure: 9.0, flow: 2.0),
        ]);
        final shaper = CurveShaper(
          pumpCurve: baseCurve,
          smoothing: _sampleSmoothing(),
        );

        expect(
          shaper,
          equals(
            CurveShaper(
              pumpCurve: PumpCurve([
                CurvePoint(pressure: 6.0, flow: 4.0),
                CurvePoint(pressure: 9.0, flow: 2.0),
              ]),
              smoothing: _sampleSmoothing(),
            ),
          ),
        );

        final variants = <String, CurveShaper>{
          'empty pump curve': CurveShaper(
            pumpCurve: PumpCurve(const []),
            smoothing: _sampleSmoothing(),
          ),
          'pump curve point': CurveShaper(
            pumpCurve: PumpCurve([CurvePoint(pressure: 6.0, flow: 4.0)]),
            smoothing: _sampleSmoothing(),
          ),
          'flow direction': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(flowDirection: CurveDirection.fall),
          ),
          'pressure direction': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(pressureDirection: CurveDirection.both),
          ),
          'fast flow time': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(fastFlowTimeConstant: 0.42),
          ),
          'fast pressure time': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(fastPressureTimeConstant: 0.62),
          ),
          'extra fast pressure filter': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(extraFastPressureFilter: 0.12),
          ),
          'smooth pressure ramp': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(smoothPressureRamp: 1.22),
          ),
          'smooth flow ramp': CurveShaper(
            pumpCurve: baseCurve,
            smoothing: _sampleSmoothing(smoothFlowRamp: 0.82),
          ),
        };

        for (final entry in variants.entries) {
          expect(
            shaper,
            isNot(equals(entry.value)),
            reason: '${entry.key} must affect CurveShaper equality',
          );
        }
      },
    );

    test('CurveShaper exposes each smoothing value in human units', () {
      final shaper = _sampleShaper();

      expect(shaper.pumpCurve.points, hasLength(2));
      expect(shaper.smoothing.flowDirection, CurveDirection.rise);
      expect(shaper.smoothing.pressureDirection, CurveDirection.fall);
      expect(shaper.smoothing.fastFlowTimeConstant, 0.4);
      expect(shaper.smoothing.fastPressureTimeConstant, 0.6);
      expect(shaper.smoothing.extraFastPressureFilter, 0.1);
      expect(shaper.smoothing.smoothPressureRamp, 1.2);
      expect(shaper.smoothing.smoothFlowRamp, 0.8);
    });
  });

  group('CurveShaper independent options', () {
    test('permits pump curve only with default smoothing', () {
      final shaper = CurveShaper(
        pumpCurve: PumpCurve([CurvePoint(pressure: 6.0, flow: 4.0)]),
      );

      expect(shaper.pumpCurve.points, hasLength(1));
      expect(shaper.smoothing, equals(CurveSmoothing()));
    });

    test('permits smoothing only with no pump curve points', () {
      final smoothing = CurveSmoothing(
        flowDirection: CurveDirection.rise,
        fastFlowTimeConstant: 0.5,
      );
      final shaper = CurveShaper(smoothing: smoothing);

      expect(shaper.pumpCurve.points, isEmpty);
      expect(shaper.smoothing, equals(smoothing));
    });

    test('permits independent flow and pressure directions', () {
      final shaper = CurveShaper(
        smoothing: _sampleSmoothing(
          flowDirection: CurveDirection.rise,
          pressureDirection: CurveDirection.fall,
        ),
      );
      final reversed = CurveShaper(
        smoothing: _sampleSmoothing(
          flowDirection: CurveDirection.fall,
          pressureDirection: CurveDirection.rise,
        ),
      );

      expect(shaper.smoothing.flowDirection, CurveDirection.rise);
      expect(shaper.smoothing.pressureDirection, CurveDirection.fall);
      expect(shaper, isNot(equals(reversed)));
    });

    test('permits pump curve and smoothing together', () {
      final shaper = _sampleShaper();

      expect(shaper.pumpCurve.points, hasLength(2));
      expect(shaper.smoothing, equals(_sampleSmoothing()));
    });
  });

  group('Profile copy and clear', () {
    test('copyWith preserves curveShaper when omitted', () {
      final shaper = _sampleShaper();
      final shaped = _sampleProfile().copyWith(curveShaper: shaper);

      final updated = shaped.copyWith(title: 'Renamed');

      expect(updated.curveShaper, equals(shaper));
      expect(updated.title, 'Renamed');
    });

    test('copyWith replaces curveShaper explicitly', () {
      final shaped = _sampleProfile().copyWith(curveShaper: _sampleShaper());
      final replacement = CurveShaper(
        smoothing: CurveSmoothing(smoothFlowRamp: 0.5),
      );

      final updated = shaped.copyWith(curveShaper: replacement);

      expect(updated.curveShaper, equals(replacement));
    });

    test('copyWith clears curveShaper with clearCurveShaper', () {
      final shaped = _sampleProfile().copyWith(curveShaper: _sampleShaper());

      final cleared = shaped.copyWith(clearCurveShaper: true);

      expect(cleared.curveShaper, isNull);
    });

    test('adjustTemperature preserves curveShaper and step transitions', () {
      final shaped = _sampleProfile().copyWith(curveShaper: _sampleShaper());

      final adjusted = shaped.adjustTemperature(-2);

      expect(adjusted.curveShaper, equals(shaped.curveShaper));
      expect(
        adjusted.steps.map((step) => step.transition).toList(),
        equals([TransitionType.fast, TransitionType.smooth]),
      );
      expect(
        adjusted.steps.map((step) => step.temperature).toList(),
        equals(shaped.steps.map((step) => step.temperature - 2).toList()),
      );
    });
  });

  group('CurveSmoothing time validation', () {
    test('accepts finite times from 0 to 5 seconds on the 0.02 grid', () {
      final builders = _timeFieldBuilders();
      final validTimes = [0.0, 0.02, 0.06, 0.14, 0.3, 1.02, 4.98, 5.0];

      for (final entry in builders.entries) {
        for (final value in validTimes) {
          expect(
            entry.value(value),
            isA<CurveSmoothing>(),
            reason: '${entry.key} accepts $value seconds',
          );
        }
      }
    });

    test('rejects negative times in each time field', () {
      for (final entry in _timeFieldBuilders().entries) {
        expect(
          () => entry.value(-0.02),
          throwsArgumentError,
          reason: '${entry.key} rejects negative time',
        );
      }
    });

    test('rejects times above 5 seconds in each time field', () {
      for (final entry in _timeFieldBuilders().entries) {
        expect(
          () => entry.value(5.02),
          throwsArgumentError,
          reason: '${entry.key} rejects times above 5 seconds',
        );
      }
    });

    test('rejects off-grid times in each time field', () {
      final offGrid = [0.01, 0.03, 0.019, 0.021, 0.05, 4.999];

      for (final entry in _timeFieldBuilders().entries) {
        for (final value in offGrid) {
          expect(
            () => entry.value(value),
            throwsArgumentError,
            reason: '${entry.key} rejects off-grid time $value',
          );
        }
      }
    });

    test('rejects non-finite times in each time field', () {
      final nonFinite = [double.nan, double.infinity, double.negativeInfinity];

      for (final entry in _timeFieldBuilders().entries) {
        for (final value in nonFinite) {
          expect(
            () => entry.value(value),
            throwsArgumentError,
            reason: '${entry.key} rejects non-finite time $value',
          );
        }
      }
    });

    test('canonicalizes valid decimal boundaries to the 0.02 grid', () {
      final smoothing = CurveSmoothing(
        fastFlowTimeConstant: 0.1 + 0.2,
        fastPressureTimeConstant: 0.1 * 6,
        extraFastPressureFilter: 0.06,
        smoothPressureRamp: 4.98,
        smoothFlowRamp: 5.0,
      );

      expect(
        smoothing,
        equals(
          CurveSmoothing(
            fastFlowTimeConstant: 0.3,
            fastPressureTimeConstant: 0.6,
            extraFastPressureFilter: 0.06,
            smoothPressureRamp: 4.98,
            smoothFlowRamp: 5.0,
          ),
        ),
      );
      expect(smoothing.fastFlowTimeConstant, 0.3);
      expect(smoothing.fastPressureTimeConstant, 0.6);
    });

    test('canonicalizes arithmetic at time bounds without rejecting', () {
      final lowerExpression = 0.3 - (0.1 + 0.2);
      final upperExpression = 0.08 + 4.48 + 0.44;
      final lower = CurveSmoothing(
        fastFlowTimeConstant: lowerExpression,
        fastPressureTimeConstant: lowerExpression,
        extraFastPressureFilter: lowerExpression,
        smoothPressureRamp: lowerExpression,
        smoothFlowRamp: lowerExpression,
      );
      final upper = CurveSmoothing(
        fastFlowTimeConstant: upperExpression,
        fastPressureTimeConstant: upperExpression,
        extraFastPressureFilter: upperExpression,
        smoothPressureRamp: upperExpression,
        smoothFlowRamp: upperExpression,
      );

      expect(lower, equals(CurveSmoothing()));
      expect(lower.fastFlowTimeConstant, 0.0);
      expect(lower.smoothFlowRamp, 0.0);
      expect(
        upper,
        equals(
          CurveSmoothing(
            fastFlowTimeConstant: 5.0,
            fastPressureTimeConstant: 5.0,
            extraFastPressureFilter: 5.0,
            smoothPressureRamp: 5.0,
            smoothFlowRamp: 5.0,
          ),
        ),
      );
      expect(upper.fastFlowTimeConstant, 5.0);
      expect(upper.smoothFlowRamp, 5.0);
    });

    test('rejects near time bounds outside tolerance or off grid', () {
      for (final entry in _timeFieldBuilders().entries) {
        for (final value in [-0.000001, 0.001, 4.999, 5.000001]) {
          expect(
            () => entry.value(value),
            throwsArgumentError,
            reason: '${entry.key} rejects near invalid time $value',
          );
        }
      }
    });

    test('rejects huge finite times without overflow', () {
      for (final entry in _timeFieldBuilders().entries) {
        for (final value in [
          1e300,
          -1e300,
          double.maxFinite,
          -double.maxFinite,
        ]) {
          expect(
            () => entry.value(value),
            throwsArgumentError,
            reason: '${entry.key} rejects huge finite time $value',
          );
        }
      }
    });
  });

  group('CurvePoint validation', () {
    test(
      'accepts pressure from 0.5 to 13.5 bar and flow from 0 to 20 mL/s',
      () {
        final points = [
          CurvePoint(pressure: 0.5, flow: 20.0),
          CurvePoint(pressure: 0.7, flow: 0.0),
          CurvePoint(pressure: 13.5, flow: 9.9),
          CurvePoint(pressure: 9.0, flow: 20.0),
        ];

        expect(
          points.map((point) => point.pressure).toList(),
          equals([0.5, 0.7, 13.5, 9.0]),
        );
        expect(
          points.map((point) => point.flow).toList(),
          equals([20.0, 0.0, 9.9, 20.0]),
        );
      },
    );

    test('rejects pressure outside 0.5 to 13.5 bar', () {
      for (final value in [-0.1, 0.0, 0.4, 13.6, 20.0]) {
        expect(
          () => CurvePoint(pressure: value, flow: 10.0),
          throwsArgumentError,
          reason: 'pressure $value is out of range',
        );
      }
    });

    test('rejects flow outside 0 to 20 mL/s', () {
      for (final value in [-0.1, 20.1, 25.0]) {
        expect(
          () => CurvePoint(pressure: 9.0, flow: value),
          throwsArgumentError,
          reason: 'flow $value is out of range',
        );
      }
    });

    test(
      'rejects pressure off the 0.1 bar grid with adjacent valid controls',
      () {
        for (final value in [0.55, 0.51, 9.05, 13.45]) {
          expect(
            () => CurvePoint(pressure: value, flow: 10.0),
            throwsArgumentError,
            reason: 'pressure $value is off grid',
          );
        }
        for (final value in [0.5, 0.6, 9.0, 9.1, 13.4, 13.5]) {
          expect(CurvePoint(pressure: value, flow: 10.0).pressure, value);
        }
      },
    );

    test('rejects flow off the 0.1 mL/s grid with adjacent valid controls', () {
      for (final value in [0.05, 9.95, 19.99]) {
        expect(
          () => CurvePoint(pressure: 9.0, flow: value),
          throwsArgumentError,
          reason: 'flow $value is off grid',
        );
      }
      for (final value in [0.0, 0.1, 9.9, 10.0, 19.9, 20.0]) {
        expect(CurvePoint(pressure: 9.0, flow: value).flow, value);
      }
    });

    test('rejects non-finite pressure and flow', () {
      for (final value in [
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        expect(
          () => CurvePoint(pressure: value, flow: 10.0),
          throwsArgumentError,
        );
        expect(
          () => CurvePoint(pressure: 9.0, flow: value),
          throwsArgumentError,
        );
      }
    });

    test('canonicalizes valid decimal boundaries to the 0.1 grid', () {
      final point = CurvePoint(pressure: 0.1 * 6, flow: 0.1 * 3);

      expect(point, equals(CurvePoint(pressure: 0.6, flow: 0.3)));
      expect(point.pressure, 0.6);
      expect(point.flow, 0.3);
    });

    test('accepts lower-bound arithmetic and rejects near invalid values', () {
      final point = CurvePoint(pressure: 0.7 - 0.2, flow: 10.0);

      expect(point.pressure, 0.5);
      expect(point, equals(CurvePoint(pressure: 0.5, flow: 10.0)));
      expect(
        () => CurvePoint(pressure: 0.499, flow: 10.0),
        throwsArgumentError,
      );
      expect(
        () => CurvePoint(pressure: 0.5001, flow: 10.0),
        throwsArgumentError,
      );

      final lowerFlow = CurvePoint(pressure: 9.0, flow: 0.3 - (0.1 + 0.2));

      expect(lowerFlow.flow, 0.0);
      expect(lowerFlow, equals(CurvePoint(pressure: 9.0, flow: 0.0)));
      expect(
        () => CurvePoint(pressure: 9.0, flow: -0.0001),
        throwsArgumentError,
      );
      expect(() => CurvePoint(pressure: 9.0, flow: 0.001), throwsArgumentError);
    });

    test('accepts upper-bound arithmetic and rejects near invalid values', () {
      final point = CurvePoint(
        pressure: 0.3 + 8.3 + 4.9,
        flow: 0.1 + 16.1 + 3.8,
      );

      expect(point.pressure, 13.5);
      expect(point.flow, 20.0);
      expect(point, equals(CurvePoint(pressure: 13.5, flow: 20.0)));
      expect(
        () => CurvePoint(pressure: 13.5001, flow: 10.0),
        throwsArgumentError,
      );
      expect(
        () => CurvePoint(pressure: 13.49, flow: 10.0),
        throwsArgumentError,
      );
      expect(
        () => CurvePoint(pressure: 9.0, flow: 20.0001),
        throwsArgumentError,
      );
      expect(() => CurvePoint(pressure: 9.0, flow: 19.99), throwsArgumentError);
    });

    test('rejects huge finite pressure and flow without overflow', () {
      for (final value in [
        1e300,
        -1e300,
        double.maxFinite,
        -double.maxFinite,
      ]) {
        expect(
          () => CurvePoint(pressure: value, flow: 10.0),
          throwsArgumentError,
          reason: 'pressure $value must be rejected',
        );
        expect(
          () => CurvePoint(pressure: 9.0, flow: value),
          throwsArgumentError,
          reason: 'flow $value must be rejected',
        );
      }
    });
  });

  group('PumpCurve validation', () {
    test('accepts zero and eight explicit points', () {
      expect(PumpCurve(const []).points, isEmpty);

      final eightPoints = [
        for (var i = 0; i < 8; i++)
          CurvePoint(pressure: 0.5 + i * 0.5, flow: 20.0 - i),
      ];

      expect(PumpCurve(eightPoints).points, hasLength(8));
    });

    test('rejects more than eight explicit points', () {
      final ninePoints = [
        for (var i = 0; i < 9; i++)
          CurvePoint(pressure: 0.5 + i * 0.5, flow: 20.0 - i),
      ];

      expect(() => PumpCurve(ninePoints), throwsArgumentError);
    });

    test('rejects oversized iterables after consuming max + 1 points', () {
      var consumed = 0;
      Iterable<CurvePoint> points() sync* {
        for (var index = 0; index < 20; index++) {
          consumed++;
          if (consumed > 9) {
            throw StateError('PumpCurve consumed more than nine points');
          }
          yield CurvePoint(
            pressure: 0.5 + (index % 8) * 0.5,
            flow: 20.0 - index,
          );
        }
      }

      expect(() => PumpCurve(points()), throwsArgumentError);
      expect(consumed, 9);
    });

    test(
      'keeps only explicit points and rejects the implicit (0, 20) point',
      () {
        final curve = PumpCurve([CurvePoint(pressure: 0.5, flow: 20.0)]);

        expect(curve.points, hasLength(1));
        expect(curve.points.single.pressure, 0.5);
        expect(curve.points.single.flow, 20.0);
        expect(
          () => CurvePoint(pressure: 0.0, flow: 20.0),
          throwsArgumentError,
        );
      },
    );

    test('accepts minimum 0.5 bar pressure rise and non-increasing flow', () {
      final curve = PumpCurve([
        CurvePoint(pressure: 0.9, flow: 20.0),
        CurvePoint(pressure: 1.4, flow: 20.0),
        CurvePoint(pressure: 7.2, flow: 10.1),
        CurvePoint(pressure: 7.7, flow: 10.0),
        CurvePoint(pressure: 13.5, flow: 0.0),
      ]);

      expect(curve.points, hasLength(5));
    });

    test('rejects pressure gaps below 0.5 bar', () {
      expect(
        () => PumpCurve([
          CurvePoint(pressure: 9.0, flow: 10.0),
          CurvePoint(pressure: 9.4, flow: 9.0),
        ]),
        throwsArgumentError,
      );
      expect(
        () => PumpCurve([
          CurvePoint(pressure: 9.0, flow: 10.0),
          CurvePoint(pressure: 9.0, flow: 9.0),
        ]),
        throwsArgumentError,
      );
    });

    test('rejects decreasing pressure', () {
      expect(
        () => PumpCurve([
          CurvePoint(pressure: 9.5, flow: 10.0),
          CurvePoint(pressure: 9.0, flow: 9.0),
        ]),
        throwsArgumentError,
      );
    });

    test('rejects increasing flow with adjacent non-increasing control', () {
      expect(
        () => PumpCurve([
          CurvePoint(pressure: 9.0, flow: 2.0),
          CurvePoint(pressure: 9.5, flow: 2.1),
        ]),
        throwsArgumentError,
      );
      expect(
        PumpCurve([
          CurvePoint(pressure: 9.0, flow: 2.0),
          CurvePoint(pressure: 9.5, flow: 1.9),
        ]).points,
        hasLength(2),
      );
    });
  });

  group('Profile JSON and hash isolation', () {
    test('toJson omits curveShaper even for an in-memory shaped profile', () {
      final unshaped = _sampleProfile();
      final shaped = unshaped.copyWith(curveShaper: _sampleShaper());

      expect(shaped.toJson(), equals(unshaped.toJson()));
      expect(shaped.toJson().containsKey('curveShaper'), isFalse);
      expect(shaped.toJson().containsKey('curve_shaper'), isFalse);
      expect(
        jsonEncode(shaped.toJson()),
        equals(jsonEncode(unshaped.toJson())),
      );
    });

    test(
      'fromJson and fromRecordedJson stay unchanged by curve shaper keys',
      () {
        final json = _sampleProfile().toJson();
        final parsed = Profile.fromJson(
          jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
        );

        expect(parsed.curveShaper, isNull);
        expect(parsed.toJson(), equals(json));

        final withUnknownKeys = Profile.fromJson({
          ...json,
          'curveShaper': {'pumpCurve': [], 'smoothing': {}},
          'curve_shaper': {'pumpCurve': [], 'smoothing': {}},
        });

        expect(withUnknownKeys.curveShaper, isNull);
        expect(withUnknownKeys.toJson(), equals(json));

        final recorded = Profile.fromRecordedJson({
          'title': 'Unknown profile',
          'steps': <Map<String, dynamic>>[],
          'curveShaper': {'pumpCurve': []},
          'curve_shaper': {'pumpCurve': []},
        });

        expect(recorded.curveShaper, isNull);
        expect(recorded.toJson().containsKey('curveShaper'), isFalse);
        expect(recorded.toJson().containsKey('curve_shaper'), isFalse);
      },
    );

    test('ProfileHash identity is unchanged by an in-memory curveShaper', () {
      final unshaped = _sampleProfile();
      final shaped = unshaped.copyWith(curveShaper: _sampleShaper());

      expect(
        ProfileHash.calculateProfileHash(shaped),
        equals(ProfileHash.calculateProfileHash(unshaped)),
      );
      expect(
        ProfileHash.calculateMetadataHash(shaped),
        equals(ProfileHash.calculateMetadataHash(unshaped)),
      );

      final shapedHashes = ProfileHash.calculateAll(shaped);
      final unshapedHashes = ProfileHash.calculateAll(unshaped);

      expect(shapedHashes.profileHash, equals(unshapedHashes.profileHash));
      expect(shapedHashes.metadataHash, equals(unshapedHashes.metadataHash));
      expect(shapedHashes.compoundHash, equals(unshapedHashes.compoundHash));
    });
  });
}
