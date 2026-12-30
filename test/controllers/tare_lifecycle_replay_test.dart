import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/shot_sequencer.dart';

import '../helpers/tare_replay.dart';

const _fixture = 'test/fixtures/tare_lifecycle/short_preheat_lunar.json';
const _cup = 170.7;
const _pourGramsPerSecond = 2.0;

final _runPending = Platform.environment['TARE_LIFECYCLE_PENDING'] == '1';
final _privateCaptures = Platform.environment['TARE_REPLAY_DIR'];

Object _pending(int stage) =>
    _runPending ? false : 'Pending #1260 stage $stage';

double Function(int) _pour({
  double vessel = 0,
  required int flowMs,
  double Function(int atMs)? disturbance,
}) =>
    (atMs) =>
        vessel +
        (disturbance?.call(atMs) ?? 0) +
        (atMs <= flowMs ? 0 : (atMs - flowMs) / 1000 * _pourGramsPerSecond);

int _timeAt(double grams, {required int flowMs}) =>
    flowMs + (grams / _pourGramsPerSecond * 1000).round();

void main() {
  group('current behavior on recorded shots', () {
    test('the short preheat loses stop-at-weight and overruns the target', () {
      final capture = TareCapture.load(_fixture);
      final scale = RecordingScale();

      final outcome = replayCapture(capture, scale);

      expect(outcome.stopAtWeightLost, isTrue);
      expect(outcome.timeOf(ShotDecisionReason.targetWeight), isNull);
      expect(outcome.timeOf(ShotDecisionReason.machineEnded), isNotNull);
      expect(outcome.finalYield, isNull);
      expect(capture.scale.any((sample) => sample.$2 >= 295), isTrue);
    });

    test('the short preheat re-tare is requested just before flow', () {
      final capture = TareCapture.load(_fixture);
      final scale = RecordingScale();

      replayCapture(capture, scale);

      expect(scale.requestTimesMs, hasLength(2));
      final leadMs = capture.flowStartMs - scale.requestTimesMs.last;
      expect(leadMs, inInclusiveRange(0, 100));
    });

    final directory = _privateCaptures;
    final files = directory == null
        ? const <File>[]
        : (Directory(directory).listSync().whereType<File>().toList()
            ..sort((a, b) => a.path.compareTo(b.path)));
    for (final file in files) {
      final capture = TareCapture.load(file.path);
      test('${capture.label} reproduces its recorded outcome', () {
        final outcome = replayCapture(capture, RecordingScale());

        expect(outcome.stopAtWeightLost, !capture.zeroConfirmedAtFlow);
        final recorded = capture.targetWeightStopMs;
        final replayed = outcome.timeOf(ShotDecisionReason.targetWeight);
        if (recorded == null) {
          expect(replayed, isNull);
        } else {
          expect(replayed, closeTo(recorded, 300));
        }
      });
    }
  });

  group('safeguards every stage must keep', () {
    test('a prompt tare stops at the target yield', () {
      const flowMs = 5000;
      final scale = LoadCellScale(
        load: _pour(vessel: _cup, flowMs: flowMs),
      );

      final outcome = replayLoad(
        scale,
        preheatMs: flowMs,
        pourMs: 30000,
        targetYield: 38,
      );

      expect(
        outcome.timeOf(ShotDecisionReason.targetWeight),
        closeTo(_timeAt(38, flowMs: flowMs), 300),
      );
    });

    for (final strict in [true, false]) {
      test('a cup placed at flow start never becomes the baseline '
          '(strict: $strict)', () {
        const flowMs = 5000;
        final pour = _pour(flowMs: flowMs);
        final scale = LoadCellScale(
          load: (atMs) => pour(atMs) + (atMs >= flowMs - 50 ? _cup : 0),
        );

        final outcome = replayLoad(
          scale,
          preheatMs: flowMs,
          pourMs: 30000,
          targetYield: 38,
          strict: strict,
        );

        expect(outcome.timeOf(ShotDecisionReason.targetWeight), isNull);
        expect(
          outcome.timeOf(ShotDecisionReason.tareUnconfirmed),
          strict ? isNotNull : isNull,
        );
      });
    }
  });

  test('lifting the cup during the pour does not move the zero', () {
    const flowMs = 5000;
    final pour = _pour(vessel: _cup, flowMs: flowMs);
    final scale = LoadCellScale(
      load: (atMs) => atMs >= 15000 && atMs < 16000 ? 0 : pour(atMs),
    );

    final outcome = replayLoad(
      scale,
      preheatMs: flowMs,
      pourMs: 30000,
      targetYield: 38,
    );

    expect(
      outcome.timeOf(ShotDecisionReason.targetWeight),
      closeTo(_timeAt(38, flowMs: flowMs), 300),
    );
  });

  group('required behavior', () {
    test('no tare write crosses the flow boundary', () {
      const flowMs = 1080;
      final scale = LoadCellScale(
        load: _pour(
          flowMs: flowMs,
          disturbance: (atMs) => atMs >= 600 ? -1.5 : 0,
        ),
        initialZero: 3,
        writesPerTare: 3,
      );

      replayLoad(scale, preheatMs: flowMs, pourMs: 5000, targetYield: 38);

      expect(scale.writeTimesMs, isNotEmpty);
      expect(scale.writeTimesMs, everyElement(lessThan(flowMs)));
    }, skip: _pending(1));

    for (final residual in [0.0, 0.3]) {
      test('a stable scale reading ${residual}g is not tared', () {
        const flowMs = 5000;
        final scale = LoadCellScale(
          load: _pour(vessel: residual, flowMs: flowMs),
        );

        final outcome = replayLoad(
          scale,
          preheatMs: flowMs,
          pourMs: 30000,
          targetYield: 38,
        );

        expect(scale.tareCallCount, 0);
        expect(
          outcome.timeOf(ShotDecisionReason.targetWeight),
          closeTo(_timeAt(38, flowMs: flowMs), 150),
        );
      }, skip: _pending(2));
    }

    test('a 100 ms bump during preheat does not send another tare', () {
      const flowMs = 5000;
      final scale = LoadCellScale(
        load: _pour(
          vessel: _cup,
          flowMs: flowMs,
          disturbance: (atMs) => atMs >= 3000 && atMs < 3100 ? -1.2 : 0,
        ),
      );

      final outcome = replayLoad(
        scale,
        preheatMs: flowMs,
        pourMs: 30000,
        targetYield: 38,
      );

      expect(scale.tareCallCount, 1);
      expect(outcome.stopAtWeightLost, isFalse);
    }, skip: _pending(2));

    for (final strict in [true, false]) {
      test('dropped tares use the stable cup weight as the shot baseline '
          '(strict: $strict)', () {
        const flowMs = 5000;
        final scale = LoadCellScale(
          load: _pour(vessel: _cup, flowMs: flowMs),
          droppedTares: {1, 2, 3, 4, 5, 6},
        );

        final outcome = replayLoad(
          scale,
          preheatMs: flowMs,
          pourMs: 30000,
          targetYield: 38,
          strict: strict,
        );

        expect(outcome.timeOf(ShotDecisionReason.tareUnconfirmed), isNull);
        expect(
          outcome.timeOf(ShotDecisionReason.targetWeight),
          closeTo(_timeAt(38, flowMs: flowMs), 300),
        );
        expect(outcome.finalYield, closeTo(38, 1));
      }, skip: _pending(2));
    }

    for (final readings in [
      [-0.6, -1.1, -2.3, 0.0],
      [0.0, -2.4, 0.0],
    ]) {
      test('a preinfusion wobble through $readings keeps stop-at-weight', () {
        const flowMs = 1000;
        const firstDropMs = 3000;
        final scale = LoadCellScale(
          initialZero: _cup,
          load: _pour(
            vessel: _cup,
            flowMs: firstDropMs,
            disturbance: (atMs) {
              final step = (atMs - 1100) ~/ 100;
              return atMs >= 1100 && step < readings.length
                  ? readings[step]
                  : 0;
            },
          ),
        );

        final outcome = replayLoad(
          scale,
          preheatMs: flowMs,
          pourMs: 30000,
          targetYield: 38,
        );

        expect(outcome.stopAtWeightLost, isFalse);
        expect(
          outcome.timeOf(ShotDecisionReason.targetWeight),
          closeTo(_timeAt(38, flowMs: firstDropMs), 300),
        );
      }, skip: _pending(3));
    }

    test('a late tare that zeroes delivered coffee keeps the full yield', () {
      const flowMs = 1000;
      final scale = LoadCellScale(
        load: _pour(vessel: _cup, flowMs: flowMs),
        tareLatency: const Duration(milliseconds: 2500),
        droppedTares: {2, 3, 4, 5, 6},
      );

      final outcome = replayLoad(
        scale,
        preheatMs: flowMs,
        pourMs: 30000,
        targetYield: 38,
      );

      expect(
        outcome.timeOf(ShotDecisionReason.targetWeight),
        closeTo(_timeAt(38, flowMs: flowMs), 300),
      );
      expect(outcome.finalYield, closeTo(38, 1));
    }, skip: _pending(3));
  });
}
