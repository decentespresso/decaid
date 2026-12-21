import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/impl/bengle/mock_bengle.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/services/simulated_device_service.dart';
import 'package:reaprime/src/settings/settings_service.dart';

const _timeout = Duration(seconds: 6);

const _purgeStages = [
  MachineSubstate.purgeCheck,
  MachineSubstate.purgeOpen,
  MachineSubstate.purgeFill,
  MachineSubstate.purgeFast,
  MachineSubstate.purgeBottom,
  MachineSubstate.purgeRetractM1,
  MachineSubstate.purgeWalkM1,
  MachineSubstate.purgeSeatM1,
  MachineSubstate.purgeRetractM2,
  MachineSubstate.purgeWalkM2,
  MachineSubstate.purgeSeatM2,
  MachineSubstate.purgeRetractSlow,
  MachineSubstate.purgeFlush,
  MachineSubstate.purgeDone,
];

Future<MachineSnapshot> _waitSnapshot(
  MockBengle machine,
  bool Function(MachineSnapshot) matches,
) => machine.currentSnapshot.firstWhere(matches).timeout(_timeout);

Future<void> _connectHeld(MockBengle machine) async {
  final held = _waitSnapshot(
    machine,
    (snapshot) =>
        snapshot.state.state == MachineState.idle &&
        snapshot.pumpPurgeRequired == true,
  );
  await machine.onConnect();
  final snapshot = await held;
  expect(
    snapshot.state.substate,
    MachineSubstate.pumpPurgeNeeded,
    reason: 'MOCK_PURGE_HELD_SUBSTATE',
  );
}

void main() {
  test('MOCK_PURGE_DEFAULT_SUPPORT_OFF_AND_REJECTS', () async {
    final machine = MockBengle();
    addTearDown(machine.onDisconnect);
    expect(machine.pistonPurgeSupported, isFalse);
    await machine.onConnect();
    expect(machine.pistonPurgeSupported, isFalse);
    await expectLater(
      machine.requestState(MachineState.pistonPurge),
      throwsA(isA<PistonPurgeUnsupportedException>()),
      reason: 'MOCK_PURGE_DEFAULT_REJECTS_DIRECT_START',
    );
    await expectLater(
      machine.readPistonPurgeStatus(),
      throwsA(isA<PistonPurgeUnsupportedException>()),
      reason: 'MOCK_PURGE_DEFAULT_REJECTS_STATUS',
    );
  });

  test('MOCK_PURGE_OPT_IN_HELD_STAGES_DONE_PARK_CLEAR', () async {
    final machine = MockBengle(simulatePistonPurge: true);
    addTearDown(machine.onDisconnect);
    final snapshots = <MachineSnapshot>[];
    final subscription = machine.currentSnapshot.listen(snapshots.add);
    addTearDown(subscription.cancel);
    await _connectHeld(machine);

    final initial = await machine.readPistonPurgeStatus();
    expect(initial.requiredFlag, isTrue);
    expect(initial.cause, 1);
    expect(initial.stage, 0);
    expect(initial.lastResult, 0);

    final doneStatus = machine.currentSnapshot
        .firstWhere(
          (snapshot) =>
              snapshot.state.state == MachineState.pistonPurge &&
              snapshot.state.substate == MachineSubstate.purgeDone,
        )
        .then((_) => machine.readPistonPurgeStatus())
        .timeout(_timeout);
    final cleared = _waitSnapshot(
      machine,
      (snapshot) =>
          snapshot.state.state == MachineState.idle &&
          snapshot.pumpPurgeRequired == false,
    );

    await machine.requestState(MachineState.pistonPurge);
    final pendingPark = await doneStatus;
    expect(
      pendingPark.requiredFlag,
      isTrue,
      reason: 'MOCK_PURGE_DONE_KEEPS_REQUIREMENT_UNTIL_PARK',
    );
    expect(pendingPark.stage, 14);
    expect(pendingPark.lastResult, 1);

    final clearedSnapshot = await cleared;
    expect(clearedSnapshot.state.substate, MachineSubstate.idle);
    expect(clearedSnapshot.pumpPurgeRequired, isFalse);
    final purgeSubstates = snapshots
        .where((snapshot) => snapshot.state.state == MachineState.pistonPurge)
        .map((snapshot) => snapshot.state.substate)
        .toList();
    expect(
      purgeSubstates,
      _purgeStages,
      reason: 'MOCK_PURGE_STAGE_SEQUENCE_EXACT',
    );

    final finalStatus = await machine.readPistonPurgeStatus();
    expect(finalStatus.requiredFlag, isFalse);
    expect(finalStatus.stage, 0);
    expect(finalStatus.lastResult, 1);
  });

  test(
    'MOCK_PURGE_CANCEL_KEEPS_HELD_REQUIREMENT_AND_VOLUNTARY_CANCEL',
    () async {
      final machine = MockBengle(simulatePistonPurge: true);
      addTearDown(machine.onDisconnect);
      await _connectHeld(machine);

      final running = _waitSnapshot(
        machine,
        (snapshot) => snapshot.state.state == MachineState.pistonPurge,
      );
      await machine.requestState(MachineState.pistonPurge);
      await running;

      final cancelledIdle = _waitSnapshot(
        machine,
        (snapshot) =>
            snapshot.state.state == MachineState.idle &&
            snapshot.pumpPurgeRequired == true,
      );
      await machine.requestState(MachineState.idle);
      final heldAfterCancel = await cancelledIdle;
      expect(heldAfterCancel.state.substate, MachineSubstate.pumpPurgeNeeded);
      final cancelledStatus = await machine.readPistonPurgeStatus();
      expect(cancelledStatus.requiredFlag, isTrue);
      expect(cancelledStatus.stage, 0);
      expect(cancelledStatus.lastResult, 3);

      final cleared = _waitSnapshot(
        machine,
        (snapshot) =>
            snapshot.state.state == MachineState.idle &&
            snapshot.pumpPurgeRequired == false,
      );
      await machine.requestState(MachineState.pistonPurge);
      await cleared;
      final clearedStatus = await machine.readPistonPurgeStatus();
      expect(clearedStatus.requiredFlag, isFalse);
      expect(clearedStatus.lastResult, 1);

      final voluntaryRunning = _waitSnapshot(
        machine,
        (snapshot) => snapshot.state.state == MachineState.pistonPurge,
      );
      await machine.requestState(MachineState.pistonPurge);
      await voluntaryRunning;
      final voluntaryIdle = _waitSnapshot(
        machine,
        (snapshot) =>
            snapshot.state.state == MachineState.idle &&
            snapshot.pumpPurgeRequired == false,
      );
      await machine.requestState(MachineState.idle);
      await voluntaryIdle;
      final voluntaryCancelled = await machine.readPistonPurgeStatus();
      expect(voluntaryCancelled.requiredFlag, isFalse);
      expect(voluntaryCancelled.stage, 0);
      expect(voluntaryCancelled.lastResult, 3);
    },
  );

  test(
    'MOCK_PURGE_RECONNECT_HELD_PRESERVES_HOLD_AND_NEVER_AUTOSTARTS',
    () async {
      final machine = MockBengle(simulatePistonPurge: true);
      addTearDown(machine.onDisconnect);
      await _connectHeld(machine);

      final disconnected = machine.connectionState
          .firstWhere((state) => state.name == 'disconnected')
          .timeout(_timeout);
      final afterDisconnect = <MachineSnapshot>[];
      final values = StreamController<MachineSnapshot>.broadcast();
      addTearDown(values.close);
      final sub = machine.currentSnapshot.listen((snapshot) {
        afterDisconnect.add(snapshot);
        values.add(snapshot);
      });
      addTearDown(sub.cancel);

      machine.simulateDisconnect();
      await disconnected;
      expect(machine.pistonPurgeSupported, isFalse);
      await pumpEventQueue();
      afterDisconnect.clear();
      await pumpEventQueue(times: 20);
      expect(
        afterDisconnect,
        isEmpty,
        reason: 'MOCK_PURGE_DISCONNECT_RETIRES_TIMER',
      );

      await machine.onConnect();
      expect(machine.pistonPurgeSupported, isTrue);
      final frames = await values.stream
          .where(
            (snapshot) =>
                snapshot.state.state == MachineState.idle &&
                snapshot.pumpPurgeRequired == true,
          )
          .take(3)
          .toList()
          .timeout(_timeout);
      expect(
        frames.every(
          (snapshot) =>
              snapshot.state.substate == MachineSubstate.pumpPurgeNeeded,
        ),
        isTrue,
        reason: 'MOCK_PURGE_RECONNECT_REMAINS_IDLE',
      );
      final status = await machine.readPistonPurgeStatus();
      expect(status.requiredFlag, isTrue);
      expect(status.stage, 0);
      expect(status.lastResult, 0);
    },
  );

  test('MOCK_PURGE_SIMULATED_SERVICE_OPT_IN_IS_COMPILE_TIME_ONLY', () async {
    const expected = bool.fromEnvironment('simulatePistonPurge');
    final service = SimulatedDeviceService()
      ..enabledDevices = {SimulatedDevicesTypes.bengle};
    addTearDown(service.dispose);
    final emission = service.devices.first;
    await service.scanForDevices();
    final machine = (await emission).whereType<MockBengle>().single;
    addTearDown(machine.onDisconnect);
    await machine.onConnect();
    expect(
      machine.pistonPurgeSupported,
      expected,
      reason: 'MOCK_PURGE_SERVICE_USES_DART_DEFINE_ONLY',
    );
  });
}
