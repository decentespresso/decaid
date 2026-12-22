import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/tablet_ui/charts/curve_samples.dart';
import 'package:reaprime/src/tablet_ui/live/live_telemetry.dart';
import 'package:reaprime/src/tablet_ui/machine_readiness.dart';

import '../helpers/dial_harness.dart';
import '../helpers/test_de1.dart';

final DateTime _start = DateTime(2026, 12, 21, 7);

MachineSnapshot _snapshot(MachineSubstate substate, {double pressure = 9}) =>
    TestDe1().snapshotSubject.value.copyWith(
      state: MachineStateSnapshot(
        state: MachineState.espresso,
        substate: substate,
      ),
      pressure: pressure,
      flow: 2,
      targetPressure: 9,
      targetFlow: 0,
    );

WeightSnapshot _weight(double grams) =>
    WeightSnapshot(timestamp: _start, weight: grams, weightFlow: 1.9);

const _espresso = LiveTargets(seconds: 30, weight: 36, temperature: 93);

void main() {
  void run(void Function(FakeAsync async, LiveTelemetry telemetry) body) {
    fakeAsync((async) {
      final telemetry = LiveTelemetry(clock: () => _start.add(async.elapsed));
      body(async, telemetry);
      telemetry.dispose();
    });
  }

  test('time starts at first flow, not while heating', () {
    run((async, telemetry) {
      telemetry.begin(LiveMode.espresso, _espresso, weight: 210);
      telemetry.addMachine(_snapshot(MachineSubstate.preparingForShot));
      async.elapse(const Duration(seconds: 5));
      expect(telemetry.samples.isEmpty, isTrue);
      expect(telemetry.readout.value.elapsed, '0.0 s');
      expect(telemetry.readout.value.value, '0.0 g');
      expect(telemetry.progress.value, 0);

      telemetry.addWeight(_weight(0));
      telemetry.addMachine(_snapshot(MachineSubstate.preinfusion));
      async.elapse(const Duration(seconds: 2));
      telemetry.addWeight(_weight(18));
      telemetry.addMachine(_snapshot(MachineSubstate.pouring));
      expect(telemetry.samples.seconds[0], 0);
      expect(telemetry.samples.seconds[1], 2);
      expect(telemetry.progress.value, 0.5);
      telemetry.end();
      expect(telemetry.elapsed, const Duration(seconds: 2));
      expect(telemetry.readout.value.value, '18.0 g');
    });
  });

  test('numbers publish at no more than 5 Hz', () {
    run((async, telemetry) {
      telemetry.begin(LiveMode.espresso, _espresso, weight: 0);
      var published = 0;
      telemetry.readout.addListener(() => published++);
      for (var i = 0; i < 100; i++) {
        telemetry.addMachine(
          _snapshot(MachineSubstate.pouring, pressure: i / 10),
        );
        telemetry.addWeight(_weight(i / 3));
        async.elapse(const Duration(milliseconds: 20));
      }
      expect(published, inInclusiveRange(8, 10));
    });
  });

  test('nothing ticks or records after the operation ends', () {
    run((async, telemetry) {
      telemetry.begin(LiveMode.flush, const LiveTargets(seconds: 10));
      telemetry.addMachine(_snapshot(MachineSubstate.pouring));
      telemetry.end();
      expect(async.pendingTimers, isEmpty);
      final recorded = telemetry.samples.length;
      telemetry.addMachine(_snapshot(MachineSubstate.pouring));
      expect(telemetry.samples.length, recorded);
    });
  });

  test('losing the scale leaves a gap and falls back to time', () {
    run((async, telemetry) {
      telemetry.begin(LiveMode.espresso, _espresso, weight: 0);
      telemetry.addMachine(_snapshot(MachineSubstate.pouring));
      telemetry.clearWeight();
      async.elapse(const Duration(seconds: 15));
      telemetry.addMachine(_snapshot(MachineSubstate.pouring));
      expect(telemetry.samples.weight[0], 0);
      expect(telemetry.samples.weight[1], isNaN);
      expect(telemetry.readout.value.value, '50%');
      expect(telemetry.readout.value.weightFlow, '-');
    });
  });

  test('steam counts down and an extension moves the end', () {
    run((async, telemetry) {
      telemetry.begin(LiveMode.steam, const LiveTargets(seconds: 50));
      async.elapse(const Duration(seconds: 20));
      expect(telemetry.readout.value.value, '30 s left');
      telemetry.extendTo(60);
      async.elapse(liveReadoutInterval);
      expect(telemetry.readout.value.value, '40 s left');
    });
  });

  group('curve samples', () {
    void addAt(CurveSamples samples, double seconds, {double? weight}) =>
        samples.add(
          seconds: seconds,
          pressure: 9,
          flow: 2,
          temperature: 93,
          weight: weight,
        );

    test('a full buffer halves its rate and keeps the whole time range', () {
      final samples = CurveSamples(capacity: 100);
      final buffer = samples.pressure;
      for (var i = 0; i < 1000; i++) {
        addAt(samples, i / 10);
      }
      expect(samples.length, inInclusiveRange(50, 100));
      expect(identical(samples.pressure, buffer), isTrue);
      expect(samples.seconds[0], 0);
      expect(samples.seconds[samples.length - 1], greaterThan(96));
      for (var i = 1; i < samples.length; i++) {
        expect(samples.seconds[i], greaterThan(samples.seconds[i - 1]));
      }
      samples.dispose();
    });

    test('a target of zero is a gap', () {
      final samples = CurveSamples(capacity: 4);
      addAt(samples, 0);
      expect(samples.targetPressure[0], isNaN);
      expect(samples.targetFlow[0], isNaN);
      samples.dispose();
    });

    test('the time axis grows in steps', () {
      expect(
        [
          for (final t in <double>[0, 30, 31, 46, 61, 91, 121, 181])
            timeSpanFor(t),
        ],
        [30, 30, 45, 60, 90, 120, 180, 240],
      );
    });

    test('axes follow targets and widen for readings outside them', () {
      final samples = CurveSamples(capacity: 10)
        ..reset(weightTarget: 36, temperatureTarget: 93);
      expect(samples.axes.value.weightMax, closeTo(41.4, 0.001));
      expect(samples.axes.value.temperatureMin, 87);
      expect(samples.axes.value.temperatureMax, 99);
      var changes = 0;
      samples.axes.addListener(() => changes++);
      addAt(samples, 1, weight: 20);
      expect(changes, 0);
      addAt(samples, 2, weight: 47);
      expect(samples.axes.value.weightMax, 50);
      samples.retarget(weightTarget: 50, temperatureTarget: 93);
      expect(samples.axes.value.weightMax, closeTo(57.5, 0.001));
      samples.dispose();
    });

    test('stored shots line up at first flow', () {
      final measurements = sampleShot(count: 60, heatingSamples: 20);
      final samples = CurveSamples.fromMeasurements(measurements);
      expect(samples.length, 40);
      expect(samples.seconds[0], 0);
      expect(
        extractionDuration(measurements),
        const Duration(milliseconds: 250 * 39),
      );
      expect(CurveSamples.fromMeasurements(const []).isEmpty, isTrue);
      expect(extractionDuration(const []), isNull);
      samples.dispose();
    });
  });
}
