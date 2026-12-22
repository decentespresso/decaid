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

import '../helpers/fake_ble_transport.dart';
import '../helpers/mock_device_discovery_service.dart';

final class _FaultTransport extends FakeBleTransport {
  MachineState? timeoutAfterDispatch;
  void Function()? onGuardedWrite;
  Object? cancelGuardedWrites;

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
}
