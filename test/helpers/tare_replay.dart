import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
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

import 'test_de1.dart';
import 'test_scale.dart';

final DateTime _origin = DateTime(2026, 1, 15, 8);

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

class MachineFrame {
  final int atMs;
  final MachineState state;
  final MachineSubstate substate;
  final double flow;
  final double pressure;
  final int profileFrame;

  const MachineFrame(
    this.atMs,
    this.state,
    this.substate, {
    this.flow = 0,
    this.pressure = 0,
    this.profileFrame = 0,
  });

  MachineFrame.fromJson(List<dynamic> row)
    : atMs = row[0] as int,
      state = MachineState.values.byName(row[1] as String),
      substate = MachineSubstate.values.byName(row[2] as String),
      flow = (row[3] as num).toDouble(),
      pressure = (row[4] as num).toDouble(),
      profileFrame = row[5] as int;
}

class TareCapture {
  final String label;
  final double? targetYield;
  final bool zeroConfirmedAtFlow;
  final int? targetWeightStopMs;
  final List<(int, double)> scale;
  final List<MachineFrame> frames;

  TareCapture._(Map<String, dynamic> json)
    : label = json['label'] as String,
      targetYield = (json['targetYield'] as num?)?.toDouble(),
      zeroConfirmedAtFlow = json['zeroConfirmedAtFlow'] as bool,
      targetWeightStopMs = json['targetWeightStopMs'] as int?,
      scale = [
        for (final row in json['scale'] as List)
          ((row as List)[0] as int, (row[1] as num).toDouble()),
      ],
      frames = [
        for (final row in json['frames'] as List)
          MachineFrame.fromJson(row as List<dynamic>),
      ];

  factory TareCapture.load(String path) => TareCapture._(
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>,
  );

  int get flowStartMs => frames
      .firstWhere(
        (frame) =>
            frame.state == MachineState.espresso &&
            (frame.substate == MachineSubstate.preinfusion ||
                frame.substate == MachineSubstate.pouring),
      )
      .atMs;
}

abstract class _ReplayScale extends TestScale {
  @override
  Stream<ConnectionState> get connectionState =>
      Stream.multi((listener) => listener.add(ConnectionState.connected));
}

class LoadCellScale extends _ReplayScale {
  final double Function(int atMs) load;
  final Duration tareLatency;
  final Set<int> droppedTares;
  final int writesPerTare;
  final Duration writeSpacing;

  double _zero = 0;

  LoadCellScale({
    required this.load,
    double initialZero = 0,
    this.tareLatency = const Duration(milliseconds: 250),
    this.droppedTares = const {},
    this.writesPerTare = 1,
    this.writeSpacing = const Duration(milliseconds: 100),
  }) : _zero = initialZero;

  double reading(int atMs) => ((load(atMs) - _zero) * 10).round() / 10;

  @override
  Future<void> tare() async {
    final dropped = droppedTares.contains(++tareCallCount);
    _write(dropped);
    if (writesPerTare == 1) return;
    final finished = Completer<void>();
    for (var write = 1; write < writesPerTare; write++) {
      Timer(writeSpacing * write, () {
        _write(dropped);
        if (write == writesPerTare - 1) finished.complete();
      });
    }
    await finished.future;
  }

  void _write(bool dropped) {
    writeTimesMs.add(_nowMs());
    if (!dropped) Timer(tareLatency, () => _zero = load(_nowMs()));
  }

  final List<int> writeTimesMs = [];
}

class RecordingScale extends _ReplayScale {
  final List<int> requestTimesMs = [];

  @override
  Future<void> tare() {
    requestTimesMs.add(_nowMs());
    return super.tare();
  }
}

int _nowMs() => clock.now().difference(_origin).inMilliseconds;

class ReplayOutcome {
  final List<(int, ShotDecision)> decisions;
  final double? finalYield;
  final bool stopAtWeightLost;

  const ReplayOutcome(this.decisions, this.finalYield, this.stopAtWeightLost);

  int? timeOf(ShotDecisionReason reason) {
    for (final (atMs, decision) in decisions) {
      if (decision.reason == reason) return atMs;
    }
    return null;
  }
}

ReplayOutcome replayCapture(TareCapture capture, RecordingScale scale) => _run(
  scale: scale,
  samples: [for (final (atMs, weight) in capture.scale) (atMs, () => weight)],
  frames: capture.frames,
  targetYield: capture.targetYield ?? 295,
  weightFlowMultiplier: 1,
  strict: false,
);

ReplayOutcome replayLoad(
  LoadCellScale scale, {
  required int preheatMs,
  required int pourMs,
  required double targetYield,
  bool strict = false,
  int sampleIntervalMs = 100,
}) {
  const leadMs = 2000;
  final endMs = preheatMs + pourMs;
  return _run(
    scale: scale,
    samples: [
      for (var at = -leadMs; at <= endMs; at += sampleIntervalMs)
        (at, () => scale.reading(at)),
    ],
    frames: [
      for (var at = -leadMs; at < 0; at += 250)
        MachineFrame(at, MachineState.idle, MachineSubstate.idle),
      for (var at = 0; at < preheatMs; at += 250)
        MachineFrame(
          at,
          MachineState.espresso,
          MachineSubstate.preparingForShot,
        ),
      for (var at = preheatMs; at < endMs; at += 250)
        MachineFrame(at, MachineState.espresso, MachineSubstate.pouring),
      MachineFrame(endMs, MachineState.idle, MachineSubstate.idle),
    ],
    targetYield: targetYield,
    weightFlowMultiplier: 0,
    strict: strict,
  );
}

ReplayOutcome _run({
  required TestScale scale,
  required List<(int, double Function())> samples,
  required List<MachineFrame> frames,
  required double targetYield,
  required double weightFlowMultiplier,
  required bool strict,
}) {
  final timeline = <(int, int, Object)>[
    for (final sample in samples) (sample.$1, 0, sample.$2),
    for (final frame in frames) (frame.atMs, 1, frame),
  ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  final startMs = timeline.first.$1 - 100;

  return fakeAsync((async) {
    final machine = TestDe1();
    final scaleController = ScaleController();
    unawaited(scaleController.connectToScale(scale));
    async.flushMicrotasks();

    final decisions = <(int, ShotDecision)>[];
    ShotSequencer? sequencer;

    for (final (atMs, _, entry) in timeline) {
      async.elapse(Duration(milliseconds: atMs - _nowMs()));
      if (entry is double Function()) {
        scale.emitSnapshot(
          ScaleSnapshot(
            timestamp: clock.now(),
            weight: entry(),
            batteryLevel: 90,
          ),
        );
      } else if (entry is MachineFrame) {
        machine.emitSnapshot(
          machine.snapshotSubject.value.copyWith(
            timestamp: clock.now(),
            state: MachineStateSnapshot(
              state: entry.state,
              substate: entry.substate,
            ),
            flow: entry.flow,
            pressure: entry.pressure,
            profileFrame: entry.profileFrame,
          ),
        );
        if (sequencer == null && entry.state == MachineState.espresso) {
          sequencer = _sequencer(
            machine,
            scaleController,
            targetYield: targetYield,
            weightFlowMultiplier: weightFlowMultiplier,
            strict: strict,
          );
          sequencer.decisions.listen(
            (decision) => decisions.add((_nowMs(), decision)),
          );
        }
      }
      async.flushMicrotasks();
      if (sequencer?.currentState == ShotState.finished) break;
      if (decisions.any((d) => d.$2.kind == ShotDecisionKind.abort)) break;
    }
    async.elapse(const Duration(seconds: 6));

    final outcome = ReplayOutcome(
      decisions,
      sequencer!.trustedFinalYield,
      sequencer.scaleLost,
    );
    sequencer.dispose();
    scaleController.dispose();
    scale.dispose();
    machine.dispose();
    async.flushMicrotasks();
    return outcome;
  }, initialTime: _origin.add(Duration(milliseconds: startMs)));
}

ShotSequencer _sequencer(
  TestDe1 machine,
  ScaleController scaleController, {
  required double targetYield,
  required double weightFlowMultiplier,
  required bool strict,
}) => ShotSequencer(
  scaleController: scaleController,
  de1controller: _ReplayDe1Controller(machine),
  persistenceController: PersistenceController(
    storageService: _NullStorageService(),
  ),
  targetProfile: Profile(
    version: '2',
    title: 'Replay',
    notes: '',
    author: 'test',
    beverageType: BeverageType.espresso,
    targetVolumeCountStart: 0,
    tankTemperature: 0,
    steps: [
      for (var i = 0; i < 8; i++)
        ProfileStepFlow(
          name: 'pour $i',
          transition: TransitionType.fast,
          volume: 0,
          seconds: 60,
          temperature: 93,
          sensor: TemperatureSensor.coffee,
          flow: 2.5,
        ),
    ],
  ),
  targetYield: targetYield,
  bypassSAW: false,
  blockOnNoScale: strict,
  weightFlowMultiplier: weightFlowMultiplier,
  volumeFlowMultiplier: 0.3,
  stepExitArbiterEnabled: true,
);
