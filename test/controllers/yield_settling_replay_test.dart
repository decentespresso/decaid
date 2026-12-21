import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/controllers/shot_sequencer.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/services/storage/storage_service.dart';
import 'package:rxdart/rxdart.dart';

import '../helpers/test_de1.dart';
import '../helpers/test_scale.dart';

const String _replayFault = String.fromEnvironment(
  'YIELD_SETTLING_REPLAY_FAULT',
  defaultValue: 'control',
);
const String _counterexampleMarker = 'YIELD_SETTLING_REPLAY_COUNTEREXAMPLE';
const String _fastCadenceFault = 'fast_machine_cadence';
const int _stopAtMs = 2000;
const int _horizonMs = 8000;
const double _targetYield = 50.0;
const double _finalWeight = 50.2;
const double _lowFlow = 0.15;
const double _resetFlow = 0.45;
const double _stopFlow = 0.8;
const Duration _backstop = Duration(seconds: 4);

final DateTime _baseTimestamp = DateTime(2026, 1, 15, 8, 0);

class _NullStorageService implements StorageService {
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<dynamic>.value(null);
}

class _ReplayDe1Controller extends De1Controller {
  final TestDe1 machine;

  _ReplayDe1Controller(this.machine) : super(controller: DeviceController([]));

  @override
  De1Interface connectedDe1() => machine;

  @override
  Future<void> requestMachineState(MachineState state) =>
      machine.requestState(state);
}

class _ReplayScaleController extends ScaleController {
  final TestScale testScale;
  final BehaviorSubject<ConnectionState> _connectionState;
  final BehaviorSubject<WeightSnapshot> _weight = BehaviorSubject();
  final List<int> emittedTimestampMs = [];
  WeightSnapshot? _currentWeight;

  _ReplayScaleController(this.testScale)
    : _connectionState = BehaviorSubject.seeded(ConnectionState.connected);

  @override
  Stream<ConnectionState> get connectionState => _connectionState.stream;

  @override
  ConnectionState get currentConnectionState => _connectionState.value;

  @override
  Stream<WeightSnapshot> get weightSnapshot => _weight.stream;

  @override
  WeightSnapshot? get currentWeightSnapshot => _currentWeight;

  @override
  Scale connectedScale() => testScale;

  void emitWeight(DateTime timestamp, double weight, double controlFlow) {
    emittedTimestampMs.add(timestamp.difference(_baseTimestamp).inMilliseconds);
    final snapshot = WeightSnapshot(
      timestamp: timestamp,
      weight: weight,
      weightFlow: controlFlow,
      controlWeightFlow: controlFlow,
      connectionGeneration: connectionGeneration,
    );
    _currentWeight = snapshot;
    _weight.add(snapshot);
  }

  @override
  void dispose() {
    _connectionState.close();
    _weight.close();
    super.dispose();
  }
}

class _ScaleSample {
  final int atMs;
  final double weight;
  final double controlFlow;

  const _ScaleSample(this.atMs, this.weight, this.controlFlow);
}

class _MachineFrame {
  final int atMs;
  final MachineState state;
  final MachineSubstate substate;

  const _MachineFrame(
    this.atMs,
    this.substate, {
    this.state = MachineState.espresso,
  });
}

class _ReplayFixture {
  final String label;
  final int stopAtMs;
  final int horizonMs;
  final double targetYield;
  final List<_ScaleSample> scale;
  final List<_MachineFrame> frames;
  final Map<int, int> delayedScaleDeliveryMs;

  const _ReplayFixture({
    required this.label,
    required this.stopAtMs,
    required this.horizonMs,
    required this.targetYield,
    required this.scale,
    required this.frames,
    this.delayedScaleDeliveryMs = const {},
  });

  int? firstFrameAfterStopMs() {
    int? earliest;
    for (final frame in frames) {
      if (frame.atMs > stopAtMs &&
          (earliest == null || frame.atMs < earliest)) {
        earliest = frame.atMs;
      }
    }
    return earliest;
  }
}

class _TimedDecision {
  final int atMs;
  final ShotDecision decision;

  const _TimedDecision(this.atMs, this.decision);
}

class _TimedState {
  final int atMs;
  final ShotState state;

  const _TimedState(this.atMs, this.state);
}

class _DeliveredScale {
  final int deliveryMs;
  final int sourceMs;
  final double controlFlow;

  const _DeliveredScale(this.deliveryMs, this.sourceMs, this.controlFlow);
}

class _ObservedScale {
  final int atMs;
  final int sourceMs;
  final double controlFlow;

  const _ObservedScale(this.atMs, this.sourceMs, this.controlFlow);
}

class _ReplayOutcome {
  final List<_TimedDecision> decisions;
  final List<_TimedState> states;
  final List<MachineState> commands;
  final double? finalYield;
  final ShotDecisionReason? finalStopReason;
  final ShotState endState;
  final List<_DeliveredScale> scaleDeliveries;
  final List<int> frameDeliveryMs;
  final List<_ObservedScale> observedScales;
  final List<int> emittedTimestampMs;
  final double lastScaleWeight;

  const _ReplayOutcome({
    required this.decisions,
    required this.states,
    required this.commands,
    required this.finalYield,
    required this.finalStopReason,
    required this.endState,
    required this.scaleDeliveries,
    required this.frameDeliveryMs,
    required this.observedScales,
    required this.emittedTimestampMs,
    required this.lastScaleWeight,
  });

  List<String> get decisionSummary => [
    for (final timed in decisions)
      '${timed.decision.kind.name}/${timed.decision.reason.name}',
  ];

  Iterable<_TimedDecision> get finalizeDecisions => decisions.where(
    (timed) => timed.decision.kind == ShotDecisionKind.finalize,
  );

  _TimedDecision? get stopDecision {
    for (final timed in decisions) {
      if (timed.decision.kind == ShotDecisionKind.stop) return timed;
    }
    return null;
  }

  int? get stopAtMs => stopDecision?.atMs;

  int? get finishedAtMs {
    for (final timed in states) {
      if (timed.state == ShotState.finished) return timed.atMs;
    }
    return null;
  }

  int? get lockDelayMs {
    final stop = stopAtMs;
    final finish = finishedAtMs;
    if (stop == null || finish == null) return null;
    return finish - stop;
  }

  int scaleDeliveriesBetween(int fromExclusiveMs, int toInclusiveMs) =>
      scaleDeliveries
          .where(
            (delivered) =>
                delivered.deliveryMs > fromExclusiveMs &&
                delivered.deliveryMs <= toInclusiveMs,
          )
          .length;

  int frameDeliveriesBetween(int fromExclusiveMs, int toInclusiveMs) =>
      frameDeliveryMs
          .where((at) => at > fromExclusiveMs && at <= toInclusiveMs)
          .length;
}

class _TimelineEntry {
  final int atMs;
  final int order;
  final _ScaleSample? sample;
  final _MachineFrame? frame;

  const _TimelineEntry.sample(this.atMs, this.sample) : order = 0, frame = null;

  const _TimelineEntry.frame(this.atMs, this.frame) : order = 1, sample = null;

  int get sourceAtMs => sample?.atMs ?? frame!.atMs;
}

Profile _replayProfile(double targetYield) {
  return Profile(
    version: '2',
    title: 'Replay Profile',
    notes: '',
    author: 'test',
    beverageType: BeverageType.espresso,
    targetVolumeCountStart: 0,
    tankTemperature: 0,
    targetWeight: targetYield,
    steps: [
      ProfileStepPressure(
        name: 'pour',
        transition: TransitionType.fast,
        volume: 0,
        seconds: 30,
        temperature: 93,
        sensor: TemperatureSensor.coffee,
        pressure: 9,
      ),
    ],
  );
}

_ReplayOutcome _runReplay(_ReplayFixture fixture) {
  return fakeAsync((async) {
    final machine = TestDe1();
    final testScale = TestScale();
    final de1 = _ReplayDe1Controller(machine);
    final scaleController = _ReplayScaleController(testScale);
    final persistence = PersistenceController(
      storageService: _NullStorageService(),
    );
    final sequencer = ShotSequencer(
      scaleController: scaleController,
      de1controller: de1,
      persistenceController: persistence,
      targetProfile: _replayProfile(fixture.targetYield),
      targetYield: fixture.targetYield,
      bypassSAW: false,
      blockOnNoScale: false,
      weightFlowMultiplier: 0.0,
      volumeFlowMultiplier: 0.0,
      stepExitArbiterEnabled: true,
    );

    final decisions = <_TimedDecision>[];
    final states = <_TimedState>[];
    final observedScales = <_ObservedScale>[];
    final decisionSubscription = sequencer.decisions.listen(
      (decision) =>
          decisions.add(_TimedDecision(async.elapsed.inMilliseconds, decision)),
    );
    final stateSubscription = sequencer.state.listen(
      (state) => states.add(_TimedState(async.elapsed.inMilliseconds, state)),
    );
    final rawSubscription = sequencer.rawData.listen((snapshot) {
      final scale = snapshot.scale;
      if (scale == null) return;
      observedScales.add(
        _ObservedScale(
          async.elapsed.inMilliseconds,
          scale.timestamp.difference(_baseTimestamp).inMilliseconds,
          scale.controlWeightFlow,
        ),
      );
    });
    async.flushMicrotasks();

    final timeline = <_TimelineEntry>[
      for (final sample in fixture.scale)
        _TimelineEntry.sample(
          fixture.delayedScaleDeliveryMs[sample.atMs] ?? sample.atMs,
          sample,
        ),
      for (final frame in fixture.frames)
        _TimelineEntry.frame(frame.atMs, frame),
    ];
    timeline.sort((a, b) {
      final byTime = a.atMs.compareTo(b.atMs);
      if (byTime != 0) return byTime;
      final byOrder = a.order.compareTo(b.order);
      if (byOrder != 0) return byOrder;
      return a.sourceAtMs.compareTo(b.sourceAtMs);
    });

    var currentMs = 0;
    var lastScaleWeight = 0.0;
    final scaleDeliveries = <_DeliveredScale>[];
    final frameDeliveryMs = <int>[];

    for (final entry in timeline) {
      if (entry.atMs > currentMs) {
        async.elapse(Duration(milliseconds: entry.atMs - currentMs));
        async.flushMicrotasks();
        currentMs = entry.atMs;
      }
      if (entry.sample != null) {
        final sample = entry.sample!;
        lastScaleWeight = sample.weight;
        scaleController.emitWeight(
          _baseTimestamp.add(Duration(milliseconds: sample.atMs)),
          sample.weight,
          sample.controlFlow,
        );
        scaleDeliveries.add(
          _DeliveredScale(
            async.elapsed.inMilliseconds,
            sample.atMs,
            sample.controlFlow,
          ),
        );
      } else {
        final frame = entry.frame!;
        machine.emitSnapshot(
          machine.snapshotSubject.value.copyWith(
            timestamp: _baseTimestamp.add(Duration(milliseconds: frame.atMs)),
            state: MachineStateSnapshot(
              state: frame.state,
              substate: frame.substate,
            ),
          ),
        );
        frameDeliveryMs.add(async.elapsed.inMilliseconds);
      }
      async.flushMicrotasks();
    }

    if (fixture.horizonMs > currentMs) {
      async.elapse(Duration(milliseconds: fixture.horizonMs - currentMs));
      async.flushMicrotasks();
    }

    final outcome = _ReplayOutcome(
      decisions: decisions,
      states: states,
      commands: List.unmodifiable(machine.requestedStates),
      finalYield: sequencer.trustedFinalYield,
      finalStopReason: sequencer.finalStopReason,
      endState: sequencer.currentState,
      scaleDeliveries: scaleDeliveries,
      frameDeliveryMs: frameDeliveryMs,
      observedScales: observedScales,
      emittedTimestampMs: List.unmodifiable(scaleController.emittedTimestampMs),
      lastScaleWeight: lastScaleWeight,
    );

    rawSubscription.cancel();
    decisionSubscription.cancel();
    stateSubscription.cancel();
    sequencer.dispose();
    scaleController.dispose();
    testScale.dispose();
    persistence.dispose();
    de1.dispose();
    machine.dispose();
    async.flushMicrotasks();
    return outcome;
  });
}

List<_ScaleSample> _basePourScale({
  double stopWeight = _finalWeight,
  double stopFlow = _stopFlow,
}) {
  return [
    const _ScaleSample(0, 0, 0),
    const _ScaleSample(50, 0, 0),
    const _ScaleSample(200, 0, 0),
    const _ScaleSample(600, 12, 2.0),
    const _ScaleSample(1000, 24, 2.0),
    const _ScaleSample(1400, 36, 2.0),
    const _ScaleSample(1800, 46, 2.0),
    const _ScaleSample(1900, 48, 2.0),
    _ScaleSample(_stopAtMs, stopWeight, stopFlow),
  ];
}

List<_MachineFrame> _pourFrames(int cadenceMs) {
  return [
    const _MachineFrame(0, MachineSubstate.preparingForShot),
    const _MachineFrame(100, MachineSubstate.pouring),
    for (var at = _stopAtMs - cadenceMs; at > 100; at -= cadenceMs)
      _MachineFrame(at, MachineSubstate.pouring),
    const _MachineFrame(_stopAtMs, MachineSubstate.pouring),
  ];
}

List<_MachineFrame> _stoppingFrames({
  required int cadenceMs,
  int firstMs = _stopAtMs + 100,
  int untilMs = _horizonMs,
  MachineState state = MachineState.espresso,
  MachineSubstate substate = MachineSubstate.pouring,
}) {
  final frames = <_MachineFrame>[];
  for (var at = firstMs; at <= untilMs; at += cadenceMs) {
    frames.add(_MachineFrame(at, substate, state: state));
  }
  return frames;
}

List<_ScaleSample> _resetScaleStream({
  int stopAtMs = _stopAtMs,
  int untilMs = _horizonMs,
}) {
  return [
    for (var offset = 100; offset <= 900; offset += 100)
      _ScaleSample(stopAtMs + offset, _finalWeight, _lowFlow),
    _ScaleSample(stopAtMs + 950, _finalWeight, _resetFlow),
    for (var offset = 1100; stopAtMs + offset <= untilMs; offset += 100)
      _ScaleSample(stopAtMs + offset, _finalWeight, _lowFlow),
  ];
}

List<_ScaleSample> _steadyLowScaleStream({
  int stopAtMs = _stopAtMs,
  int untilMs = _horizonMs,
  int intervalMs = 100,
  double weight = _finalWeight,
}) {
  return [
    for (var offset = 100; stopAtMs + offset <= untilMs; offset += intervalMs)
      _ScaleSample(stopAtMs + offset, weight, _lowFlow),
  ];
}

List<_MachineFrame> _fixedPreStopFrames() => _pourFrames(100);

List<_MachineFrame> _pairedStoppingFrames(int cadenceMs) => [
  ..._fixedPreStopFrames(),
  ..._stoppingFrames(
    cadenceMs: cadenceMs,
    firstMs: _stopAtMs + cadenceMs,
    untilMs: _horizonMs,
  ),
];

List<_ScaleSample> _sixteenLowFlowScaleStream() {
  return [
    const _ScaleSample(_stopAtMs + 950, _finalWeight, _resetFlow),
    for (var offset = 1100; offset <= 4100; offset += 200)
      _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
  ];
}

List<_ScaleSample> _touchSpikeScaleStream() {
  return [
    for (var offset = 100; offset <= 900; offset += 100)
      _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
    const _ScaleSample(_stopAtMs + 950, _finalWeight, _resetFlow),
    const _ScaleSample(_stopAtMs + 1050, 58.0, 12.0),
    for (var offset = 1150; offset <= 6000; offset += 100)
      _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
  ];
}

List<_ScaleSample> _arrivalStallScaleStream() {
  return [
    for (var offset = 100; offset <= 1600; offset += 100)
      _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
    const _ScaleSample(_stopAtMs + 1650, _finalWeight, _resetFlow),
    for (var offset = 1800; offset <= 4000; offset += 100)
      _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
  ];
}

_ReplayFixture _buildFixture(
  String label, {
  required int cadenceMs,
  required List<_ScaleSample> stoppingScale,
  int stopAtMs = _stopAtMs,
  int horizonMs = _horizonMs,
  double targetYield = _targetYield,
  double stopFlow = _stopFlow,
  double stopWeight = _finalWeight,
  List<_MachineFrame>? frames,
  Map<int, int> delayedScaleDeliveryMs = const {},
}) {
  return _ReplayFixture(
    label: label,
    stopAtMs: stopAtMs,
    horizonMs: horizonMs,
    targetYield: targetYield,
    scale: [
      ..._basePourScale(stopWeight: stopWeight, stopFlow: stopFlow),
      ...stoppingScale,
    ],
    frames:
        frames ??
        [
          ..._pourFrames(cadenceMs),
          ..._stoppingFrames(
            cadenceMs: cadenceMs,
            firstMs: stopAtMs + cadenceMs,
            untilMs: horizonMs,
          ),
        ],
    delayedScaleDeliveryMs: delayedScaleDeliveryMs,
  );
}

int _sixCheckCadenceMs() => _replayFault == _fastCadenceFault ? 100 : 500;

void _expectSixCheckBackstop(_ReplayFixture fixture, _ReplayOutcome outcome) {
  final firstPostStop = fixture.firstFrameAfterStopMs();
  final finalize = outcome.finalizeDecisions.toList();
  final backstopMs = firstPostStop == null
      ? null
      : firstPostStop + _backstop.inMilliseconds;
  final observedFinalize = finalize.isEmpty
      ? 'none'
      : finalize.map((timed) => timed.decision.reason.name).join(',');
  if (firstPostStop == null ||
      finalize.length != 1 ||
      finalize.single.decision.reason != ShotDecisionReason.stoppingBackstop ||
      outcome.finishedAtMs != backstopMs) {
    fail(
      '$_counterexampleMarker: label=${fixture.label} fault=$_replayFault '
      'expected bounded stoppingBackstop at $backstopMs ms '
      '(first post-stop frame $firstPostStop ms + ${_backstop.inMilliseconds} ms); '
      'observed finalize=$observedFinalize '
      'finishedAt=${outcome.finishedAtMs} lockDelayMs=${outcome.lockDelayMs} '
      'yield=${outcome.finalYield}',
    );
  }
  expect(
    outcome.finishedAtMs,
    backstopMs,
    reason:
        'backstop fires ${_backstop.inSeconds}s after the first stopping frame',
  );
}

void main() {
  group('yield settling replay - machine cadence on one scale stream', () {
    test('fast machine cadence settles normally on the reset scale stream', () {
      final fixture = _buildFixture(
        'fast cadence reset stream',
        cadenceMs: 100,
        stoppingScale: _resetScaleStream(),
      );
      final outcome = _runReplay(fixture);

      expect(outcome.stopAtMs, _stopAtMs);
      expect(
        outcome.stopDecision!.decision.reason,
        ShotDecisionReason.targetWeight,
      );
      expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
      expect(outcome.decisionSummary, ['stop/targetWeight']);
      expect(outcome.commands, [MachineState.idle]);
      expect(outcome.finalizeDecisions, isEmpty);
      expect(outcome.finishedAtMs, 4000);
      expect(outcome.lockDelayMs, 2000);
      expect(outcome.finalYield, 50.2);
      expect(outcome.endState, ShotState.idle);
      expect(
        outcome.states.map((timed) => timed.state),
        containsAllInOrder([
          ShotState.preheating,
          ShotState.pouring,
          ShotState.stopping,
          ShotState.finished,
        ]),
      );
    });

    test('slow machine cadence ends via bounded stoppingBackstop after six '
        'qualifying frames', () {
      final cadenceMs = _sixCheckCadenceMs();
      final fixture = _buildFixture(
        'slow six-check timeout',
        cadenceMs: cadenceMs,
        stoppingScale: _sixteenLowFlowScaleStream(),
        frames: _pairedStoppingFrames(cadenceMs),
      );
      final outcome = _runReplay(fixture);

      _expectSixCheckBackstop(fixture, outcome);

      expect(fixture.firstFrameAfterStopMs(), 2500);
      expect(outcome.stopAtMs, _stopAtMs);
      expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
      expect(outcome.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(outcome.commands, [MachineState.idle]);
      expect(outcome.finishedAtMs, 6500);
      expect(outcome.lockDelayMs, 4500);
      expect(outcome.finalYield, 50.2);
      expect(
        outcome.finishedAtMs! - fixture.firstFrameAfterStopMs()!,
        _backstop.inMilliseconds,
      );
      final resetMs = fixture.scale
          .singleWhere((sample) => sample.controlFlow == _resetFlow)
          .atMs;
      final backstopMs = outcome.finishedAtMs!;
      final lowFlowAfterReset = outcome.scaleDeliveries.where(
        (delivered) =>
            delivered.controlFlow == _lowFlow &&
            delivered.sourceMs > resetMs &&
            delivered.deliveryMs <= backstopMs,
      );
      expect(lowFlowAfterReset, hasLength(16));
      final stoppingObserved = outcome.observedScales.where(
        (observed) => observed.atMs > _stopAtMs && observed.atMs < backstopMs,
      );
      expect(stoppingObserved, hasLength(8));
      final lowFlowObserved = stoppingObserved.where(
        (observed) => observed.controlFlow == _lowFlow,
      );
      expect(lowFlowObserved, hasLength(6));
      expect(
        lowFlowObserved.map((observed) => observed.sourceMs).toSet(),
        hasLength(6),
      );
      expect(outcome.frameDeliveriesBetween(2000, 6500), 9);
    });

    test('adjacent valid control: fast machine cadence settles normally under '
        'the counterexample setting', () {
      final fixture = _buildFixture(
        'adjacent fast control',
        cadenceMs: 100,
        stoppingScale: _sixteenLowFlowScaleStream(),
        frames: _pairedStoppingFrames(100),
      );
      final outcome = _runReplay(fixture);

      expect(outcome.finalizeDecisions, isEmpty);
      expect(outcome.finishedAtMs, 4000);
      expect(outcome.lockDelayMs, 2000);
      expect(outcome.finalYield, 50.2);
      expect(outcome.decisionSummary, ['stop/targetWeight']);
      expect(outcome.commands, [MachineState.idle]);
      expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
      final resetMs = fixture.scale
          .singleWhere((sample) => sample.controlFlow == _resetFlow)
          .atMs;
      final finishMs = outcome.finishedAtMs!;
      final lowFlowDelivered = outcome.scaleDeliveries.where(
        (delivered) =>
            delivered.controlFlow == _lowFlow &&
            delivered.sourceMs > resetMs &&
            delivered.deliveryMs <= finishMs,
      );
      expect(lowFlowDelivered, hasLength(5));
      final lowFlowObserved = outcome.observedScales.where(
        (observed) =>
            observed.atMs > _stopAtMs &&
            observed.atMs <= finishMs &&
            observed.controlFlow == _lowFlow,
      );
      expect(lowFlowObserved, hasLength(10));
      expect(
        lowFlowObserved.map((observed) => observed.sourceMs).toSet(),
        hasLength(5),
      );
    });

    test('threshold crossing observed by a machine frame resets the settle '
        'count', () {
      final noReset = _runReplay(
        _buildFixture(
          'no reset',
          cadenceMs: 100,
          stoppingScale: _steadyLowScaleStream(),
        ),
      );
      final reset = _runReplay(
        _buildFixture(
          'reset crossing',
          cadenceMs: 100,
          stoppingScale: _resetScaleStream(),
        ),
      );

      expect(noReset.finishedAtMs, 3000);
      expect(reset.finishedAtMs, 4000);
      expect(noReset.lockDelayMs, 1000);
      expect(reset.lockDelayMs, 2000);
      expect(reset.lockDelayMs! - noReset.lockDelayMs!, 1000);
      for (final outcome in [noReset, reset]) {
        expect(outcome.stopAtMs, _stopAtMs);
        expect(outcome.finalYield, 50.2);
        expect(outcome.decisionSummary, ['stop/targetWeight']);
        expect(outcome.commands, [MachineState.idle]);
      }
    });

    test('machine cadence sweep maps normal settle and bounded backstop', () {
      final rows = <({int cadenceMs, int finishMs, bool backstop})>[
        (cadenceMs: 100, finishMs: 4000, backstop: false),
        (cadenceMs: 250, finishMs: 5500, backstop: false),
        (cadenceMs: 300, finishMs: 5000, backstop: false),
        (cadenceMs: 400, finishMs: 6000, backstop: false),
        (cadenceMs: 500, finishMs: 6500, backstop: true),
      ];

      for (final row in rows) {
        final fixture = _buildFixture(
          'cadence ${row.cadenceMs} ms',
          cadenceMs: row.cadenceMs,
          stoppingScale: _resetScaleStream(),
        );
        final outcome = _runReplay(fixture);
        final reason = 'cadence ${row.cadenceMs} ms';

        expect(outcome.stopAtMs, _stopAtMs, reason: reason);
        expect(outcome.finishedAtMs, row.finishMs, reason: reason);
        expect(outcome.finalYield, 50.2, reason: reason);
        expect(
          outcome.finalStopReason,
          ShotDecisionReason.targetWeight,
          reason: reason,
        );
        expect(outcome.commands, [MachineState.idle], reason: reason);
        if (row.backstop) {
          expect(outcome.decisionSummary, [
            'stop/targetWeight',
            'finalize/stoppingBackstop',
          ], reason: reason);
        } else {
          expect(outcome.decisionSummary, [
            'stop/targetWeight',
          ], reason: reason);
          expect(outcome.finalizeDecisions, isEmpty, reason: reason);
        }
      }
    });
  });

  group('yield settling replay - scale delivery variations', () {
    test('slow scale delivery reuses the latest sample across fast machine '
        'frames', () {
      final fastScale = _runReplay(
        _buildFixture(
          'scale every 100 ms',
          cadenceMs: 100,
          stoppingScale: [
            for (var offset = 500; offset <= 6000; offset += 100)
              _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
          ],
        ),
      );
      final slowScale = _runReplay(
        _buildFixture(
          'scale every 700 ms',
          cadenceMs: 100,
          stoppingScale: [
            for (var offset = 500; offset <= 6000; offset += 700)
              _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
          ],
        ),
      );

      for (final outcome in [fastScale, slowScale]) {
        expect(outcome.stopAtMs, _stopAtMs);
        expect(outcome.finishedAtMs, 3400);
        expect(outcome.lockDelayMs, 1400);
        expect(outcome.finalYield, 50.2);
        expect(outcome.decisionSummary, ['stop/targetWeight']);
        expect(outcome.commands, [MachineState.idle]);
        expect(outcome.finalizeDecisions, isEmpty);
      }
      expect(fastScale.scaleDeliveriesBetween(2000, 3400), 10);
      expect(slowScale.scaleDeliveriesBetween(2000, 3400), 2);
    });

    test('duplicate scale notifications do not change the replay outcome', () {
      final base = _runReplay(
        _buildFixture(
          'base',
          cadenceMs: 100,
          stoppingScale: _resetScaleStream(),
        ),
      );
      final duplicated = _runReplay(
        _buildFixture(
          'duplicates',
          cadenceMs: 100,
          stoppingScale: [
            for (final sample in _resetScaleStream()) ...[
              sample,
              if (sample.atMs > _stopAtMs) sample,
            ],
          ],
        ),
      );

      expect(duplicated.stopAtMs, base.stopAtMs);
      expect(duplicated.finishedAtMs, base.finishedAtMs);
      expect(duplicated.lockDelayMs, base.lockDelayMs);
      expect(duplicated.finalYield, base.finalYield);
      expect(duplicated.decisionSummary, base.decisionSummary);
      expect(duplicated.commands, base.commands);
      expect(
        duplicated.scaleDeliveries.length,
        greaterThan(base.scaleDeliveries.length),
      );
    });

    test('stale and missing scale updates pause the settle count and preserve '
        'bounded finalization', () {
      final continuous = _runReplay(
        _buildFixture(
          'continuous scale 300 ms frames',
          cadenceMs: 300,
          stoppingScale: _steadyLowScaleStream(),
        ),
      );
      final stale = _runReplay(
        _buildFixture(
          'stale gap 300 ms frames',
          cadenceMs: 300,
          stoppingScale: [
            const _ScaleSample(_stopAtMs + 300, _finalWeight, _lowFlow),
            const _ScaleSample(_stopAtMs + 2500, _finalWeight, _lowFlow),
            for (
              var offset = 2600;
              _stopAtMs + offset <= _horizonMs;
              offset += 100
            )
              _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
          ],
        ),
      );
      final missing = _runReplay(
        _buildFixture(
          'missing beyond stale window 300 ms frames',
          cadenceMs: 300,
          stoppingScale: const [
            _ScaleSample(_stopAtMs + 300, _finalWeight, _lowFlow),
          ],
        ),
      );

      expect(continuous.finishedAtMs, 5000);
      expect(continuous.finalizeDecisions, isEmpty);
      expect(stale.finishedAtMs, 5300);
      expect(stale.finalizeDecisions, isEmpty);
      expect(stale.finishedAtMs! - continuous.finishedAtMs!, 300);
      expect(missing.finishedAtMs, 6300);
      expect(missing.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      for (final outcome in [continuous, stale, missing]) {
        expect(outcome.stopAtMs, _stopAtMs);
        expect(outcome.finalYield, 50.2);
        expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
        expect(outcome.commands, [MachineState.idle]);
      }
    });
  });

  group('yield settling replay - disturbances', () {
    test('late drips observed before the backstop update the timeout yield; '
        'drips after the last frame are missed', () {
      final observed = _runReplay(
        _buildFixture(
          'late drip observed',
          cadenceMs: 500,
          stopFlow: _lowFlow,
          stoppingScale: [
            for (var offset = 100; offset <= 900; offset += 100)
              _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
            for (var offset = 1000; offset <= 2900; offset += 100)
              _ScaleSample(_stopAtMs + offset, 50.5, _lowFlow),
            for (var offset = 3000; offset <= 6000; offset += 100)
              _ScaleSample(_stopAtMs + offset, 50.6, _lowFlow),
          ],
        ),
      );
      final missed = _runReplay(
        _buildFixture(
          'late drip after last frame',
          cadenceMs: 500,
          stopFlow: _lowFlow,
          stoppingScale: [
            for (var offset = 100; offset <= 4100; offset += 100)
              _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
            for (var offset = 4200; offset <= 6000; offset += 100)
              _ScaleSample(_stopAtMs + offset, 50.9, _lowFlow),
          ],
        ),
      );

      expect(observed.finishedAtMs, 6500);
      expect(observed.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(observed.finalYield, 50.6);
      expect(missed.finishedAtMs, 6500);
      expect(missed.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(missed.finalYield, 50.2);
      expect(missed.lastScaleWeight, 50.9);
      for (final outcome in [observed, missed]) {
        expect(outcome.stopAtMs, _stopAtMs);
        expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
        expect(outcome.commands, [MachineState.idle]);
      }
    });

    test('cup removal locks at the latched yield on the first stopping frame '
        'that sees it', () {
      final scale = [
        for (var offset = 100; offset <= 400; offset += 100)
          _ScaleSample(_stopAtMs + offset, _finalWeight, _lowFlow),
        _ScaleSample(_stopAtMs + 500, 2.0, -20.0),
        for (var offset = 600; offset <= 6000; offset += 100)
          _ScaleSample(_stopAtMs + offset, 0.0, 0.0),
      ];

      for (final cadenceMs in [100, 500]) {
        final outcome = _runReplay(
          _buildFixture(
            'cup removal cadence $cadenceMs ms',
            cadenceMs: cadenceMs,
            stopFlow: _lowFlow,
            stoppingScale: scale,
          ),
        );
        final reason = 'cup removal cadence $cadenceMs ms';

        expect(outcome.stopAtMs, _stopAtMs, reason: reason);
        expect(outcome.finishedAtMs, 2500, reason: reason);
        expect(outcome.lockDelayMs, 500, reason: reason);
        expect(outcome.finalYield, 50.2, reason: reason);
        expect(
          outcome.finalStopReason,
          ShotDecisionReason.targetWeight,
          reason: reason,
        );
        expect(outcome.decisionSummary, ['stop/targetWeight'], reason: reason);
        expect(outcome.finalizeDecisions, isEmpty, reason: reason);
        expect(outcome.commands, [MachineState.idle], reason: reason);
      }
    });

    test('upward touch spike locks at the pre-spike yield when observed and is '
        'skipped between slow frames', () {
      final scale = _touchSpikeScaleStream();
      final observed = _runReplay(
        _buildFixture(
          'touch spike observed',
          cadenceMs: 100,
          stoppingScale: scale,
          frames: _pairedStoppingFrames(100),
        ),
      );
      final skipped = _runReplay(
        _buildFixture(
          'touch spike skipped by slow frames',
          cadenceMs: 500,
          stoppingScale: scale,
          frames: _pairedStoppingFrames(500),
        ),
      );

      expect(observed.finishedAtMs, 3100);
      expect(observed.lockDelayMs, 1100);
      expect(observed.finalYield, 50.2);
      expect(observed.decisionSummary, ['stop/targetWeight']);
      expect(observed.finalizeDecisions, isEmpty);
      expect(
        observed.observedScales.where((entry) => entry.controlFlow == 12.0),
        isNotEmpty,
      );
      expect(skipped.finishedAtMs, 6500);
      expect(skipped.finalYield, 50.2);
      expect(skipped.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(
        skipped.observedScales.where((entry) => entry.controlFlow == 12.0),
        isEmpty,
      );
      for (final outcome in [observed, skipped]) {
        expect(outcome.stopAtMs, _stopAtMs);
        expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
        expect(outcome.commands, [MachineState.idle]);
      }
    });

    test('sub-guard flow noise keeps resetting the count into the bounded '
        'backstop', () {
      final noiseScale = [
        for (var offset = 100; offset <= 6000; offset += 100)
          _ScaleSample(
            _stopAtMs + offset,
            _finalWeight,
            offset % 200 == 0 ? _resetFlow : _lowFlow,
          ),
      ];
      final outcome = _runReplay(
        _buildFixture(
          'alternating sub-guard noise',
          cadenceMs: 100,
          stopFlow: _lowFlow,
          stoppingScale: noiseScale,
        ),
      );

      expect(outcome.stopAtMs, _stopAtMs);
      expect(outcome.finishedAtMs, 6100);
      expect(outcome.lockDelayMs, 4100);
      expect(outcome.finalYield, 50.2);
      expect(outcome.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(outcome.commands, [MachineState.idle]);
    });
  });

  group('yield settling replay - virtual arrival stall dispatch delay', () {
    test(
      'paired virtual arrival stall (dispatch delay model, frames and '
      'timers unblocked) changes settle provenance after a reset crossing',
      () {
        final scale = _arrivalStallScaleStream();
        final frames = _pairedStoppingFrames(250);
        final resetMs = _stopAtMs + 1650;
        final nextLowMs = _stopAtMs + 1800;
        final burstMs = _stopAtMs + 1810;
        final normal = _runReplay(
          _buildFixture(
            'arrival stall normal',
            cadenceMs: 250,
            stoppingScale: scale,
            frames: frames,
          ),
        );
        final delayed = _runReplay(
          _buildFixture(
            'arrival stall dispatch delay',
            cadenceMs: 250,
            stoppingScale: scale,
            frames: frames,
            delayedScaleDeliveryMs: {resetMs: burstMs, nextLowMs: burstMs},
          ),
        );

        expect(delayed.frameDeliveryMs, normal.frameDeliveryMs);
        final normalSources = [
          for (final delivered in normal.scaleDeliveries) delivered.sourceMs,
        ];
        final delayedSources = [
          for (final delivered in delayed.scaleDeliveries) delivered.sourceMs,
        ];
        expect(delayedSources, normalSources);
        expect(delayedSources, [...delayedSources]..sort());
        expect(normal.emittedTimestampMs, normalSources);
        expect(delayed.emittedTimestampMs, delayedSources);
        final burst = delayed.scaleDeliveries
            .where((delivered) => delivered.deliveryMs == burstMs)
            .toList();
        expect(burst.map((delivered) => delivered.sourceMs).toList(), [
          resetMs,
          nextLowMs,
        ]);
        final normalResetAndNext = normal.scaleDeliveries
            .where(
              (delivered) =>
                  delivered.sourceMs == resetMs ||
                  delivered.sourceMs == nextLowMs,
            )
            .toList();
        expect(normalResetAndNext.map((delivered) => delivered.deliveryMs), [
          resetMs,
          nextLowMs,
        ]);

        expect(normal.stopAtMs, _stopAtMs);
        expect(normal.finishedAtMs, 6250);
        expect(normal.lockDelayMs, 4250);
        expect(normal.finalYield, 50.2);
        expect(normal.finalStopReason, ShotDecisionReason.targetWeight);
        expect(normal.decisionSummary, [
          'stop/targetWeight',
          'finalize/stoppingBackstop',
        ]);
        expect(normal.commands, [MachineState.idle]);
        expect(
          normal.finalizeDecisions.single.decision.reason,
          ShotDecisionReason.stoppingBackstop,
        );

        expect(delayed.stopAtMs, _stopAtMs);
        expect(delayed.finishedAtMs, 4500);
        expect(delayed.lockDelayMs, 2500);
        expect(delayed.finalYield, 50.2);
        expect(delayed.finalStopReason, ShotDecisionReason.targetWeight);
        expect(delayed.decisionSummary, ['stop/targetWeight']);
        expect(delayed.finalizeDecisions, isEmpty);
        expect(delayed.commands, [MachineState.idle]);
        expect(delayed.stopAtMs, normal.stopAtMs);
        expect(
          delayed.stopDecision!.decision.reason,
          ShotDecisionReason.targetWeight,
        );
        expect(delayed.commands, normal.commands);
      },
    );
  });

  group('yield settling replay - idle timing and first stopping frame', () {
    test('machine idle before target weight stops via machineEnded with no '
        'stop command', () {
      final scale = [
        const _ScaleSample(0, 0, 0),
        const _ScaleSample(50, 0, 0),
        const _ScaleSample(200, 0, 0),
        const _ScaleSample(600, 12, 2.0),
        const _ScaleSample(1000, 24, 2.0),
        const _ScaleSample(1400, 36, 2.0),
        const _ScaleSample(1500, 36, 2.0),
        for (var at = 1600; at <= 6000; at += 100)
          _ScaleSample(at, 36.0, _lowFlow),
      ];
      final frames = [
        const _MachineFrame(0, MachineSubstate.preparingForShot),
        const _MachineFrame(100, MachineSubstate.pouring),
        for (var at = 200; at <= 1400; at += 100)
          _MachineFrame(at, MachineSubstate.pouring),
        const _MachineFrame(1500, MachineSubstate.pouringDone),
        for (var at = 1600; at <= _horizonMs; at += 100)
          _MachineFrame(at, MachineSubstate.pouringDone),
      ];
      final outcome = _runReplay(
        _ReplayFixture(
          label: 'machine ended before target',
          stopAtMs: 1500,
          horizonMs: _horizonMs,
          targetYield: _targetYield,
          scale: scale,
          frames: frames,
        ),
      );

      expect(outcome.stopAtMs, 1500);
      expect(
        outcome.stopDecision!.decision.reason,
        ShotDecisionReason.machineEnded,
      );
      expect(outcome.finalStopReason, ShotDecisionReason.machineEnded);
      expect(outcome.decisionSummary, ['stop/machineEnded']);
      expect(outcome.commands, isEmpty);
      expect(outcome.finishedAtMs, 2500);
      expect(outcome.lockDelayMs, 1000);
      expect(outcome.finalYield, 36.0);
      expect(outcome.finalizeDecisions, isEmpty);
    });

    test('machine idle reports during stopping do not change the outcome', () {
      final base = _runReplay(
        _buildFixture(
          'all pouring frames',
          cadenceMs: 100,
          stoppingScale: _resetScaleStream(),
        ),
      );
      final idleFrames = [
        ..._pourFrames(100),
        for (var at = 2100; at <= 2300; at += 100)
          _MachineFrame(at, MachineSubstate.pouring),
        for (var at = 2400; at <= 2600; at += 100)
          _MachineFrame(at, MachineSubstate.pouringDone),
        for (var at = 2700; at <= _horizonMs; at += 100)
          _MachineFrame(at, MachineSubstate.idle, state: MachineState.idle),
      ];
      final idleOutcome = _runReplay(
        _buildFixture(
          'idle during stopping',
          cadenceMs: 100,
          stoppingScale: _resetScaleStream(),
          frames: idleFrames,
        ),
      );

      expect(idleOutcome.stopAtMs, base.stopAtMs);
      expect(idleOutcome.finishedAtMs, base.finishedAtMs);
      expect(idleOutcome.lockDelayMs, base.lockDelayMs);
      expect(idleOutcome.finalYield, base.finalYield);
      expect(idleOutcome.decisionSummary, base.decisionSummary);
      expect(idleOutcome.commands, base.commands);
      expect(idleOutcome.finishedAtMs, 4000);
      expect(idleOutcome.finalYield, 50.2);
    });

    test('silent machine after the stop frame never arms the backstop', () {
      final fixture = _buildFixture(
        'silent after target stop',
        cadenceMs: 100,
        stoppingScale: _resetScaleStream(untilMs: 6000),
        horizonMs: 10000,
        frames: _pourFrames(100),
      );
      final outcome = _runReplay(fixture);

      expect(fixture.firstFrameAfterStopMs(), isNull);
      expect(outcome.stopAtMs, _stopAtMs);
      expect(outcome.finalStopReason, ShotDecisionReason.targetWeight);
      expect(outcome.decisionSummary, ['stop/targetWeight']);
      expect(outcome.finalizeDecisions, isEmpty);
      expect(outcome.commands, [MachineState.idle]);
      expect(outcome.finishedAtMs, isNull);
      expect(outcome.finalYield, 50.2);
      expect(outcome.endState, ShotState.stopping);
      expect(
        outcome.states.map((timed) => timed.state),
        isNot(contains(ShotState.finished)),
      );
    });

    test('delayed first stopping frame extends the bound from the stop '
        'decision', () {
      final frames = [
        ..._pourFrames(100),
        for (var at = 5000; at <= 9500; at += 500)
          _MachineFrame(at, MachineSubstate.pouring),
      ];
      final fixture = _buildFixture(
        'first stopping frame 3 s after stop',
        cadenceMs: 100,
        stoppingScale: _steadyLowScaleStream(untilMs: 9500),
        horizonMs: 10000,
        frames: frames,
      );
      final outcome = _runReplay(fixture);

      expect(fixture.firstFrameAfterStopMs(), 5000);
      expect(outcome.stopAtMs, _stopAtMs);
      expect(outcome.finishedAtMs, 9000);
      expect(outcome.lockDelayMs, 7000);
      expect(
        outcome.finishedAtMs! - fixture.firstFrameAfterStopMs()!,
        _backstop.inMilliseconds,
      );
      expect(outcome.decisionSummary, [
        'stop/targetWeight',
        'finalize/stoppingBackstop',
      ]);
      expect(outcome.finalYield, 50.2);
      expect(outcome.commands, [MachineState.idle]);
    });
  });
}
