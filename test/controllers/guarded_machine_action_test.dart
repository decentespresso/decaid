import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/guarded_state_session.dart';
import 'package:reaprime/src/models/device/machine.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/test_de1.dart';

final class _GhcDe1 extends TestDe1 {
  _GhcDe1({super.deviceId});

  @override
  MachineInfo get machineInfo => MachineInfo(
    version: '1',
    model: '1',
    serialNumber: serialNumber,
    groupHeadControllerPresent: true,
    extra: const {},
  );
}

final class _NoGuardedSessionDe1 extends MockDe1 {
  int requestStateCalls = 0;

  @override
  Future<void> requestState(MachineState newState) async {
    requestStateCalls++;
    await super.requestState(newState);
  }
}

final class _SessionDe1 extends TestDe1 {
  _SessionDe1({super.deviceId});

  MachineState? liveState = MachineState.idle;
  int session = 0;
  int guardedDispatches = 0;
  void Function()? beforeDispatch;

  @override
  MachineState? get latestMachineState => liveState;

  @override
  int get transportSessionGeneration => session;

  @override
  Future<void> requestGuardedState(
    MachineState newState, {
    required bool Function() stillCurrent,
  }) async {
    guardedDispatches++;
    final hook = beforeDispatch;
    if (hook != null) {
      beforeDispatch = null;
      hook();
    }
    if (!stillCurrent()) throw const GuardedStateDispatchRejectedException();
    await requestState(newState);
  }
}

GuardedMachineAction _action(
  De1Controller controller,
  TestDe1 machine, {
  MachineState targetState = MachineState.espresso,
  MachineState expectedState = MachineState.idle,
  bool requireInactiveGhc = true,
  int? expectedMachineGeneration,
}) => GuardedMachineAction(
  targetState: targetState,
  expectedMachineId: machine.deviceId,
  expectedMachineGeneration:
      expectedMachineGeneration ?? controller.guardedConnectionGeneration,
  expectedState: expectedState,
  requireInactiveGhc: requireInactiveGhc,
  sourceScale: const GuardedScaleSource(
    role: 'primary',
    deviceId: 'brew-scale',
    connectionId: 'session-1',
    selectionId: 'selection-1',
  ),
);

void main() {
  late DeviceController devices;
  late De1Controller controller;
  late TestDe1 machine;

  setUp(() async {
    devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    controller = De1Controller(controller: devices, maxPendingDeviceWrites: 1);
    machine = TestDe1(deviceId: 'machine-1');
    machine.emitShotSettings(
      De1ShotSettings(
        steamSetting: 0,
        targetSteamTemp: 150,
        targetSteamDuration: 30,
        targetHotWaterTemp: 75,
        targetHotWaterVolume: 50,
        targetHotWaterDuration: 30,
        targetShotVolume: 36,
        groupTemp: 94,
      ),
    );
    controller.adoptDevice(machine);
    await controller.initSettled.firstWhere((generation) => generation != null);
  });

  tearDown(() => controller.dispose());

  test(
    'guarded start uses the queued path and preserves legacy stop',
    () async {
      final accepted = await controller.requestGuardedMachineState(
        _action(controller, machine),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );

      expect(accepted, isTrue);
      expect(machine.requestedStates, [MachineState.espresso]);

      await controller.requestMachineState(MachineState.idle);
      expect(machine.requestedStates, [
        MachineState.espresso,
        MachineState.idle,
      ]);
    },
  );

  test('queued guarded start is rejected after same-id replacement', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final active = controller.runDeviceWrite((_) async {
      started.complete();
      await release.future;
    });
    await started.future;

    final pending = controller.requestGuardedMachineState(
      _action(controller, machine),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    final activeError = expectLater(active, throwsA(isA<StateError>()));
    final replacement = TestDe1(deviceId: machine.deviceId);
    controller.adoptDevice(replacement);
    release.complete();

    expect(await pending, isFalse);
    await activeError;
    expect(machine.requestedStates, isEmpty);
    expect(replacement.requestedStates, isEmpty);
    await replacement.dispose();
  });

  test('stale source and dosing state are safely rejected', () async {
    final stale = await controller.requestGuardedMachineState(
      _action(controller, machine),
      sourceStillValid: () => false,
      startStillAllowed: () => true,
    );
    expect(stale, isFalse);
    expect(machine.requestedStates, isEmpty);
  });

  test(
    'typed guarded API rejects invalid direction and GHC combinations',
    () async {
      final wrongStart = await controller.requestGuardedMachineState(
        _action(
          controller,
          machine,
          expectedState: MachineState.espresso,
          requireInactiveGhc: true,
        ),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );
      final wrongStop = await controller.requestGuardedMachineState(
        _action(
          controller,
          machine,
          targetState: MachineState.idle,
          expectedState: MachineState.espresso,
          requireInactiveGhc: true,
        ),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );
      expect(wrongStart, isFalse);
      expect(wrongStop, isFalse);
      expect(machine.requestedStates, isEmpty);
    },
  );

  test('active GHC blocks starts but never blocks an immediate stop', () async {
    final ghcMachine = _GhcDe1(deviceId: 'ghc-machine');
    controller.adoptDevice(ghcMachine);
    final start = await controller.requestGuardedMachineState(
      _action(controller, ghcMachine),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    expect(start, isFalse);

    ghcMachine.emitStateAndSubstate(
      MachineState.espresso,
      MachineSubstate.idle,
    );
    final stop = await controller.requestGuardedMachineState(
      _action(
        controller,
        ghcMachine,
        targetState: MachineState.idle,
        expectedState: MachineState.espresso,
        requireInactiveGhc: false,
      ),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    expect(stop, isTrue);
    expect(ghcMachine.requestedStates, [MachineState.idle]);
    await ghcMachine.dispose();
  });

  test('queued start rechecks its gateway before writing', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final active = controller.runDeviceWrite((_) async {
      started.complete();
      await release.future;
    });
    await started.future;

    var gatewayAllowsStart = true;
    final pending = controller.requestGuardedMachineState(
      _action(controller, machine),
      sourceStillValid: () => true,
      startStillAllowed: () => gatewayAllowsStart,
    );
    gatewayAllowsStart = false;
    release.complete();

    expect(await pending, isFalse);
    await active;
    expect(machine.requestedStates, isEmpty);
  });

  test(
    'queued guarded start cannot replay after an intervening stop returns idle',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      final active = controller.runDeviceWrite((_) async {
        started.complete();
        await release.future;
      });
      await started.future;

      final pending = controller.requestGuardedMachineState(
        _action(controller, machine),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );
      await Future<void>.delayed(Duration.zero);

      machine.emitStateAndSubstate(MachineState.espresso, MachineSubstate.idle);
      final stopped = await controller.requestGuardedMachineState(
        _action(
          controller,
          machine,
          targetState: MachineState.idle,
          expectedState: MachineState.espresso,
          requireInactiveGhc: false,
        ),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );
      expect(stopped, isTrue);

      machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
      release.complete();

      expect(await pending, isFalse);
      await active;
      expect(machine.requestedStates, [MachineState.idle]);
    },
  );

  test('legacy idle also cancels a queued guarded start', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    final active = controller.runDeviceWrite((_) async {
      started.complete();
      await release.future;
    });
    await started.future;

    final pending = controller.requestGuardedMachineState(
      _action(controller, machine),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    await Future<void>.delayed(Duration.zero);

    machine.emitStateAndSubstate(MachineState.espresso, MachineSubstate.idle);
    await controller.requestMachineState(MachineState.idle);
    machine.emitStateAndSubstate(MachineState.idle, MachineSubstate.idle);
    release.complete();

    expect(await pending, isFalse);
    await active;
    expect(machine.requestedStates, [MachineState.idle]);
  });

  group('live session evidence', () {
    late _SessionDe1 session;

    setUp(() async {
      session = _SessionDe1(deviceId: 'session-machine');
      session.emitShotSettings(
        De1ShotSettings(
          steamSetting: 0,
          targetSteamTemp: 150,
          targetSteamDuration: 30,
          targetHotWaterTemp: 75,
          targetHotWaterVolume: 50,
          targetHotWaterDuration: 30,
          targetShotVolume: 36,
          groupTemp: 94,
        ),
      );
      controller.adoptDevice(session);
      await controller.initSettled.firstWhere(
        (generation) => generation != null,
      );
    });

    test('a guarded start captured while idle is rejected after a queued write changes state', () async {
      final release = Completer<void>();
      final started = Completer<void>();
      final active = controller.runDeviceWrite((_) async {
        started.complete();
        await release.future;
        session.liveState = MachineState.sleeping;
      });
      await started.future;

      final pending = controller.requestGuardedMachineState(
        _action(controller, session),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );
      await pumpEventQueue();
      release.complete();

      expect(await pending, isFalse);
      await active;
      expect(session.requestedStates, isEmpty);
      expect(session.guardedDispatches, 0);
    });

    test('machines without a guarded state session fail closed', () async {
      final unsupported = _NoGuardedSessionDe1();
      controller.adoptDevice(unsupported);
      await controller.initSettled.firstWhere(
        (generation) => generation != null,
      );

      final accepted = await controller.requestGuardedMachineState(
        GuardedMachineAction(
          targetState: MachineState.espresso,
          expectedMachineId: unsupported.deviceId,
          expectedMachineGeneration: controller.guardedConnectionGeneration,
          expectedState: MachineState.idle,
          requireInactiveGhc: true,
          sourceScale: const GuardedScaleSource(
            role: 'primary',
            deviceId: 'brew-scale',
            connectionId: 'session-1',
            selectionId: 'selection-1',
          ),
        ),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );

      expect(accepted, isFalse);
      expect(unsupported.requestStateCalls, 0);
      await unsupported.dispose();
    });

    test(
      'a state notification without a shot sample rejects the idle sample',
      () async {
        session.liveState = MachineState.sleeping;

        final accepted = await controller.requestGuardedMachineState(
          _action(controller, session),
          sourceStillValid: () => true,
          startStillAllowed: () => true,
        );

        expect(accepted, isFalse);
        expect(session.requestedStates, isEmpty);
        expect(session.guardedDispatches, 0);
      },
    );

    test(
      'an in-place transport recovery invalidates a captured guard',
      () async {
        final captured = _action(controller, session);
        final capturedGeneration = controller.guardedConnectionGeneration;

        session.session++;
        expect(
          controller.guardedConnectionGeneration,
          isNot(capturedGeneration),
        );

        final accepted = await controller.requestGuardedMachineState(
          captured,
          sourceStillValid: () => true,
          startStillAllowed: () => true,
        );

        expect(accepted, isFalse);
        expect(session.requestedStates, isEmpty);
      },
    );

    test(
      'a queued guarded start is rejected when the session changes first',
      () async {
        final release = Completer<void>();
        final started = Completer<void>();
        final active = controller.runDeviceWrite((_) async {
          started.complete();
          await release.future;
        });
        await started.future;

        final pending = controller.requestGuardedMachineState(
          _action(controller, session),
          sourceStillValid: () => true,
          startStillAllowed: () => true,
        );
        await Future<void>.delayed(Duration.zero);
        session.session++;
        release.complete();

        expect(await pending, isFalse);
        await active;
        expect(session.requestedStates, isEmpty);
      },
    );

    test('a start is revalidated at the wire dispatch', () async {
      session.beforeDispatch = () {
        session.liveState = MachineState.sleeping;
      };

      final accepted = await controller.requestGuardedMachineState(
        _action(controller, session),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );

      expect(accepted, isFalse);
      expect(session.guardedDispatches, 1);
      expect(session.requestedStates, isEmpty);
    });

    test('a stop is revalidated at the wire dispatch', () async {
      session.liveState = MachineState.espresso;
      session.beforeDispatch = () {
        session.liveState = MachineState.idle;
      };

      final accepted = await controller.requestGuardedMachineState(
        _action(
          controller,
          session,
          targetState: MachineState.idle,
          expectedState: MachineState.espresso,
          requireInactiveGhc: false,
        ),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );

      expect(accepted, isFalse);
      expect(session.guardedDispatches, 1);
      expect(session.requestedStates, isEmpty);
    });
  });
}
