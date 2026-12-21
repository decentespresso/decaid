import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

import '../helpers/fake_ble_transport.dart';
import '../helpers/mock_device_discovery_service.dart';

class _ControllableBleTransport extends FakeBleTransport {
  bool holdPurgeGuard = false;
  Completer<void>? purgeGuardEntered;
  Completer<void>? purgeGuardRelease;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (characteristicUUID == Endpoint.requestedState.uuid &&
        data.length == 1 &&
        data[0] == De1StateEnum.pistonPurge.hexValue) {
      if (holdPurgeGuard) {
        holdPurgeGuard = false;
        purgeGuardEntered?.complete();
        await purgeGuardRelease?.future;
      }
      beforeDispatch();
      await write(serviceUUID, characteristicUUID, data, timeout: timeout);
      return;
    }
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
  }
}

List<int> _requestedStateBytes(FakeBleTransport transport) => transport.writes
    .where((w) => w.characteristicUUID == Endpoint.requestedState.uuid)
    .map((w) => w.data.length == 1 ? w.data[0] : -1)
    .toList();

Future<void> _connectBengle(
  De1Controller controller,
  Bengle bengle,
  FakeBleTransport transport, {
  int serialN = 12345,
}) async {
  transport.queueOnConnectResponses(v13Model: 128, serialN: serialN);
  transport.queuePaletteHydrationResponses();
  transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
  await controller.connectToDe1(bengle);
  final generation = controller.connectionGeneration;
  await controller.initSettled.firstWhere((settled) => settled == generation);
}

typedef _Harness = ({
  De1Controller controller,
  DeviceController devices,
  Bengle bengle,
  _ControllableBleTransport transport,
});

Future<_Harness> _openHarness({
  DeviceOperationAdmission? admission,
  int maxPendingDeviceWrites = 4,
  int serialN = 12345,
}) async {
  final devices = DeviceController([MockDeviceDiscoveryService()]);
  await devices.initialize();
  final controller = De1Controller(
    controller: devices,
    admission: admission,
    maxPendingDeviceWrites: maxPendingDeviceWrites,
  );
  addTearDown(() async {
    await controller.dispose();
    devices.dispose();
  });
  final transport = _ControllableBleTransport();
  final bengle = Bengle(transport: transport);
  await _connectBengle(controller, bengle, transport, serialN: serialN);
  transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
  await pumpEventQueue();
  return (
    controller: controller,
    devices: devices,
    bengle: bengle,
    transport: transport,
  );
}

void main() {
  test(
    'CONTROLLER_ADMITTED_IDLE_CANCELS_QUEUED_START_BEFORE_RELEASE',
    () async {
      final h = await _openHarness();
      final release = Completer<void>();
      final started = Completer<void>();
      final ordinary = h.controller.runDeviceWrite((_) async {
        started.complete();
        await release.future;
      });
      await started.future;
      h.transport.writes.clear();

      final start = h.controller.requestMachineState(MachineState.pistonPurge);
      expect(h.controller.pendingDeviceWriteCount, 1);
      final startResult = expectLater(
        start.timeout(const Duration(milliseconds: 500)),
        throwsA(isA<PistonPurgeStartCancelledException>()),
        reason: 'CONTROLLER_QUEUED_START_CANCELLED_IMMEDIATELY',
      );

      await expectLater(
        h.controller.requestMachineState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStartPendingException>()),
        reason: 'CONTROLLER_QUEUED_DUPLICATE_START_REJECTED',
      );

      await h.controller.requestMachineState(MachineState.idle);
      expect(_requestedStateBytes(h.transport), [
        0x02,
      ], reason: 'CONTROLLER_ADMITTED_IDLE_CLEANUP_BEFORE_RELEASE');
      expect(
        h.controller.pendingDeviceWriteCount,
        0,
        reason: 'CONTROLLER_QUEUED_START_REMOVED_FROM_GOVERNOR',
      );
      await startResult;

      release.complete();
      await ordinary;
      await pumpEventQueue();
      expect(_requestedStateBytes(h.transport), [
        0x02,
      ], reason: 'CONTROLLER_QUEUED_START_ZERO_0x17_AFTER_RELEASE');

      h.transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await h.controller.requestMachineState(MachineState.pistonPurge);
      expect(_requestedStateBytes(h.transport), [
        0x02,
        0x17,
      ], reason: 'CONTROLLER_FRESH_START_AFTER_QUEUED_CANCEL');
    },
  );

  test('CONTROLLER_IDLE_CANCELS_START_WAITING_IN_TRANSPORT', () async {
    final h = await _openHarness();
    h.transport
      ..holdPurgeGuard = true
      ..purgeGuardEntered = Completer<void>()
      ..purgeGuardRelease = Completer<void>();
    h.transport.writes.clear();

    final start = h.controller.requestMachineState(MachineState.pistonPurge);
    await h.transport.purgeGuardEntered!.future;
    final startResult = expectLater(
      start,
      throwsA(isA<PistonPurgeStartCancelledException>()),
      reason: 'CONTROLLER_TRANSPORT_WAIT_CANCELLED',
    );

    await h.controller.requestMachineState(MachineState.idle);
    expect(_requestedStateBytes(h.transport), [
      0x02,
    ], reason: 'CONTROLLER_IDLE_CLEANUP_BEFORE_TRANSPORT_RELEASE');

    h.transport.purgeGuardRelease!.complete();
    await startResult;
    expect(_requestedStateBytes(h.transport), [
      0x02,
    ], reason: 'CONTROLLER_TRANSPORT_WAIT_ZERO_0x17');
    expect(h.controller.pendingDeviceWriteCount, 0);

    h.transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
    await pumpEventQueue();
    await h.controller.requestMachineState(MachineState.pistonPurge);
    expect(_requestedStateBytes(h.transport), [
      0x02,
      0x17,
    ], reason: 'CONTROLLER_FRESH_START_AFTER_TRANSPORT_CANCEL');
  });

  test('CONTROLLER_DUPLICATE_PENDING_START_REJECTED_BEFORE_DISPATCH', () async {
    final h = await _openHarness();
    h.transport
      ..holdPurgeGuard = true
      ..purgeGuardEntered = Completer<void>()
      ..purgeGuardRelease = Completer<void>();
    h.transport.writes.clear();

    final first = h.controller.requestMachineState(MachineState.pistonPurge);
    await h.transport.purgeGuardEntered!.future;

    await expectLater(
      h.controller.requestMachineState(MachineState.pistonPurge),
      throwsA(isA<PistonPurgeStartPendingException>()),
      reason: 'CONTROLLER_DUPLICATE_PENDING_START_REJECTED',
    );

    h.transport.purgeGuardRelease!.complete();
    await first;
    expect(_requestedStateBytes(h.transport), [
      0x17,
    ], reason: 'CONTROLLER_DUPLICATE_PENDING_SINGLE_0x17');
  });

  test('CONTROLLER_OLD_DEVICE_START_CANNOT_CLEAR_NEW_SESSION_START', () async {
    final h = await _openHarness();
    final oldTransport = h.transport;
    final release = Completer<void>();
    final started = Completer<void>();
    final ordinary = h.controller.runDeviceWrite((_) async {
      started.complete();
      await release.future;
    });
    await started.future;
    oldTransport.writes.clear();

    final oldStart = h.controller.requestMachineState(MachineState.pistonPurge);
    final oldStartResult = expectLater(
      oldStart,
      throwsA(isA<PistonPurgeStartCancelledException>()),
      reason: 'CONTROLLER_OLD_SESSION_START_SUPERSEDED',
    );
    expect(h.controller.pendingDeviceWriteCount, 1);

    oldTransport.emitConnectionState(ConnectionState.disconnected);
    await pumpEventQueue();
    expect(h.controller.connectedDe1OrNull, isNull);

    final newTransport = _ControllableBleTransport();
    final newBengle = Bengle(transport: newTransport);
    addTearDown(newBengle.dispose);
    await _connectBengle(h.controller, newBengle, newTransport);
    newTransport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
    await pumpEventQueue();
    newTransport.writes.clear();
    oldTransport.writes.clear();

    final fresh = h.controller.requestMachineState(MachineState.pistonPurge);
    expect(h.controller.pendingDeviceWriteCount, 2);
    final ordinaryResult = expectLater(ordinary, throwsA(isA<StateError>()));

    release.complete();
    await ordinaryResult;
    await oldStartResult;
    await fresh;

    expect(
      oldTransport.writes.where(
        (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
      ),
      isEmpty,
      reason: 'CONTROLLER_OLD_DEVICE_ZERO_0x17',
    );
    expect(_requestedStateBytes(newTransport), [
      0x17,
    ], reason: 'CONTROLLER_NEW_SESSION_FRESH_START_SINGLE_0x17');
  });

  test('CONTROLLER_CONDITIONAL_CONVENIENCE_REJECTS_PISTON_PURGE', () async {
    final h = await _openHarness();
    h.transport.writes.clear();

    await expectLater(
      h.controller.requestMachineStateIf(MachineState.pistonPurge, () => true),
      throwsA(isA<PistonPurgeUnsupportedException>()),
      reason: 'CONTROLLER_CONDITIONAL_BYPASS_REJECTED',
    );
    expect(
      _requestedStateBytes(h.transport),
      isEmpty,
      reason: 'CONTROLLER_CONDITIONAL_BYPASS_ZERO_WIRE',
    );
    expect(
      h.controller.pendingDeviceWriteCount,
      0,
      reason: 'CONTROLLER_CONDITIONAL_BYPASS_NO_PENDING_STATE',
    );

    expect(
      await h.controller.requestMachineStateIf(
        MachineState.skipStep,
        () => true,
      ),
      isTrue,
      reason: 'CONTROLLER_CONDITIONAL_SKIP_CONTROL_STILL_WORKS',
    );
    expect(_requestedStateBytes(h.transport), [
      De1StateEnum.skipToNext.hexValue,
    ], reason: 'CONTROLLER_CONDITIONAL_SKIP_CONTROL_SINGLE_WIRE');

    await h.controller.requestMachineState(MachineState.pistonPurge);
    expect(_requestedStateBytes(h.transport), [
      De1StateEnum.skipToNext.hexValue,
      De1StateEnum.pistonPurge.hexValue,
    ], reason: 'CONTROLLER_TYPED_PATH_REMAINS_ONLY_PURGE_ENTRY');
  });

  test(
    'CONTROLLER_OPERATION_ADMISSION_DENIAL_RELEASES_PURGE_RESERVATION',
    () async {
      final admission = DeviceOperationAdmission();
      final restoration = admission.tryAcquireRestoration().value!;
      final h = await _openHarness(admission: admission);
      h.transport.writes.clear();

      await expectLater(
        h.controller.requestMachineState(MachineState.pistonPurge),
        throwsA(
          isA<DeviceOperationAdmissionException>().having(
            (error) => error.code,
            'code',
            AdmissionRefusalCode.restorationInProgress,
          ),
        ),
        reason: 'CONTROLLER_PURGE_ADMISSION_DENIED',
      );
      expect(
        _requestedStateBytes(h.transport),
        isEmpty,
        reason: 'CONTROLLER_PURGE_ADMISSION_DENIED_ZERO_WIRE',
      );

      admission.release(restoration);
      h.transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await h.controller.requestMachineState(MachineState.pistonPurge);
      expect(_requestedStateBytes(h.transport), [
        0x17,
      ], reason: 'CONTROLLER_PURGE_ADMISSION_DENIAL_RELEASED_RESERVATION');
    },
  );

  test('CONTROLLER_PUBLIC_DISCONNECT_REVOKES_HELD_START_SAME_TURN', () async {
    final h = await _openHarness();
    h.transport
      ..holdPurgeGuard = true
      ..purgeGuardEntered = Completer<void>()
      ..purgeGuardRelease = Completer<void>();
    h.transport.writes.clear();

    final start = h.controller.requestMachineState(MachineState.pistonPurge);
    final startOutcome = start.then<Object?>(
      (_) => 'sent',
      onError: (Object error) => error,
    );
    await h.transport.purgeGuardEntered!.future;
    final disconnect = h.bengle.disconnect();
    h.transport.purgeGuardRelease!.complete();

    await disconnect;
    expect(
      _requestedStateBytes(h.transport),
      isEmpty,
      reason: 'PUBLIC_DISCONNECT_HELD_START_ZERO_0x17',
    );
    expect(
      await startOutcome,
      isA<PistonPurgeStartCancelledException>(),
      reason: 'PUBLIC_DISCONNECT_HELD_START_CANCELLED_SAME_TURN',
    );
  });
}
