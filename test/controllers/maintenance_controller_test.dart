import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/maintenance_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/settings/settings_controller.dart';

import '../helpers/dial_harness.dart';
import '../helpers/mock_settings_service.dart';

final Profile _cleaning = Profile.fromJson(
  jsonDecode(File(backflushProfileAsset).readAsStringSync())
      as Map<String, dynamic>,
);

class _De1 extends DialDe1Controller {
  bool failRequests = false;
  Completer<void>? startGate;

  @override
  Future<void> requestMachineState(MachineState state) {
    if (failRequests) throw StateError('no answer');
    return super.requestMachineState(state);
  }

  @override
  Future<bool> requestMachineStateIf(
    MachineState state,
    bool Function() stillApplicable,
  ) async {
    if (failRequests) throw StateError('no answer');
    final sent = await super.requestMachineStateIf(state, stillApplicable);
    await startGate?.future;
    return sent;
  }
}

class _Rig {
  final FakeAsync async;
  final service = MockSettingsService();
  final workflow = WorkflowController();
  final de1 = _De1();
  final DialTestDe1 machine;
  late final settings = SettingsController(service);
  late MaintenanceController maintenance;

  _Rig(this.async, {bool groupHead = true})
    : machine = DialTestDe1(groupHeadControllerPresent: groupHead) {
    workflow.updateWorkflow(
      context: const WorkflowContext(
        targetDoseWeight: 18,
        targetYield: 40,
        targetWaterVolume: 55,
        grinderSetting: '2.4',
      ),
    );
    machine.emitWaterLevels(De1WaterLevels(currentLevel: 30, refillLevel: 7));
    create();
  }

  void create() {
    maintenance = MaintenanceController(
      settingsController: settings,
      workflowController: workflow,
      de1Controller: de1,
      loadBackflushProfile: () async => _cleaning,
      clock: () => DateTime(2026).add(async.elapsed),
    );
  }

  MaintenanceRun? get run => maintenance.run;

  MaintenancePhase? get phase => run?.phase;

  void begin() {
    maintenance.initialize();
    connect();
  }

  void connect() {
    de1.connected = machine;
    de1.de1Subject.add(machine);
    async.flushMicrotasks();
  }

  void disconnect() {
    de1.connected = null;
    de1.de1Subject.add(null);
    async.flushMicrotasks();
  }

  void report(
    MachineState state, [
    MachineSubstate substate = MachineSubstate.idle,
  ]) {
    machine.emitStateAndSubstate(state, substate);
    async.flushMicrotasks();
  }

  void start(MaintenanceAction action) {
    unawaited(maintenance.start(action));
    async.flushMicrotasks();
  }

  void stop() {
    unawaited(maintenance.stop());
    async.flushMicrotasks();
  }
}

void _run(void Function(_Rig rig) body, {bool groupHead = true}) =>
    fakeAsync((async) {
      final rig = _Rig(async, groupHead: groupHead);
      body(rig);
      rig.maintenance.dispose();
      async.flushMicrotasks();
      expect(async.pendingTimers, isEmpty);
    });

const _firmwareActions = [
  MaintenanceAction.clean,
  MaintenanceAction.steamRinse,
  MaintenanceAction.descale,
  MaintenanceAction.transport,
];

void main() {
  for (final action in _firmwareActions) {
    group(action.name, () {
      test('starts from the tablet, runs, and sends the recipe back', () {
        _run((rig) {
          rig.begin();
          final recipe = rig.workflow.currentWorkflow.profile;
          rig.start(action);
          expect(rig.de1.requested, [action.machineState]);
          expect(rig.phase, MaintenancePhase.requested);
          expect(rig.run!.startsAtGroupHead, isFalse);

          rig.report(action.machineState, MachineSubstate.cleaningGroup);
          expect(rig.phase, MaintenancePhase.running);
          rig.async.elapse(const Duration(minutes: 1));
          expect(rig.phase, MaintenancePhase.running);

          rig.report(MachineState.idle);
          expect(rig.phase, MaintenancePhase.done);
          expect(rig.run!.problem, isNull);
          expect(rig.machine.profiles, [recipe]);
          expect(rig.machine.refillLevels, [7]);
        });
      });

      test('reports not started after 5 s and can still start later', () {
        _run((rig) {
          rig.begin();
          rig.start(action);
          rig.async.elapse(const Duration(milliseconds: 4900));
          expect(rig.phase, MaintenancePhase.requested);
          rig.async.elapse(const Duration(milliseconds: 200));
          expect(rig.phase, MaintenancePhase.notStarted);
          rig.report(action.machineState);
          expect(rig.phase, MaintenancePhase.running);
        });
      });

      test('Cancel before it starts requests idle and restores the recipe', () {
        _run((rig) {
          rig.begin();
          rig.start(action);
          rig.async.elapse(const Duration(seconds: 6));
          rig.stop();
          expect(rig.de1.requested, [action.machineState, MachineState.idle]);
          expect(rig.phase, MaintenancePhase.stopped);
          expect(rig.run!.hasStarted, isFalse);
          expect(rig.machine.profiles, hasLength(1));
        });
      });

      test('Stop while running ends as stopped once the machine is idle', () {
        _run((rig) {
          rig.begin();
          rig.start(action);
          rig.report(action.machineState);
          rig.stop();
          expect(rig.de1.requested.last, MachineState.idle);
          expect(rig.phase, MaintenancePhase.running);
          rig.report(MachineState.idle);
          expect(rig.phase, MaintenancePhase.stopped);
          expect(rig.machine.profiles, hasLength(1));
        });
      });

      test('a lost connection is shown and picked up again', () {
        _run((rig) {
          rig.begin();
          rig.start(action);
          rig.report(action.machineState);
          rig.disconnect();
          expect(rig.phase, MaintenancePhase.disconnected);
          rig.connect();
          expect(rig.phase, MaintenancePhase.running);
          rig.disconnect();
          rig.report(MachineState.idle);
          rig.connect();
          expect(rig.phase, MaintenancePhase.stopped);
          expect(rig.run!.problem, MaintenanceProblem.connectionLost);
          expect(rig.machine.profiles, hasLength(1));
        });
      });

      test('a restarted app attaches to the running machine', () {
        _run((rig) {
          rig.machine.emitStateAndSubstate(
            action.machineState,
            MachineSubstate.idle,
          );
          rig.begin();
          expect(rig.run!.action, action);
          expect(rig.phase, MaintenancePhase.running);
          rig.report(MachineState.idle);
          expect(rig.phase, MaintenancePhase.done);
          expect(rig.machine.profiles, hasLength(1));
        });
      });
    });
  }

  group('backflush', () {
    test(
      'on a group head machine waits for Espresso and never requests it',
      () {
        _run((rig) {
          rig.begin();
          rig.start(MaintenanceAction.backflush);
          expect(rig.phase, MaintenancePhase.requested);
          expect(rig.run!.startsAtGroupHead, isTrue);
          expect(rig.de1.requested, isEmpty);
          expect(rig.machine.profiles, [_cleaning]);
          final loaded = rig.workflow.currentWorkflow;
          expect(loaded.profile, _cleaning);
          expect(loaded.context!.targetYield, 0);
          expect(loaded.context!.targetWaterVolume, isNull);
          expect(rig.maintenance.ownsState(MachineState.espresso), isTrue);
          expect(rig.maintenance.ownsState(MachineState.steam), isFalse);

          rig.async.elapse(const Duration(minutes: 3));
          expect(rig.phase, MaintenancePhase.requested);
          rig.report(MachineState.espresso, MachineSubstate.preparingForShot);
          expect(rig.phase, MaintenancePhase.running);
          expect(rig.run!.flowStartedAt, isNull);
          rig.report(MachineState.espresso, MachineSubstate.pouring);
          expect(rig.run!.flowStartedAt, isNotNull);
        });
      },
    );

    test('on a machine without a group head controller starts directly', () {
      _run(groupHead: false, (rig) {
        rig.begin();
        rig.start(MaintenanceAction.backflush);
        expect(rig.machine.profiles, [_cleaning]);
        expect(rig.de1.requested, [MachineState.espresso]);
        rig.async.elapse(const Duration(seconds: 6));
        expect(rig.phase, MaintenancePhase.notStarted);
      });
    });

    test('restores the whole recipe afterwards and clears the marker', () {
      _run((rig) {
        rig.begin();
        final before = rig.workflow.currentWorkflow;
        rig.start(MaintenanceAction.backflush);
        expect(rig.service.pendingWorkflowRestore(), completion(isNotNull));
        rig.report(MachineState.espresso, MachineSubstate.pouring);
        final steam = before.steamSettings.copyWith(duration: 77);
        rig.workflow.updateWorkflow(steamSettings: steam);
        rig.report(MachineState.idle);

        expect(rig.phase, MaintenancePhase.done);
        final after = rig.workflow.currentWorkflow;
        expect(after.id, before.id);
        expect(after.profile, before.profile);
        expect(after.context!.toJson(), before.context!.toJson());
        expect(after.steamSettings.duration, 77);
        expect(rig.machine.profiles.last, before.profile);
        expect(rig.settings.pendingWorkflowRestore, isNull);
      });
    });

    test('Cancel while waiting restores the recipe', () {
      _run((rig) {
        rig.begin();
        final before = rig.workflow.currentWorkflow.profile;
        rig.start(MaintenanceAction.backflush);
        rig.stop();
        expect(rig.phase, MaintenancePhase.stopped);
        expect(rig.workflow.currentWorkflow.profile, before);
        expect(rig.settings.pendingWorkflowRestore, isNull);
      });
    });

    test('Stop records that the app stopped it', () {
      _run((rig) {
        rig.begin();
        rig.start(MaintenanceAction.backflush);
        rig.report(MachineState.espresso, MachineSubstate.pouring);
        rig.stop();
        expect(rig.de1.requested, [MachineState.idle]);
        expect(rig.de1.consumeStopIntent(), isNotNull);
        rig.report(MachineState.idle);
        expect(rig.phase, MaintenancePhase.stopped);
      });
    });

    test('a rejected profile upload starts nothing and restores', () {
      _run((rig) {
        rig.begin();
        final before = rig.workflow.currentWorkflow.profile;
        rig.machine.failProfiles = true;
        rig.start(MaintenanceAction.backflush);
        expect(rig.phase, MaintenancePhase.failed);
        expect(rig.run!.problem, MaintenanceProblem.profileNotLoaded);
        expect(rig.run!.recipeSent, isFalse);
        expect(rig.de1.requested, isEmpty);
        expect(rig.workflow.currentWorkflow.profile, before);

        rig.machine.failProfiles = false;
        unawaited(rig.maintenance.resendRecipe());
        rig.async.flushMicrotasks();
        expect(rig.run!.recipeSent, isTrue);
        expect(rig.machine.profiles, [before]);
      });
    });

    test('the recipe is untouched when it cannot be saved first', () {
      _run((rig) {
        rig.begin();
        final before = rig.workflow.currentWorkflow;
        rig.service.failPendingWorkflowRestore = true;
        rig.start(MaintenanceAction.backflush);
        expect(rig.phase, MaintenancePhase.failed);
        expect(rig.workflow.currentWorkflow, same(before));
      });
    });

    test('closing after a lost connection restores the recipe offline', () {
      _run((rig) {
        rig.begin();
        final before = rig.workflow.currentWorkflow.profile;
        rig.start(MaintenanceAction.backflush);
        rig.report(MachineState.espresso, MachineSubstate.pouring);
        rig.disconnect();
        expect(rig.workflow.currentWorkflow.profile, _cleaning);
        rig.stop();
        expect(rig.phase, MaintenancePhase.stopped);
        expect(rig.run!.recipeSent, isTrue);
        expect(rig.workflow.currentWorkflow.profile, before);
      });
    });
  });

  group('next launch after an interrupted backflush', () {
    Workflow interrupt(_Rig rig) {
      rig.begin();
      final before = rig.workflow.currentWorkflow;
      rig.start(MaintenanceAction.backflush);
      rig.report(MachineState.espresso, MachineSubstate.pouring);
      rig.maintenance.dispose();
      rig.de1.connected = null;
      rig.de1.de1Subject.add(null);
      unawaited(rig.settings.loadSettings());
      rig.async.flushMicrotasks();
      expect(rig.settings.pendingWorkflowRestore, isNotNull);
      expect(rig.workflow.currentWorkflow.profile, _cleaning);
      rig.create();
      return before;
    }

    test('restores as soon as an idle machine connects', () {
      _run((rig) {
        final before = interrupt(rig);
        rig.report(MachineState.idle);
        rig.begin();
        expect(rig.workflow.currentWorkflow.profile, before.profile);
        expect(rig.workflow.currentWorkflow.context!.targetYield, 40);
        expect(rig.settings.pendingWorkflowRestore, isNull);
        expect(rig.run, isNull);
      });
    });

    test('restores without a machine too', () {
      _run((rig) {
        final before = interrupt(rig);
        rig.maintenance.initialize();
        rig.async.elapse(const Duration(seconds: 21));
        expect(rig.workflow.currentWorkflow.profile, before.profile);
        expect(rig.settings.pendingWorkflowRestore, isNull);
      });
    });

    test('attaches when the backflush is still running', () {
      _run((rig) {
        final before = interrupt(rig);
        rig.begin();
        expect(rig.run!.action, MaintenanceAction.backflush);
        expect(rig.phase, MaintenancePhase.running);
        rig.async.elapse(const Duration(seconds: 30));
        expect(rig.workflow.currentWorkflow.profile, _cleaning);
        rig.report(MachineState.idle);
        expect(rig.phase, MaintenancePhase.done);
        expect(rig.workflow.currentWorkflow.profile, before.profile);
      });
    });

    test('keeps a recipe chosen in the meantime', () {
      _run((rig) {
        interrupt(rig);
        final chosen = _cleaning.copyWith(
          title: 'Chosen',
          beverageType: BeverageType.espresso,
        );
        rig.workflow.updateWorkflow(profile: chosen);
        rig.report(MachineState.idle);
        rig.begin();
        expect(rig.workflow.currentWorkflow.profile.title, 'Chosen');
        expect(rig.settings.pendingWorkflowRestore, isNull);
      });
    });
  });

  group('safety', () {
    test('starts only from an idle, identified machine', () {
      _run((rig) {
        rig.maintenance.initialize();
        expect(rig.maintenance.startBlock, MaintenanceBlock.disconnected);
        rig.connect();
        expect(rig.maintenance.startBlock, isNull);
        for (final (state, block) in [
          (MachineState.sleeping, MaintenanceBlock.asleep),
          (MachineState.steam, MaintenanceBlock.busy),
          (MachineState.needsWater, MaintenanceBlock.busy),
        ]) {
          rig.report(state);
          expect(rig.maintenance.startBlock, block);
          rig.start(MaintenanceAction.descale);
          expect(rig.run, isNull);
        }
        rig.report(MachineState.schedIdle);
        expect(rig.maintenance.startBlock, isNull);
        expect(rig.de1.requested, isEmpty);
      });
    });

    test('Cancel during a slow start sends idle after the start request', () {
      _run((rig) {
        rig.begin();
        final gate = rig.de1.startGate = Completer<void>();
        rig.start(MaintenanceAction.descale);
        rig.stop();
        expect(rig.phase, MaintenancePhase.finishing);
        expect(rig.de1.requested, [MachineState.descaling]);
        gate.complete();
        rig.async.flushMicrotasks();
        expect(rig.de1.requested, [MachineState.descaling, MachineState.idle]);
        expect(rig.phase, MaintenancePhase.stopped);
      });
    });

    test('a failed request and a failed Stop are both reported', () {
      _run((rig) {
        rig.begin();
        rig.de1.failRequests = true;
        rig.start(MaintenanceAction.clean);
        expect(rig.phase, MaintenancePhase.failed);
        expect(rig.run!.problem, MaintenanceProblem.noResponse);

        rig.report(MachineState.cleaning);
        rig.stop();
        expect(rig.phase, MaintenancePhase.running);
        expect(rig.run!.problem, MaintenanceProblem.noResponse);
        rig.report(MachineState.idle);
        expect(rig.run!.problem, isNull);
      });
    });

    test('an empty tank fails a descale but completes transport', () {
      _run((rig) {
        rig.begin();
        rig.start(MaintenanceAction.descale);
        rig.report(MachineState.descaling);
        rig.report(MachineState.needsWater);
        expect(rig.phase, MaintenancePhase.failed);
        expect(rig.run!.problem, MaintenanceProblem.needsWater);

        rig.maintenance.dismiss();
        expect(rig.run, isNull);
        rig.report(MachineState.idle);
        rig.start(MaintenanceAction.transport);
        rig.report(MachineState.airPurge);
        rig.report(MachineState.needsWater);
        expect(rig.phase, MaintenancePhase.done);
      });
    });

    test('a machine error ends the run as failed', () {
      _run((rig) {
        rig.begin();
        rig.start(MaintenanceAction.clean);
        rig.report(MachineState.cleaning);
        rig.report(MachineState.error);
        expect(rig.phase, MaintenancePhase.failed);
        expect(rig.run!.problem, MaintenanceProblem.machineError);
      });
    });

    test('the rinse after steaming does not open maintenance', () {
      _run((rig) {
        rig.begin();
        rig.report(MachineState.steam);
        rig.report(MachineState.steamRinse);
        expect(rig.run, isNull);
      });
    });
  });
}
