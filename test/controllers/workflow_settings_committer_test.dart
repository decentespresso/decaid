import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/controllers/workflow_settings_committer.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';

import '../helpers/memory_machine_settings_store.dart';
import '../helpers/test_de1.dart';

class _RecordingDe1 extends TestDe1 {
  final List<String> writes = [];
  final Set<String> failures = {};
  Completer<void>? gate;

  Future<void> _record(String name, Object value) async {
    await gate?.future;
    writes.add('$name=$value');
    if (failures.contains(name)) throw StateError('$name rejected');
  }

  @override
  Future<void> setFlushTimeout(double newTimeout) =>
      _record('flushTime', newTimeout);

  @override
  Future<void> setFlushFlow(double newFlow) => _record('flushFlow', newFlow);

  @override
  Future<void> setFlushTemperature(double newTemp) =>
      _record('flushTemperature', newTemp);

  @override
  Future<void> setSteamFlow(double newFlow) => _record('steamFlow', newFlow);

  @override
  Future<void> setRefillLevel(int newRefillLevel) =>
      _record('refill', newRefillLevel);
}

void main() {
  late WorkflowController workflow;
  late De1Controller controller;
  late _RecordingDe1 machine;
  late WorkflowSettingsCommitter committer;
  late MemoryMachineSettingsStore store;

  Workflow flushTime(Workflow current, int seconds) => current.copyWith(
    rinseData: current.rinseData.copyWith(duration: seconds),
  );

  void run(void Function(FakeAsync async) body, {bool connected = true}) =>
      fakeAsync((async) {
        workflow = WorkflowController();
        store = MemoryMachineSettingsStore();
        controller = De1Controller(
          controller: DeviceController([]),
          machineSettings: store,
        );
        machine = _RecordingDe1()
          ..emitShotSettings(
            De1ShotSettings(
              steamSetting: 0,
              targetSteamTemp: 150,
              targetSteamDuration: 50,
              targetHotWaterTemp: 75,
              targetHotWaterVolume: 50,
              targetHotWaterDuration: 30,
              targetShotVolume: 0,
              groupTemp: 93,
            ),
          );
        if (connected) unawaited(controller.connectToDe1(machine));
        async.elapse(const Duration(seconds: 5));
        machine.writes.clear();
        committer = WorkflowSettingsCommitter(
          workflowController: workflow,
          de1Controller: controller,
        );
        body(async);
      });

  test('rapid changes become one machine write and one saved workflow', () {
    run((async) {
      final revision = workflow.revision;
      final results = <CommitResult>[];
      for (var seconds = 11; seconds <= 15; seconds++) {
        committer
            .commit((current) => flushTime(current, seconds))
            .then(results.add);
        async.elapse(const Duration(milliseconds: 100));
      }
      expect(machine.writes, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(machine.writes, [
        'flushTime=15.0',
        'flushFlow=6.0',
        'flushTemperature=90.0',
      ]);
      expect(workflow.currentWorkflow.rinseData.duration, 15);
      expect(workflow.revision, revision + 1);
      expect(results, hasLength(5));
      expect(results.every((result) => result.isSaved), isTrue);
    });
  });

  test('the saved change survives a serialised reload', () {
    run((async) {
      late String stored;
      workflow.addListener(
        () => stored = jsonEncode(workflow.currentWorkflow.toJson()),
      );
      committer.commit((current) => flushTime(current, 21));
      async.elapse(const Duration(seconds: 1));

      final restarted = WorkflowController()
        ..setWorkflow(Workflow.fromJson(jsonDecode(stored)));
      expect(restarted.currentWorkflow.rinseData.duration, 21);
    });
  });

  test('a failed write keeps the workflow and restores the machine', () {
    run((async) {
      final before = workflow.currentWorkflow;
      machine.failures.add('flushFlow');
      late CommitResult result;
      committer
          .commit((current) => flushTime(current, 25))
          .then((value) => result = value);
      async.elapse(const Duration(milliseconds: 450));

      expect(result.isSaved, isFalse);
      expect(workflow.currentWorkflow, same(before));
      expect(machine.writes.last, 'flushFlow=6.0');
      expect(
        machine.writes.where((write) => write.startsWith('flushTime')).last,
        'flushTime=10.0',
      );

      machine.failures.clear();
      committer
          .commit((current) => flushTime(current, 26))
          .then((value) => result = value);
      async.elapse(const Duration(seconds: 1));
      expect(result.isSaved, isTrue);
      expect(workflow.currentWorkflow.rinseData.duration, 26);
    });
  });

  test('edits that mutate their input cannot corrupt the saved workflow', () {
    run((async) {
      machine.failures.add('flushTime');
      committer.commit((current) {
        current.rinseData.duration = 44;
        return current;
      });
      async.elapse(const Duration(seconds: 1));
      expect(machine.writes.first, 'flushTime=44.0');
      expect(workflow.currentWorkflow.rinseData.duration, 10);
    });
  });

  test('a concurrent workflow change is kept and the edit reapplied', () {
    run((async) {
      machine.gate = Completer<void>();
      committer.commit((current) => flushTime(current, 18));
      async.elapse(const Duration(milliseconds: 450));
      workflow.updateWorkflow(name: 'Changed elsewhere');
      machine.gate!.complete();
      async.elapse(const Duration(seconds: 1));

      expect(workflow.currentWorkflow.name, 'Changed elsewhere');
      expect(workflow.currentWorkflow.rinseData.duration, 18);
    });
  });

  test('with no machine the workflow alone is saved', () {
    run((async) {
      late CommitResult result;
      committer
          .commit((current) => flushTime(current, 30))
          .then((value) => result = value);
      async.elapse(const Duration(seconds: 1));
      expect(result.isSaved, isTrue);
      expect(workflow.currentWorkflow.rinseData.duration, 30);
      expect(machine.writes, isEmpty);
    }, connected: false);
  });

  test('flush saves immediately and dispose does not lose changes', () {
    run((async) {
      committer.commit((current) => flushTime(current, 12));
      committer.flush();
      async.flushMicrotasks();
      expect(workflow.currentWorkflow.rinseData.duration, 12);

      committer.commit((current) => flushTime(current, 13));
      committer.dispose();
      async.flushMicrotasks();
      expect(workflow.currentWorkflow.rinseData.duration, 13);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('refill steps write once and are remembered for the machine', () {
    run((async) {
      final results = <CommitResult>[];
      for (final level in [6, 7, 8]) {
        committer
            .commitMachineSetting(
              'refillLevel',
              (controller) => controller.updateRefillLevel(level),
            )
            .then(results.add);
      }
      async.elapse(const Duration(seconds: 1));
      expect(machine.writes, ['refill=8']);
      expect(store.values['serial:1']?.refillLevel, 8);
      expect(results.every((result) => result.isSaved), isTrue);

      machine.failures.add('refill');
      late CommitResult failed;
      committer
          .commitMachineSetting(
            'refillLevel',
            (controller) => controller.updateRefillLevel(20),
          )
          .then((value) => failed = value);
      async.elapse(const Duration(seconds: 1));
      expect(failed.isSaved, isFalse);
      expect(store.values['serial:1']?.refillLevel, 8);
    });
  });
}
