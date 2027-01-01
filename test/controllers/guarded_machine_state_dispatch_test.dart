import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/models/device/transport/serial_port.dart';
import 'package:reaprime/src/models/errors.dart';

import '../helpers/fake_ble_transport.dart';
import '../helpers/mock_device_discovery_service.dart';
import '../helpers/test_de1.dart';

final class _FaultTransport extends FakeBleTransport {
  MachineState? timeoutAfterDispatch;
  Completer<void>? timeoutWriteEntered;
  Completer<void>? timeoutWriteGate;
  void Function()? onGuardedWrite;
  Object? cancelGuardedWrites;
  Object? cancelGuardedWritesAfterDispatch;
  Completer<void>? guardedCompletionEntered;
  Completer<void>? guardedCompletionGate;
  bool throwDisconnectedAfterGuardedDispatch = false;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    final cancel = cancelGuardedWrites;
    if (cancel != null) throw cancel;
    if (characteristicUUID == Endpoint.requestedState.uuid) {
      onGuardedWrite?.call();
    }
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
    final completionEntered = guardedCompletionEntered;
    if (completionEntered != null && !completionEntered.isCompleted) {
      completionEntered.complete();
    }
    final completionGate = guardedCompletionGate;
    if (completionGate != null) await completionGate.future;
    final postDispatchCancel = cancelGuardedWritesAfterDispatch;
    if (postDispatchCancel != null) {
      cancelGuardedWritesAfterDispatch = null;
      throw postDispatchCancel;
    }
    if (throwDisconnectedAfterGuardedDispatch) {
      throwDisconnectedAfterGuardedDispatch = false;
      throw const DeviceNotConnectedException.machine();
    }
  }

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    final injectTimeout =
        characteristicUUID == Endpoint.requestedState.uuid &&
        timeoutAfterDispatch != null &&
        data.isNotEmpty &&
        data[0] ==
            De1StateEnum.fromMachineState(timeoutAfterDispatch!).hexValue;
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
    if (injectTimeout) {
      final entered = timeoutWriteEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
      final gate = timeoutWriteGate;
      if (gate != null) await gate.future;
      timeoutAfterDispatch = null;
      throw BleTimeoutException('injected after the state write');
    }
  }
}

void main() {
  late _FaultTransport transport;
  late UnifiedDe1 machine;
  late De1Controller controller;
  late StreamSubscription<MachineSnapshot> snapshots;

  GuardedMachineAction action() => GuardedMachineAction(
    targetState: MachineState.espresso,
    expectedMachineId: machine.deviceId,
    expectedMachineGeneration: controller.guardedConnectionGeneration,
    expectedState: MachineState.idle,
    requireInactiveGhc: true,
    sourceScale: const GuardedScaleSource(
      role: 'primary',
      deviceId: 'scale',
      connectionId: 'c',
      selectionId: 's',
    ),
  );

  int requestedStateWrites() => transport.writes
      .where(
        (write) => write.characteristicUUID == Endpoint.requestedState.uuid,
      )
      .length;

  setUp(() async {
    transport = _FaultTransport()..queueOnConnectResponses();
    machine = UnifiedDe1(transport: transport);
    await machine.onConnect();
    final devices = DeviceController([MockDeviceDiscoveryService()]);
    await devices.initialize();
    controller = De1Controller(controller: devices);
    controller.adoptDevice(machine);
    snapshots = machine.currentSnapshot.listen((_) {});
    transport.emitNotification(Endpoint.stateInfo, [
      De1StateEnum.fromMachineState(MachineState.idle).hexValue,
      0,
    ]);
    transport.emitNotification(Endpoint.shotSample, List.filled(19, 0));
    await pumpEventQueue();
    transport.writes.clear();
  });

  tearDown(() async {
    await snapshots.cancel();
    await controller.dispose();
    await machine.dispose();
    await transport.dispose();
  });

  test('a timed-out guarded start is not replayed', () async {
    transport.timeoutAfterDispatch = MachineState.espresso;
    final connectCallsBefore = transport.connectCalls;

    await expectLater(
      controller.requestGuardedMachineState(
        action(),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      ),
      throwsA(isA<BleTimeoutException>()),
    );

    expect(requestedStateWrites(), 1);
    expect(transport.connectCalls, connectCallsBefore);
    await pumpEventQueue();
    expect(requestedStateWrites(), 1);
  });

  test('a guarded start is revalidated at the wire dispatch', () async {
    var sourceValid = true;
    transport.onGuardedWrite = () => sourceValid = false;

    final accepted = await controller.requestGuardedMachineState(
      action(),
      sourceStillValid: () => sourceValid,
      startStillAllowed: () => true,
    );

    expect(accepted, isFalse);
    expect(requestedStateWrites(), 0);
  });

  test('a transport guard cancellation is rejected, not raised', () async {
    transport.cancelGuardedWrites = const BleGuardedWriteCancelledException(
      'GATT write cancelled at transport dispatch',
    );

    final accepted = await controller.requestGuardedMachineState(
      action(),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );

    expect(accepted, isFalse);
    expect(requestedStateWrites(), 0);
  });

  test(
    'a sleep notification without a shot sample rejects the cached idle',
    () async {
      transport.emitNotification(Endpoint.stateInfo, [
        De1StateEnum.fromMachineState(MachineState.sleeping).hexValue,
        0,
      ]);
      await pumpEventQueue();

      final accepted = await controller.requestGuardedMachineState(
        action(),
        sourceStillValid: () => true,
        startStillAllowed: () => true,
      );

      expect(accepted, isFalse);
      expect(requestedStateWrites(), 0);
    },
  );

  test('an earlier queued write that recovers in place rejects a pre-recovery guarded start', () async {
    final stale = action();
    final generationBefore = controller.guardedConnectionGeneration;
    final sessionBefore = machine.transportSessionGeneration;
    final connectCallsBefore = transport.connectCalls;
    transport.queueRead(
      Endpoint.stateInfo.uuid,
      Uint8List.fromList([
        De1StateEnum.fromMachineState(MachineState.idle).hexValue,
        0,
      ]),
    );
    transport.timeoutAfterDispatch = MachineState.sleeping;
    transport.timeoutWriteEntered = Completer<void>();
    transport.timeoutWriteGate = Completer<void>();

    final earlier = controller.runDeviceWrite(
      (device) => device.requestState(MachineState.sleeping),
    );
    await transport.timeoutWriteEntered!.future;

    final pending = controller.requestGuardedMachineState(
      stale,
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    await pumpEventQueue();
    transport.timeoutWriteGate!.complete();
    await earlier;

    expect(await pending, isFalse);
    expect(controller.guardedConnectionGeneration, isNot(generationBefore));
    expect(machine.transportSessionGeneration, isNot(sessionBefore));
    expect(transport.connectCalls, connectCallsBefore + 1);
    expect(
      transport.writes.where(
        (write) =>
            write.characteristicUUID == Endpoint.requestedState.uuid &&
            write.data.isNotEmpty &&
            write.data[0] ==
                De1StateEnum.fromMachineState(MachineState.espresso).hexValue,
      ),
      isEmpty,
    );
    expect(requestedStateWrites(), 2);
  });

  test(
    'a post-dispatch disconnect still escapes as a transport error',
    () async {
      transport.throwDisconnectedAfterGuardedDispatch = true;

      await expectLater(
        controller.requestGuardedMachineState(
          action(),
          sourceStillValid: () => true,
          startStillAllowed: () => true,
        ),
        throwsA(isA<DeviceNotConnectedException>()),
      );
      expect(requestedStateWrites(), 1);
    },
  );

  test('post-dispatch typed transport cancellations are preserved as transport errors', () async {
    final errors = <Object>[
      const BleGuardedWriteCancelledException(
        'GATT write cancelled after dispatch',
      ),
      const SerialGuardedWriteCancelledException(
        'serial session changed after dispatch',
      ),
    ];
    for (final error in errors) {
      transport.writes.clear();
      transport.cancelGuardedWritesAfterDispatch = error;

      await expectLater(
        controller.requestGuardedMachineState(
          action(),
          sourceStillValid: () => true,
          startStillAllowed: () => true,
        ),
        throwsA(same(error)),
      );
      expect(requestedStateWrites(), 1, reason: '$error');
    }
  });

  test('replacement after guarded dispatch but before completion is not normalized', () async {
    transport.guardedCompletionEntered = Completer<void>();
    transport.guardedCompletionGate = Completer<void>();

    final pending = controller.requestGuardedMachineState(
      action(),
      sourceStillValid: () => true,
      startStillAllowed: () => true,
    );
    await transport.guardedCompletionEntered!.future;
    expect(requestedStateWrites(), 1);

    final replacement = TestDe1(deviceId: machine.deviceId);
    controller.adoptDevice(replacement);
    transport.guardedCompletionGate!.complete();

    await expectLater(
      pending,
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Machine changed during device write',
        ),
      ),
    );
    expect(requestedStateWrites(), 1);
    await replacement.dispose();
  });
}
