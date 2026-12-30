import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/fake_serial_transport.dart';
import '../../helpers/recovering_firmware_transport.dart';

const int _featureCapsAddress = 0x00803970;
const int _statusAddress = 0x00803994;

int _addressOf(Uint8List data) => (data[1] << 16) | (data[2] << 8) | data[3];

List<FakeBleWrite> _requestedStateWrites(FakeBleTransport transport) =>
    transport.writes
        .where((w) => w.characteristicUUID == Endpoint.requestedState.uuid)
        .toList();

List<int> _requestedStateBytes(FakeBleTransport transport) => transport.writes
    .where((w) => w.characteristicUUID == Endpoint.requestedState.uuid)
    .map((w) => w.data.length == 1 ? w.data[0] : -1)
    .toList();

List<String> _serialRequestedStateWrites(FakeSerialTransport transport) =>
    transport.writes.where((w) => w.startsWith('<B>')).toList();

Future<void> _pumpUntil(bool Function() condition, String label) async {
  for (var turn = 0; turn < 1000; turn++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('condition not met: $label');
}

class _HoldableBleTransport extends FakeBleTransport {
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

class _HoldLedHydrationTransport extends FakeBleTransport {
  final ledReadEntered = Completer<void>();
  final ledReadRelease = Completer<void>();
  bool _holdFrontLed = true;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (_holdFrontLed &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _addressOf(data) == BengleMmr.frontLedAwake.address) {
      _holdFrontLed = false;
      if (!ledReadEntered.isCompleted) ledReadEntered.complete();
      await ledReadRelease.future;
    }
    return super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
  }
}

class _RecoveringStartTransport extends RecoveringFirmwareTransport {
  int connectCaps = 2;

  @override
  void queueConnectResponses({int serialN = 12345}) {
    queueMmrResponseInt(MMRItem.v13Model, 128);
    queueMmrResponseInt(MMRItem.ghcInfo, 0);
    queueMmrResponseInt(MMRItem.serialN, serialN);
    queueMmrResponseInt(MMRItem.cpuFirmwareBuild, 1300);
    queueMmrResponseInt(MMRItem.heaterV, 230);
    queueMmrResponseInt(MMRItem.refillKitPresent, 0);
    queueMmrResponseInt(MMRItem.calFlowEst, 1000);
    queueMmrResponseInt(MMRItem.profileModeCaps, 0);
    queuePaletteHydrationResponses();
    queueMmrResponseInt(BengleMmr.featureCaps, connectCaps);
    queueMmrResponseInt(BengleMmr.pumpPurgeStatus, 0);
  }
}

Future<Bengle> _connectBengle(
  FakeBleTransport transport, {
  int featureCaps = 2,
}) async {
  transport.queueOnConnectResponses(v13Model: 128);
  transport.queuePaletteHydrationResponses();
  transport.queueMmrResponseInt(BengleMmr.featureCaps, featureCaps);
  if ((featureCaps & 0x02) != 0) {
    transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
  }
  final bengle = Bengle(transport: transport);
  addTearDown(bengle.dispose);
  await bengle.onConnect();
  if ((featureCaps & 0x02) != 0) {
    await _pumpUntil(
      () => transport.writes
          .where(
            (w) =>
                w.characteristicUUID == Endpoint.readFromMMR.uuid &&
                w.data.length >= 4 &&
                ((w.data[1] << 16) | (w.data[2] << 8) | w.data[3]) ==
                    _statusAddress,
          )
          .isNotEmpty,
      'connect status refresh',
    );
    await pumpEventQueue(times: 5);
  }
  return bengle;
}

class _RespondingSerialTransport extends FakeSerialTransport {
  int statusReads = 0;
  final Map<int, int> mmrValues = {
    MMRItem.v13Model.address: 128,
    MMRItem.ghcInfo.address: 0,
    MMRItem.serialN.address: 12345,
    MMRItem.cpuFirmwareBuild.address: 472,
    MMRItem.heaterV.address: 230,
    MMRItem.refillKitPresent.address: 0,
    MMRItem.calFlowEst.address: 1000,
    MMRItem.profileModeCaps.address: 0,
    _featureCapsAddress: 2,
    _statusAddress: 0,
  };

  Uint8List _response(int address, int word) {
    final data = ByteData(20)..setInt32(0, address, Endian.big);
    data.setUint8(0, 4);
    data.setInt32(4, word, Endian.little);
    return data.buffer.asUint8List();
  }

  String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  @override
  Future<void> writeCommand(String command) async {
    writes.add(command);
    if (command.startsWith('<E>')) {
      final request = Uint8List.fromList([
        for (var i = 3; i < command.length; i += 2)
          int.parse(command.substring(i, i + 2), radix: 16),
      ]);
      final address = (request[1] << 16) | (request[2] << 8) | request[3];
      if (address == _statusAddress) statusReads++;
      final response = _response(address, mmrValues[address] ?? 0);
      scheduleMicrotask(() => injectSerial('[E]${_hex(response)}\n'));
    }
  }
}

class _HoldableSerialTransport extends _RespondingSerialTransport {
  bool holdPurgeGuard = false;
  Completer<void>? purgeGuardEntered;
  Completer<void>? purgeGuardRelease;

  @override
  Future<void> writeCommandGuarded(
    String command, {
    required void Function() beforeDispatch,
  }) async {
    if (holdPurgeGuard && command == '<B>17') {
      holdPurgeGuard = false;
      purgeGuardEntered?.complete();
      await purgeGuardRelease?.future;
    }
    beforeDispatch();
    await writeCommand(command);
  }
}

class _PairedStatusSerialTransport extends _RespondingSerialTransport {
  bool pairedNextStatusRead = false;
  int pairedForeignReads = 0;

  List<int> _frame(int address, List<int> payload) {
    final data = ByteData(20)..setInt32(0, address, Endian.big);
    data.setUint8(0, 4);
    for (var i = 0; i < payload.length && i + 4 < 20; i++) {
      data.setUint8(4 + i, payload[i]);
    }
    return data.buffer.asUint8List();
  }

  @override
  Future<void> writeCommand(String command) async {
    if (pairedNextStatusRead && command.startsWith('<E>')) {
      final request = Uint8List.fromList([
        for (var i = 3; i < command.length; i += 2)
          int.parse(command.substring(i, i + 2), radix: 16),
      ]);
      final address = (request[1] << 16) | (request[2] << 8) | request[3];
      if (address == _statusAddress) {
        pairedNextStatusRead = false;
        pairedForeignReads++;
        writes.add(command);
        statusReads++;
        final foreign = _frame(MMRItem.appFeatureFlags.address, [0, 0, 0, 0]);
        final matching = _frame(_statusAddress, [1, 7, 2, 3]);
        scheduleMicrotask(() {
          injectSerial('[E]${_hex(foreign)}\n[E]${_hex(matching)}\n');
        });
        return;
      }
    }
    await super.writeCommand(command);
  }
}

Future<Bengle> _connectSerialBengle(
  _RespondingSerialTransport transport,
) async {
  final bengle = Bengle(transport: transport);
  addTearDown(bengle.dispose);
  await bengle.onConnect();
  await _pumpUntil(
    () => transport.statusReads >= 1,
    'serial connect status refresh',
  );
  await pumpEventQueue(times: 5);
  return bengle;
}

class _HoldPurgeAckTransport extends FakeBleTransport {
  bool holdPurgeAck = false;
  Completer<void>? ackEntered;
  Completer<void>? ackRelease;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (holdPurgeAck &&
        characteristicUUID == Endpoint.requestedState.uuid &&
        data.length == 1 &&
        data[0] == De1StateEnum.pistonPurge.hexValue) {
      holdPurgeAck = false;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      if (ackEntered != null && !ackEntered!.isCompleted) {
        ackEntered!.complete();
      }
      await ackRelease?.future;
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

class _StateReadTransport extends FakeBleTransport {
  Completer<void>? holdFreshRead;
  int stateReads = 0;

  @override
  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.stateInfo.uuid && ++stateReads == 2) {
      await holdFreshRead?.future;
    }
    return super.read(serviceUUID, characteristicUUID, timeout: timeout);
  }

  void queueState(int state, [int substate = 0]) =>
      queueRead(Endpoint.stateInfo.uuid, Uint8List.fromList([state, substate]));
}

class _RecoveringIdleTransport extends _RecoveringStartTransport {
  @override
  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  }) async => characteristicUUID == Endpoint.stateInfo.uuid
      ? Uint8List.fromList([0x02, 0])
      : await super.read(serviceUUID, characteristicUUID, timeout: timeout);
}

class _StateReplyingSerialTransport extends _RespondingSerialTransport {
  @override
  Future<void> writeCommand(String command) async {
    await super.writeCommand(command);
    if (command == '<+N>') {
      scheduleMicrotask(() => injectSerial('[N]0200\n'));
    }
  }
}

void main() {
  group('machine already idle when it connects', () {
    test('BLE start is accepted without a state change', () async {
      final transport = _StateReadTransport()
        ..queueState(0x02)
        ..queueState(0x02);
      final bengle = await _connectBengle(transport);

      await bengle.requestState(MachineState.pistonPurge);

      expect(_requestedStateBytes(transport), [0x17]);
    });

    test('BLE start is accepted after transport recovery', () async {
      final transport = _RecoveringIdleTransport();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await bengle.onConnect();
      await pumpEventQueue(times: 20);
      transport.timeoutNextMmrWrite();
      await bengle.setFanThreshhold(20);
      expect(transport.reconnectAttempts, 1);
      await _pumpUntil(() => bengle.pistonPurgeSupported, 'renegotiated');
      await pumpEventQueue(times: 20);
      transport.writes.clear();

      await bengle.requestState(MachineState.pistonPurge);

      expect(_requestedStateBytes(transport), [0x17]);
    });

    test(
      'BLE state revealed after negotiation replaces the old idle',
      () async {
        final transport = _StateReadTransport()
          ..queueState(0x02)
          ..queueState(0x17, 3);
        final bengle = await _connectBengle(transport);

        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
        );
        expect(_requestedStateWrites(transport), isEmpty);
      },
    );

    test('BLE notification during the fresh read outranks its reply', () async {
      final release = Completer<void>();
      final transport = _StateReadTransport()
        ..holdFreshRead = release
        ..queueState(0x02)
        ..queueState(0x02);
      final connecting = _connectBengle(transport);
      await _pumpUntil(() => transport.stateReads == 2, 'fresh state read');
      transport.emitNotification(Endpoint.stateInfo, [0x04, 0]);
      release.complete();
      final bengle = await connecting;

      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
      );
      expect(_requestedStateWrites(transport), isEmpty);
    });

    test('BLE failed state read keeps the connection and retries', () async {
      final transport = _StateReadTransport()
        ..queueState(0x02)
        ..queueReadError(Endpoint.stateInfo.uuid, StateError('read failed'))
        ..queueState(0x02);
      final bengle = await _connectBengle(transport);
      expect(bengle.pistonPurgeSupported, isTrue);

      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
      );
      expect(_requestedStateWrites(transport), isEmpty);
      await pumpEventQueue();

      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [0x17]);
    });

    test('serial start is accepted when the state is reported again', () async {
      final transport = _StateReplyingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);

      await bengle.requestState(MachineState.pistonPurge);

      expect(_serialRequestedStateWrites(transport).last, '<B>17');
    });
  });

  group('direct typed piston purge start on BLE', () {
    for (final substate in [0, 26]) {
      test('DIRECT_BLE_RAW_IDLE_SUBSTATE_${substate}_SINGLE_0x17', () async {
        final transport = FakeBleTransport();
        final bengle = await _connectBengle(transport);
        transport.emitNotification(Endpoint.stateInfo, [0x02, substate]);
        await pumpEventQueue();
        transport.writes.clear();

        await bengle.requestState(MachineState.pistonPurge);

        expect(_requestedStateBytes(transport), [
          0x17,
        ], reason: 'DIRECT_BLE_RAW_IDLE_SUBSTATE_${substate}_SINGLE_0x17');
        expect(
          _requestedStateBytes(transport),
          isNot(contains(0x16)),
          reason: 'DIRECT_BLE_RAW_IDLE_SUBSTATE_${substate}_NO_FALLBACK',
        );
      });
    }

    test('DIRECT_BLE_REJECTS_BUSY_SHORT_MISSING_NOREQUEST_NO_WIRE', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(transport);

      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'DIRECT_BLE_MISSING_STATE_REJECTED',
      );
      expect(_requestedStateWrites(transport), isEmpty);

      transport.emitNotification(Endpoint.stateInfo, [0x03, 0]);
      await pumpEventQueue();
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'DIRECT_BLE_BUSY_STATE_REJECTED',
      );

      transport.emitNotification(Endpoint.stateInfo, [0x0D, 26]);
      await pumpEventQueue();
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'DIRECT_BLE_NOREQUEST_26_REJECTED',
      );

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      transport.emitNotification(Endpoint.stateInfo, [0x02]);
      await pumpEventQueue();
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'DIRECT_BLE_SHORT_FRAME_RETIRES_IDLE',
      );
      expect(_requestedStateBytes(transport), isEmpty);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DIRECT_BLE_ADJACENT_RAW_IDLE_CONTROL');
    });

    for (final invalid in [
      ('busy', <int>[0x03, 0]),
      ('short', <int>[0x02]),
      ('norequest26', <int>[0x0D, 26]),
    ]) {
      test('DISPATCH_RECHECK_${invalid.$1.toUpperCase()}_ZERO_WIRE', () async {
        final transport = _HoldableBleTransport()
          ..holdPurgeGuard = true
          ..purgeGuardEntered = Completer<void>()
          ..purgeGuardRelease = Completer<void>();
        final bengle = await _connectBengle(transport);
        transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
        await pumpEventQueue();
        transport.writes.clear();

        final start = bengle.requestState(MachineState.pistonPurge);
        await transport.purgeGuardEntered!.future;
        if (invalid.$1 == 'short') {
          transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
          await pumpEventQueue();
          transport.emitNotification(Endpoint.stateInfo, invalid.$2);
        } else {
          transport.emitNotification(Endpoint.stateInfo, invalid.$2);
        }
        await pumpEventQueue();
        transport.purgeGuardRelease!.complete();

        await expectLater(
          start,
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'DISPATCH_RECHECK_${invalid.$1.toUpperCase()}_ZERO_WIRE',
        );
        expect(_requestedStateWrites(transport), isEmpty);
      });
    }

    test('DISPATCH_RECHECK_ADJACENT_RAW_IDLE_CONTROL_SINGLE_0x17', () async {
      final transport = _HoldableBleTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      await pumpEventQueue();
      transport.writes.clear();

      final start = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;
      transport.purgeGuardRelease!.complete();
      await start;

      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DISPATCH_RECHECK_ADJACENT_RAW_IDLE_CONTROL_SINGLE_0x17');
    });

    test('DIRECT_BLE_STATE_BEFORE_NEGOTIATION_NOT_ELIGIBLE', () async {
      final transport = _HoldableBleTransport();
      transport.queueRead(
        Endpoint.stateInfo.uuid,
        Uint8List.fromList([0x02, 0]),
      );
      final bengle = await _connectBengle(transport);
      transport.writes.clear();

      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'DIRECT_BLE_PRE_NEGOTIATION_IDLE_REJECTED',
      );
      expect(_requestedStateWrites(transport), isEmpty);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DIRECT_BLE_POST_NEGOTIATION_CONTROL_SINGLE_0x17');
    });

    test('DIRECT_BLE_REJECTED_UNTIL_BENGLE_INIT_COMPLETES', () async {
      final transport = _HoldLedHydrationTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);

      final connecting = bengle.onConnect();
      await transport.ledReadEntered.future;
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'DIRECT_BLE_INIT_INCOMPLETE_SUPPORT_OFF',
      );
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
        reason: 'DIRECT_BLE_INIT_INCOMPLETE_START_REJECTED',
      );
      expect(_requestedStateWrites(transport), isEmpty);

      transport.ledReadRelease.complete();
      await connecting;
      expect(bengle.pistonPurgeSupported, isTrue);

      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DIRECT_BLE_INIT_COMPLETE_CONTROL_SINGLE_0x17');
    });

    test('DIRECT_BLE_DUPLICATE_PENDING_START_REJECTED', () async {
      final transport = _HoldableBleTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      final first = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;

      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStartPendingException>()),
        reason: 'DIRECT_BLE_DUPLICATE_PENDING_START_REJECTED',
      );

      transport.purgeGuardRelease!.complete();
      await first;
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DIRECT_BLE_DUPLICATE_PENDING_SINGLE_WIRE');
    });

    test('DIRECT_BLE_IDLE_CANCELS_START_WAITING_DISPATCH', () async {
      final transport = _HoldableBleTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      final start = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;

      await bengle.requestState(MachineState.idle);
      expect(_requestedStateBytes(transport), [
        0x02,
      ], reason: 'DIRECT_BLE_IDLE_CLEANUP_BEFORE_RELEASE');

      transport.purgeGuardRelease!.complete();
      await expectLater(
        start,
        throwsA(isA<PistonPurgeStartCancelledException>()),
        reason: 'DIRECT_BLE_IDLE_CANCELLED_TICKET',
      );
      expect(_requestedStateBytes(transport), [
        0x02,
      ], reason: 'DIRECT_BLE_IDLE_ZERO_0x17');

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x02,
        0x17,
      ], reason: 'DIRECT_BLE_FRESH_START_AFTER_CANCEL');
    });

    test('DIRECT_BLE_DISCONNECT_CANCELS_OLD_AND_ALLOWS_FRESH', () async {
      final transport = _HoldableBleTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      final oldStart = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;

      transport.emitConnectionState(ConnectionState.disconnected);
      await pumpEventQueue();
      expect(bengle.pistonPurgeSupported, isFalse);

      transport.purgeGuardRelease!.complete();
      await expectLater(
        oldStart,
        throwsA(isA<PistonPurgeStartCancelledException>()),
        reason: 'DIRECT_BLE_DISCONNECT_CANCELS_OLD_START',
      );
      expect(_requestedStateWrites(transport), isEmpty);

      transport.emitConnectionState(ConnectionState.connected);
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      await bengle.onConnect();
      expect(bengle.pistonPurgeSupported, isTrue);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'DIRECT_BLE_FRESH_START_AFTER_DISCONNECT_CONTROL');
    });

    test('DIRECT_UNSUPPORTED_DE1_OR_UNNEGOTIATED_NO_WIRE', () async {
      final de1Transport = FakeBleTransport()
        ..queueOnConnectResponses(v13Model: 1);
      final de1 = UnifiedDe1(transport: de1Transport);
      addTearDown(de1.dispose);
      await de1.onConnect();
      de1Transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      de1Transport.writes.clear();

      await expectLater(
        de1.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
        reason: 'DIRECT_UNSUPPORTED_DE1_START_REJECTED',
      );
      expect(
        de1Transport.writes.where(
          (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
        ),
        isEmpty,
        reason: 'DIRECT_UNSUPPORTED_DE1_NO_WIRE_0x16_0x17',
      );

      final legacyTransport = FakeBleTransport();
      final legacy = await _connectBengle(legacyTransport, featureCaps: 0);
      legacyTransport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      legacyTransport.writes.clear();

      await expectLater(
        legacy.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
        reason: 'DIRECT_UNNEGOTIATED_BENGLE_START_REJECTED',
      );
      expect(
        legacyTransport.writes.where(
          (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
        ),
        isEmpty,
        reason: 'DIRECT_UNNEGOTIATED_BENGLE_NO_WIRE_0x16_0x17',
      );
      expect(
        legacyTransport.writes,
        isEmpty,
        reason: 'DIRECT_UNNEGOTIATED_BENGLE_ZERO_EXTRA_TRAFFIC',
      );
    });
  });

  group('direct typed piston purge start on serial', () {
    for (final (substate, name) in [(0, '0'), (26, '26')]) {
      test('DIRECT_SERIAL_RAW_IDLE_SUBSTATE_${name}_SINGLE_0x17', () async {
        final transport = _RespondingSerialTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectSerialBengle(transport);
        transport.injectSerial(
          '[N]02${substate.toRadixString(16).padLeft(2, '0')}\n',
        );
        await pumpEventQueue();
        transport.writes.clear();

        await bengle.requestState(MachineState.pistonPurge);

        expect(transport.writes, [
          '<B>17',
        ], reason: 'DIRECT_SERIAL_RAW_IDLE_SUBSTATE_${name}_SINGLE_0x17');
      });
    }

    test(
      'DIRECT_SERIAL_REJECTS_BUSY_SHORT_MISSING_NOREQUEST_NO_WIRE',
      () async {
        final transport = _RespondingSerialTransport();
        addTearDown(transport.dispose);
        final bengle = await _connectSerialBengle(transport);
        transport.writes.clear();

        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'DIRECT_SERIAL_MISSING_STATE_REJECTED',
        );
        transport.injectSerial('[N]0300\n');
        await pumpEventQueue();
        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'DIRECT_SERIAL_BUSY_STATE_REJECTED',
        );
        transport.injectSerial('[N]0D1A\n');
        await pumpEventQueue();
        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'DIRECT_SERIAL_NOREQUEST_26_REJECTED',
        );
        transport.injectSerial('[N]0200\n[N]02\n');
        await pumpEventQueue();
        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'DIRECT_SERIAL_SHORT_FRAME_RETIRES_IDLE',
        );
        expect(_serialRequestedStateWrites(transport), isEmpty);

        transport.injectSerial('[N]021A\n');
        await pumpEventQueue();
        await bengle.requestState(MachineState.pistonPurge);
        expect(_serialRequestedStateWrites(transport), [
          '<B>17',
        ], reason: 'DIRECT_SERIAL_ADJACENT_RAW_IDLE_CONTROL');
      },
    );

    test('SERIAL_DISPATCH_RECHECK_BUSY_ZERO_WIRE', () async {
      final transport = _HoldableSerialTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      transport.writes.clear();

      final start = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;
      transport.injectSerial('[N]0300\n');
      await pumpEventQueue();
      transport.purgeGuardRelease!.complete();

      await expectLater(
        start,
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'SERIAL_DISPATCH_RECHECK_BUSY_ZERO_WIRE',
      );
      expect(_serialRequestedStateWrites(transport), isEmpty);
    });

    test('SERIAL_DISPATCH_RECHECK_CONTROL_SINGLE_0x17', () async {
      final transport = _HoldableSerialTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]021A\n');
      await pumpEventQueue();
      transport.writes.clear();

      final start = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;
      transport.purgeGuardRelease!.complete();
      await start;

      expect(transport.writes, [
        '<B>17',
      ], reason: 'SERIAL_DISPATCH_RECHECK_CONTROL_SINGLE_0x17');
    });

    test('SERIAL_MALFORMED_STATEINFO_REJECTS_ADMISSION_ZERO_WIRE', () async {
      final transport = _RespondingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      transport.writes.clear();

      transport.injectSerial('[N]030\n');
      await pumpEventQueue();
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'SERIAL_MALFORMED_STATEINFO_DENIES_ADMISSION',
      );
      expect(_serialRequestedStateWrites(transport), isEmpty);

      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_serialRequestedStateWrites(transport), [
        '<B>17',
      ], reason: 'SERIAL_MALFORMED_STATEINFO_ADJACENT_RAW_IDLE_CONTROL');
    });

    test('SERIAL_MALFORMED_NONHEX_STATEINFO_INVALIDATES_ON_FRAMING', () async {
      final transport = _RespondingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      transport.writes.clear();

      transport.injectSerial('[N]0G\n');
      await pumpEventQueue();
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'SERIAL_NONHEX_STATEINFO_FRAMING_DENIES_ADMISSION',
      );
      expect(_serialRequestedStateWrites(transport), isEmpty);
    });

    test('SERIAL_SIGNED_HEX_STATEINFO_REJECTS_ADMISSION_ZERO_WIRE', () async {
      final transport = _RespondingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.writes.clear();

      for (final (label, malformed) in [
        ('PLUS', '[N]+200\n'),
        ('MINUS', '[N]02-1\n'),
      ]) {
        transport.injectSerial(malformed);
        await pumpEventQueue();
        await expectLater(
          bengle.requestState(MachineState.pistonPurge),
          throwsA(isA<PistonPurgeStateConflictException>()),
          reason: 'SERIAL_SIGNED_STATEINFO_REJECTED_$label',
        );
        expect(
          _serialRequestedStateWrites(transport),
          isEmpty,
          reason: 'SERIAL_SIGNED_STATEINFO_ZERO_WIRE_$label',
        );
      }

      transport.injectSerial('[N] 02 00\n');
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_serialRequestedStateWrites(transport), [
        '<B>17',
      ], reason: 'SERIAL_N_WHITESPACE_HEX_CONTROL');
    });

    test('SERIAL_MALFORMED_STATEINFO_DISPATCH_RECHECK_ZERO_WIRE', () async {
      final transport = _HoldableSerialTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      addTearDown(() {
        final release = transport.purgeGuardRelease;
        if (release != null && !release.isCompleted) release.complete();
      });
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]021A\n');
      await pumpEventQueue();
      transport.writes.clear();

      final start = bengle.requestState(MachineState.pistonPurge);
      await transport.purgeGuardEntered!.future;
      transport.injectSerial('[N]030\n');
      await pumpEventQueue();
      transport.purgeGuardRelease!.complete();

      await expectLater(
        start,
        throwsA(isA<PistonPurgeStateConflictException>()),
        reason: 'SERIAL_MALFORMED_STATEINFO_HANDOFF_ZERO_WIRE',
      );
      expect(_serialRequestedStateWrites(transport), isEmpty);
    });

    test('SERIAL_MALFORMED_PARTIAL_N_CONTROL', () async {
      final transport = _RespondingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      transport.writes.clear();

      transport.injectSerial('[N]02');
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_serialRequestedStateWrites(transport), [
        '<B>17',
      ], reason: 'SERIAL_PARTIAL_N_DOES_NOT_INVALIDATE_CONTROL');
    });

    test('SERIAL_MALFORMED_OTHER_ENDPOINT_CONTROL', () async {
      final transport = _RespondingSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.injectSerial('[N]0200\n');
      await pumpEventQueue();
      transport.writes.clear();

      transport.injectSerial('[M]030\n');
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_serialRequestedStateWrites(transport), [
        '<B>17',
      ], reason: 'SERIAL_OTHER_ENDPOINT_MALFORMED_NO_INVALIDATION_CONTROL');
    });

    test('SERIAL_STATUS_PAIRED_INGRESS_MATCHING_ALLOWS_FRESH_READ', () async {
      final transport = _PairedStatusSerialTransport();
      addTearDown(transport.dispose);
      final bengle = await _connectSerialBengle(transport);
      transport.writes.clear();
      final readsBefore = transport.statusReads;
      transport.pairedNextStatusRead = true;

      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeProtocolException>()),
        reason: 'SERIAL_PAIRED_FOREIGN_FIRST_STILL_MALFORMED',
      );
      expect(transport.pairedForeignReads, 1);
      expect(transport.statusReads, readsBefore + 1);

      transport.mmrValues[_statusAddress] = 1;
      final fresh = await bengle.readPistonPurgeStatus();
      expect(
        fresh.requiredFlag,
        isTrue,
        reason: 'SERIAL_PAIRED_MATCHING_FRESH_READ',
      );
      expect(
        transport.statusReads,
        readsBefore + 2,
        reason: 'SERIAL_PAIRED_FRESH_SINGLE_WIRE',
      );
    });
  });

  group('lost acknowledgement and recovery', () {
    test('LOST_ACK_SINGLE_0x17_NO_REPLAY_ON_RECOVERY', () async {
      final transport = _RecoveringStartTransport();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await bengle.onConnect();
      expect(bengle.pistonPurgeSupported, isTrue);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      transport.timeoutNextRequestedStateWrite = true;
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(
          isA<PistonPurgeCommandTimeoutException>().having(
            (error) => error.outcomeUnknown,
            'outcomeUnknown',
            isTrue,
          ),
        ),
        reason: 'LOST_ACK_TYPED_UNKNOWN_OUTCOME',
      );
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'LOST_ACK_SINGLE_0x17');

      transport.holdNextConnect = true;
      transport.timeoutNextMmrWrite();
      final recovery = bengle.setFanThreshhold(20);
      await transport.connectEntered.future;
      expect(bengle.pistonPurgeSupported, isFalse);
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
        reason: 'START_DURING_RECOVERY_FAILS_IMMEDIATELY',
      );
      expect(_requestedStateWrites(transport), hasLength(1));
      transport.releaseConnect();
      await recovery;
      await _pumpUntil(
        () => bengle.pistonPurgeSupported,
        'recovery renegotiation',
      );
      expect(transport.reconnectAttempts, 1);
      expect(
        _requestedStateWrites(transport),
        hasLength(1),
        reason: 'LOST_ACK_NO_REPLAY_ON_RECOVERY',
      );
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'LOST_ACK_NO_AUTOMATED_STATE_FALLBACK');

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
        0x17,
      ], reason: 'FRESH_START_AFTER_RECOVERY_RENEGOTIATION');
    });
  });

  group('panel remediation A3 typed ticket claim', () {
    test('DISPATCH_TICKET_CLAIMED_ONCE_BLOCKED_ACK_SINGLE_WIRE', () async {
      final transport = _HoldPurgeAckTransport()
        ..holdPurgeAck = true
        ..ackEntered = Completer<void>()
        ..ackRelease = Completer<void>();
      addTearDown(() {
        final release = transport.ackRelease;
        if (release != null && !release.isCompleted) release.complete();
      });
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      transport.writes.clear();

      final ticket = bengle.beginPistonPurgeStart();
      var originalGuardCalls = 0;
      var secondGuardCalls = 0;
      final first = bengle.dispatchPistonPurgeStart(
        ticket,
        verifyOwner: () {
          originalGuardCalls++;
        },
      );
      await transport.ackEntered!.future;
      await expectLater(
        bengle.dispatchPistonPurgeStart(
          ticket,
          verifyOwner: () {
            secondGuardCalls++;
          },
        ),
        throwsA(isA<PistonPurgeStartPendingException>()),
        reason: 'TICKET_SINGLE_CLAIM_DENIES_SECOND_DISPATCH',
      );
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'TICKET_SINGLE_CLAIM_SINGLE_WIRE_BEFORE_RELEASE');
      transport.ackRelease!.complete();
      await first;
      expect(
        originalGuardCalls,
        greaterThan(0),
        reason: 'TICKET_ORIGINAL_OWNER_GUARD_PRESERVED',
      );
      expect(
        secondGuardCalls,
        0,
        reason: 'TICKET_SECOND_OWNER_GUARD_NOT_CALLED',
      );
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'TICKET_SINGLE_CLAIM_SINGLE_WIRE');

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      await pumpEventQueue();
      await bengle.requestState(MachineState.pistonPurge);
      expect(_requestedStateBytes(transport), [
        0x17,
        0x17,
      ], reason: 'TICKET_FRESH_EXPLICIT_ATTEMPT_AFTER_CLAIM');
    });

    test('DISPATCH_TICKET_CLAIMED_ONCE_BLOCKED_SUBMIT_SINGLE_WIRE', () async {
      final transport = _HoldableBleTransport()
        ..holdPurgeGuard = true
        ..purgeGuardEntered = Completer<void>()
        ..purgeGuardRelease = Completer<void>();
      addTearDown(() {
        final release = transport.purgeGuardRelease;
        if (release != null && !release.isCompleted) release.complete();
      });
      final bengle = await _connectBengle(transport);
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      await pumpEventQueue();
      transport.writes.clear();

      final ticket = bengle.beginPistonPurgeStart();
      var originalGuardCalls = 0;
      var secondGuardCalls = 0;
      final first = bengle.dispatchPistonPurgeStart(
        ticket,
        verifyOwner: () {
          originalGuardCalls++;
        },
      );
      await transport.purgeGuardEntered!.future;
      await expectLater(
        bengle.dispatchPistonPurgeStart(
          ticket,
          verifyOwner: () {
            secondGuardCalls++;
          },
        ),
        throwsA(isA<PistonPurgeStartPendingException>()),
        reason: 'TICKET_SINGLE_CLAIM_SUBMIT_DENIES_SECOND',
      );
      expect(
        _requestedStateWrites(transport),
        isEmpty,
        reason: 'TICKET_SINGLE_CLAIM_SUBMIT_ZERO_WIRE_BEFORE_RELEASE',
      );
      transport.purgeGuardRelease!.complete();
      await first;
      expect(
        originalGuardCalls,
        greaterThan(0),
        reason: 'TICKET_SUBMIT_ORIGINAL_GUARD_PRESERVED',
      );
      expect(
        secondGuardCalls,
        0,
        reason: 'TICKET_SUBMIT_SECOND_GUARD_NOT_CALLED',
      );
      expect(_requestedStateBytes(transport), [
        0x17,
      ], reason: 'TICKET_SINGLE_CLAIM_SUBMIT_SINGLE_WIRE');
    });
  });
}
