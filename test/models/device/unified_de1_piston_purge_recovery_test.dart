import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/bengle_shot_sample.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/errors.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/recovering_firmware_transport.dart';

const int _statusAddress = 0x00803994;

List<int> _statusPayload({
  required bool requiredFlag,
  int cause = 0,
  int stage = 0,
  int lastResult = 0,
}) => [requiredFlag ? 1 : 0, cause, stage, lastResult];

List<int> _statusFrame({
  required bool requiredFlag,
  int cause = 0,
  int stage = 0,
  int lastResult = 0,
  int address = _statusAddress,
  int flag = -1,
}) {
  final bytes = Uint8List(20);
  bytes[0] = 0x04;
  bytes[1] = (address >> 16) & 0xFF;
  bytes[2] = (address >> 8) & 0xFF;
  bytes[3] = address & 0xFF;
  bytes[4] = flag >= 0 ? flag : (requiredFlag ? 1 : 0);
  bytes[5] = cause;
  bytes[6] = stage;
  bytes[7] = lastResult;
  return bytes.toList();
}

int _dataAddress(Uint8List data) => (data[1] << 16) | (data[2] << 8) | data[3];

int _writeAddress(FakeBleWrite write) => _dataAddress(write.data);

List<FakeBleWrite> _statusReads(FakeBleTransport transport) => transport.writes
    .where(
      (w) =>
          w.characteristicUUID == Endpoint.readFromMMR.uuid &&
          w.data.length >= 4 &&
          _writeAddress(w) == _statusAddress,
    )
    .toList();

List<int> _requestedStateBytes(FakeBleTransport transport) => transport.writes
    .where((w) => w.characteristicUUID == Endpoint.requestedState.uuid)
    .map((w) => w.data.length == 1 ? w.data[0] : -1)
    .toList();

List<FakeBleWrite> _flagWrites(FakeBleTransport transport) => transport.writes
    .where(
      (w) =>
          w.characteristicUUID == Endpoint.writeToMMR.uuid &&
          w.data.length >= 4 &&
          _writeAddress(w) == MMRItem.appFeatureFlags.address,
    )
    .toList();

int _flagWord(FakeBleWrite write) =>
    ByteData.sublistView(write.data, 4, 8).getUint32(0, Endian.little);

void _emitSample(FakeBleTransport transport) {
  transport.emitNotification(
    Endpoint.bengleShotSample,
    List<int>.filled(bengleShotSampleLength, 0),
  );
}

Future<void> _pumpUntil(bool Function() condition, String label) async {
  for (var turn = 0; turn < 1000; turn++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('condition not met: $label');
}

Future<Bengle> _connectBengle(
  FakeBleTransport transport, {
  int featureCaps = 2,
  bool queueStatus = true,
  List<int> statusPayload = const [0, 0, 0, 0],
  bool settleStatus = true,
}) async {
  transport.queueOnConnectResponses(v13Model: 128);
  transport.queuePaletteHydrationResponses();
  for (var read = 0; read < 2; read++) {
    transport.queueRead(
      Endpoint.stateInfo.uuid,
      Uint8List.fromList([0x02, 0x00]),
    );
  }
  transport.queueMmrResponseInt(BengleMmr.featureCaps, featureCaps);
  if (queueStatus && (featureCaps & 0x02) != 0) {
    transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, statusPayload);
  }
  final bengle = Bengle(transport: transport);
  addTearDown(bengle.dispose);
  await bengle.onConnect();
  if (queueStatus && settleStatus && (featureCaps & 0x02) != 0) {
    await _pumpUntil(
      () => _statusReads(transport).isNotEmpty,
      'connect status refresh',
    );
    await pumpEventQueue(times: 5);
  }
  return bengle;
}

class _FakeAsyncSafeTransport extends FakeBleTransport {
  @override
  Stream<ConnectionState> get connectionState => Stream.multi((controller) {
    controller.add(ConnectionState.connected);
  });
}

class _HoldWriteGuardTransport extends FakeBleTransport {
  bool holdNextFlagGuard = false;
  bool holdNextStatusGuard = false;
  Completer<void>? guardEntered;
  Completer<void>? guardRelease;

  Future<void> _maybeHold({
    required String characteristicUUID,
    required Uint8List data,
  }) async {
    if (data.length < 4) return;
    final address = _dataAddress(data);
    final hold =
        (holdNextStatusGuard &&
            characteristicUUID == Endpoint.readFromMMR.uuid &&
            address == _statusAddress) ||
        (holdNextFlagGuard &&
            characteristicUUID == Endpoint.writeToMMR.uuid &&
            address == MMRItem.appFeatureFlags.address);
    if (!hold) return;
    holdNextStatusGuard = false;
    holdNextFlagGuard = false;
    if (guardEntered != null && !guardEntered!.isCompleted) {
      guardEntered!.complete();
    }
    await guardRelease?.future;
  }

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    await _maybeHold(characteristicUUID: characteristicUUID, data: data);
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
  }
}

class _HoldAfterDispatchStatusTransport extends FakeBleTransport {
  bool holdNextStatusAfterDispatch = false;
  Completer<void>? statusGuardEntered;
  Completer<void>? statusGuardRelease;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (holdNextStatusAfterDispatch &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      holdNextStatusAfterDispatch = false;
      beforeDispatch();
      if (statusGuardEntered != null && !statusGuardEntered!.isCompleted) {
        statusGuardEntered!.complete();
      }
      await statusGuardRelease?.future;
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

class _QueuedMmrBeforeDispatchTransport extends FakeBleTransport {
  List<int>? queuedStatusFrame;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (queuedStatusFrame != null &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      final stale = queuedStatusFrame!;
      queuedStatusFrame = null;
      emitNotification(Endpoint.readFromMMR, stale);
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

class _HoldStatusBeforeDispatchFakeAsyncTransport
    extends _FakeAsyncSafeTransport {
  bool holdNextStatusGuard = false;
  Completer<void>? guardEntered;
  Completer<void>? guardRelease;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (holdNextStatusGuard &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      holdNextStatusGuard = false;
      if (guardEntered != null && !guardEntered!.isCompleted) {
        guardEntered!.complete();
      }
      await guardRelease?.future;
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

class _ScriptedStatusTransport extends FakeBleTransport {
  final List<List<int>> nextStatusFrames = [];

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (nextStatusFrames.isNotEmpty &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      final frame = nextStatusFrames.removeAt(0);
      final callback = subscribers[Endpoint.readFromMMR.uuid];
      if (callback != null) {
        scheduleMicrotask(() => callback(Uint8List.fromList(frame)));
      }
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

List<int> _rawStatusFrame({
  required int address,
  required int length,
  int header = 0x04,
  int requiredFlag = 0,
}) {
  final bytes = Uint8List(length);
  if (length > 0) bytes[0] = header;
  if (length > 1) bytes[1] = (address >> 16) & 0xFF;
  if (length > 2) bytes[2] = (address >> 8) & 0xFF;
  if (length > 3) bytes[3] = address & 0xFF;
  if (length > 4) bytes[4] = requiredFlag;
  return bytes.toList();
}

class _RecoveringBengleHoldInitTransport extends RecoveringFirmwareTransport {
  bool holdInit = true;
  final initEntered = Completer<void>();
  final initRelease = Completer<void>();

  void queueBengleConnect() {
    queueMmrResponseInt(MMRItem.v13Model, 128);
    queueMmrResponseInt(MMRItem.ghcInfo, 0);
    queueMmrResponseInt(MMRItem.serialN, 12345);
    queueMmrResponseInt(MMRItem.cpuFirmwareBuild, 1300);
    queueMmrResponseInt(MMRItem.heaterV, 230);
    queueMmrResponseInt(MMRItem.refillKitPresent, 0);
    queueMmrResponseInt(MMRItem.calFlowEst, 1000);
    queueMmrResponseInt(MMRItem.profileModeCaps, 0);
    queuePaletteHydrationResponses();
    queueMmrResponseInt(BengleMmr.featureCaps, 2);
    queueMmrResponseInt(BengleMmr.pumpPurgeStatus, 0);
  }

  @override
  void queueConnectResponses({int serialN = 12345}) {
    queueBengleConnect();
  }

  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {
    if (holdInit && characteristicUUID == Endpoint.bengleShotSample.uuid) {
      holdInit = false;
      if (!initEntered.isCompleted) initEntered.complete();
      await initRelease.future;
    }
    return super.subscribe(serviceUUID, characteristicUUID, callback);
  }
}

class _ForeignReplyWithHintTransport extends FakeBleTransport {
  List<int>? nextForeignStatusReply;
  List<int>? nextHintState;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (nextForeignStatusReply != null &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      final frame = nextForeignStatusReply!;
      nextForeignStatusReply = null;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      final callback = subscribers[Endpoint.readFromMMR.uuid];
      if (callback != null) callback(Uint8List.fromList(frame));
      final hint = nextHintState;
      nextHintState = null;
      if (hint != null) {
        emitNotification(Endpoint.stateInfo, hint);
        _emitSample(this);
      }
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

class _DeferredStatusTransport extends FakeBleTransport {
  bool deferNextStatusRead = false;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (deferNextStatusRead &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      deferNextStatusRead = false;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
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

class _PendingStatusFakeAsyncTransport extends _FakeAsyncSafeTransport {
  bool holdNextStatusRead = false;
  Completer<void>? heldStatusEntered;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (holdNextStatusRead &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      holdNextStatusRead = false;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      final entered = heldStatusEntered;
      if (entered != null && !entered.isCompleted) entered.complete();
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

class _AckErrorStatusTransport extends FakeBleTransport {
  bool armAckError = false;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (armAckError &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      armAckError = false;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      final matching = _statusFrame(
        requiredFlag: true,
        cause: 7,
        lastResult: 3,
      );
      subscribers[Endpoint.readFromMMR.uuid]?.call(
        Uint8List.fromList(matching),
      );
      await Future<void>.delayed(Duration.zero);
      throw StateError('simulated acknowledgement failure');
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

class _PreDispatchForeignStatusTransport extends FakeBleTransport {
  bool armPreDispatch = false;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (armPreDispatch &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == _statusAddress) {
      armPreDispatch = false;
      final stale = _statusFrame(requiredFlag: true, cause: 7, lastResult: 3);
      subscribers[Endpoint.readFromMMR.uuid]?.call(Uint8List.fromList(stale));
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      final foreign = _statusFrame(
        requiredFlag: false,
        cause: 5,
        address: MMRItem.appFeatureFlags.address,
      );
      subscribers[Endpoint.readFromMMR.uuid]?.call(Uint8List.fromList(foreign));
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

class _HeldGateFakeAsyncTransport extends _FakeAsyncSafeTransport {
  int? heldReadAddress;
  Completer<void>? heldEntered;
  Completer<void>? heldRelease;
  bool holdOnce = true;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (holdOnce &&
        heldReadAddress != null &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _dataAddress(data) == heldReadAddress) {
      holdOnce = false;
      if (heldEntered != null && !heldEntered!.isCompleted) {
        heldEntered!.complete();
      }
      await heldRelease?.future;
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

void main() {
  group('device-owned pumpPurgeRequired freshness', () {
    test('RECOVERY_CONNECT_STATUS_READ_UPDATES_SNAPSHOT_ONCE', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: true, cause: 1),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      _emitSample(transport);
      await pumpEventQueue();

      expect(_statusReads(transport), hasLength(1));
      expect(snapshots.last.pumpPurgeRequired, isTrue);
      expect(snapshots.last.state.state, MachineState.idle);

      transport.writes.clear();
      for (var i = 0; i < 5; i++) {
        _emitSample(transport);
      }
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(
        _statusReads(transport),
        isEmpty,
        reason: 'no per-snapshot or continuous status reads',
      );
    });

    test('RECOVERY_LEGACY_DE1_NO_STATUS_AND_NULL_SNAPSHOT', () async {
      final transport = FakeBleTransport()
        ..queueOnConnectResponses(v13Model: 1);
      final de1 = UnifiedDe1(transport: transport);
      addTearDown(de1.dispose);
      await de1.onConnect();
      final snapshots = <MachineSnapshot>[];
      final sub = de1.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      transport.emitNotification(Endpoint.shotSample, List<int>.filled(19, 0));
      await pumpEventQueue();

      expect(_statusReads(transport), isEmpty);
      expect(snapshots.last.pumpPurgeRequired, isNull);
    });

    test('RECOVERY_MASKED_SUBSTATE_DOES_NOT_IMPLY_CLEAR', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: true),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isTrue);

      transport.writes.clear();
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.state.state, MachineState.idle);
      expect(snapshots.last.state.substate, MachineSubstate.preparingForShot);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'masked Idle substate does not imply clear',
      );
      expect(_statusReads(transport), isEmpty);

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: false, lastResult: 1),
      );
      final fresh = await bengle.readPistonPurgeStatus();
      expect(fresh.requiredFlag, isFalse);
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isFalse);
    });

    test('RECOVERY_ENTERING_LEAVING_PURGE_INVALIDATES_STALE_FALSE', () async {
      final transport = _HoldWriteGuardTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isFalse);
      transport.writes.clear();

      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextStatusGuard = true;
      transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.state.state, MachineState.pistonPurge);
      expect(
        snapshots.last.pumpPurgeRequired,
        isNull,
        reason: 'entering purge invalidates stale clear synchronously',
      );
      await transport.guardEntered!.future;
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: false),
      );
      transport.guardRelease!.complete();
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'entering purge status refresh',
      );
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isFalse);

      transport.writes.clear();
      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextStatusGuard = true;
      transport.emitNotification(Endpoint.stateInfo, [0x02, 0x00]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.state.state, MachineState.idle);
      expect(
        snapshots.last.pumpPurgeRequired,
        isNull,
        reason: 'leaving purge invalidates stale clear synchronously',
      );
      await transport.guardEntered!.future;
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true),
      );
      transport.guardRelease!.complete();
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'leaving purge status refresh',
      );
      await pumpEventQueue(times: 5);
    });

    test('RECOVERY_DELAYED_PARK_CHECK_IS_BOUNDED', () async {
      final transport = _FakeAsyncSafeTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      fakeAsync((async) {
        transport.writes.clear();
        transport.queueMmrResponseRawSequence(BengleMmr.pumpPurgeStatus, [
          _statusPayload(requiredFlag: true, stage: 1, lastResult: 1),
          _statusPayload(requiredFlag: true, stage: 0, lastResult: 1),
          _statusPayload(requiredFlag: false, stage: 0, lastResult: 1),
        ]);
        transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
        _emitSample(transport);
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).isNotEmpty) break;
        }
        expect(_statusReads(transport), hasLength(1));

        transport.emitNotification(Endpoint.stateInfo, [0x02, 0x00]);
        _emitSample(transport);
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).length >= 2) break;
        }
        expect(_statusReads(transport).length, 2);

        async.elapse(const Duration(seconds: 2));
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).length >= 3) break;
        }
        expect(_statusReads(transport).length, 3);

        async.elapse(const Duration(seconds: 10));
        for (var i = 0; i < 50; i++) {
          async.flushMicrotasks();
        }
        expect(_statusReads(transport).length, 3);
      });

      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.state.state, MachineState.idle);
      expect(snapshots.last.pumpPurgeRequired, isFalse);
    });

    test('RECOVERY_HINT_TRIGGERS_BOUNDED_STATUS_REFRESH', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      transport.writes.clear();
      transport.queueMmrResponseRawSequence(BengleMmr.pumpPurgeStatus, [
        _statusPayload(requiredFlag: true, cause: 1),
        _statusPayload(requiredFlag: true, cause: 1),
      ]);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'new hint status refresh',
      );
      await pumpEventQueue(times: 5);
      expect(_statusReads(transport), hasLength(1));
      expect(snapshots.last.pumpPurgeRequired, isTrue);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue(times: 10);
      expect(
        _statusReads(transport),
        hasLength(1),
        reason: 'repeated hint is bounded, no continuous reads',
      );

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await _pumpUntil(
        () => _statusReads(transport).length >= 2,
        'renewed hint status refresh',
      );
      await pumpEventQueue(times: 5);
      expect(_statusReads(transport), hasLength(2));
      expect(snapshots.last.pumpPurgeRequired, isTrue);
    });

    test('RECOVERY_AUTHORITATIVE_HINT_FENCES_OLDER_COMPLETION', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        queueStatus: false,
        settleStatus: false,
      );
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'connect status dispatch',
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isNull);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'authoritative Idle+26 publishes true at ingress',
      );

      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, cause: 0),
      );
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'older completion cannot replace authoritative hint',
      );
    });

    test('RECOVERY_AUTHORITATIVE_HINT_FENCES_OLDER_FAILURE', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        queueStatus: false,
        settleStatus: false,
      );
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'connect status dispatch',
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isTrue);

      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, flag: 2),
      );
      await pumpEventQueue(times: 10);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'older failure cannot replace authoritative hint',
      );
    });

    test('RECOVERY_OLDER_TRANSITION_FENCES_OLDER_COMPLETION', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(
        transport,
        queueStatus: false,
        settleStatus: false,
      );
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'connect status dispatch',
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, cause: 0),
      );
      await pumpEventQueue(times: 5);
      expect(snapshots.last.state.state, MachineState.pistonPurge);
      expect(
        snapshots.last.pumpPurgeRequired,
        isNull,
        reason: 'older completion cannot clobber newer transition',
      );
    });
  });

  group('status quarantine and drain', () {
    test('RECOVERY_STATUS_TIMEOUT_QUARANTINES_UNTIL_LATE_DRAIN', () async {
      final transport = _FakeAsyncSafeTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      Object? timeoutError;
      var timeoutDone = false;
      Object? quarantinedError;
      var quarantinedDone = false;
      PistonPurgeStatus? fresh;
      var freshDone = false;

      fakeAsync((async) {
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        async.flushMicrotasks();
        _emitSample(transport);
        async.flushMicrotasks();
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        transport.writes.clear();

        transport.dropNextMmrResponses = 1;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            timeoutDone = true;
          },
          onError: (Object error, StackTrace stack) {
            timeoutError = error;
            timeoutDone = true;
          },
        );
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).isNotEmpty) break;
        }
        expect(_statusReads(transport), hasLength(1));
        async.elapse(const Duration(seconds: 3));
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (timeoutDone) break;
        }
        expect(timeoutDone, isTrue);
        expect(timeoutError, isA<PistonPurgeStatusUnavailableException>());
        expect(timeoutError, isA<MmrTimeoutException>());
        expect(timeoutError, isA<PistonPurgeCommandTimeoutException>());
        expect(_statusReads(transport), hasLength(1));

        _emitSample(transport);
        async.flushMicrotasks();
        expect(
          snapshots.last.pumpPurgeRequired,
          isNull,
          reason: 'failed read keeps unknown',
        );

        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            quarantinedDone = true;
          },
          onError: (Object error, StackTrace stack) {
            quarantinedError = error;
            quarantinedDone = true;
          },
        );
        for (var i = 0; i < 100; i++) {
          async.flushMicrotasks();
          if (quarantinedDone) break;
        }
        expect(quarantinedDone, isTrue);
        expect(
          quarantinedError,
          isA<PistonPurgeStatusUnavailableException>().having(
            (e) => e.quarantined,
            'quarantined',
            isTrue,
          ),
          reason: 'AMBIGUOUS_STATUS_NO_SECOND_WIRE',
        );
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'AMBIGUOUS_STATUS_NO_SECOND_WIRE',
        );

        transport.emitNotification(
          Endpoint.readFromMMR,
          _statusFrame(requiredFlag: false, cause: 5),
        );
        for (var i = 0; i < 50; i++) {
          async.flushMicrotasks();
        }
        _emitSample(transport);
        async.flushMicrotasks();
        expect(
          snapshots.last.pumpPurgeRequired,
          isNull,
          reason: 'late reply is discarded, not applied',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: true, cause: 1, stage: 2),
        );
        bengle.readPistonPurgeStatus().then<void>(
          (status) {
            fresh = status;
            freshDone = true;
          },
          onError: (Object error, StackTrace stack) {
            freshDone = true;
          },
        );
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (freshDone) break;
        }
        expect(freshDone, isTrue);
        expect(fresh?.requiredFlag, isTrue);
        expect(_statusReads(transport), hasLength(2));
        _emitSample(transport);
        async.flushMicrotasks();
        expect(snapshots.last.pumpPurgeRequired, isTrue);
        sub.cancel();
      });
      await pumpEventQueue();
    });

    test('RECOVERY_STATUS_QUARANTINE_CLEARS_ON_RECONNECT', () async {
      final transport = _FakeAsyncSafeTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      transport.writes.clear();

      fakeAsync((async) {
        transport.dropNextMmrResponses = 1;
        Object? error;
        var done = false;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            done = true;
          },
          onError: (Object e, StackTrace stack) {
            error = e;
            done = true;
          },
        );
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).isNotEmpty) break;
        }
        async.elapse(const Duration(seconds: 3));
        for (var i = 0; i < 200; i++) {
          async.flushMicrotasks();
          if (done) break;
        }
        expect(error, isA<PistonPurgeStatusUnavailableException>());
      });

      await bengle.onDisconnect();
      transport.queueRead(
        Endpoint.stateInfo.uuid,
        Uint8List.fromList([0x02, 0x00]),
      );
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.writes.clear();
      await bengle.onConnect();
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'reconnect status refresh after quarantine',
      );
      await pumpEventQueue(times: 5);
      expect(bengle.pistonPurgeSupported, isTrue);
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      final status = await bengle.readPistonPurgeStatus();
      expect(status.requiredFlag, isTrue);
    });

    test('RECOVERY_PRE_DISPATCH_STALE_REQUEST_NO_QUARANTINE', () async {
      final transport = _HoldWriteGuardTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isFalse);
      transport.writes.clear();

      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextStatusGuard = true;
      Object? error;
      var done = false;
      bengle.readPistonPurgeStatus().then<void>(
        (_) {
          done = true;
        },
        onError: (Object e, StackTrace stack) {
          error = e;
          done = true;
        },
      );
      await transport.guardEntered!.future;

      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isTrue);
      expect(_statusReads(transport), isEmpty);

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.guardRelease!.complete();
      await _pumpUntil(() => done, 'pre-dispatch stale request settlement');
      expect(error, isA<PistonPurgeSessionChangedException>());
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'fresh hint refresh after stale pre-dispatch request',
      );
      await pumpEventQueue(times: 5);
      expect(_statusReads(transport), hasLength(1));
      expect(snapshots.last.pumpPurgeRequired, isTrue);

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      final fresh = await bengle.readPistonPurgeStatus();
      expect(fresh.requiredFlag, isTrue);
      expect(_statusReads(transport), hasLength(2));
      expect(snapshots.last.pumpPurgeRequired, isTrue);
    });
  });

  group('negotiation recovery audit fences', () {
    test('RECOVERY_BLE_RECOVERY_NOT_READY_BEFORE_BENGLE_INIT', () async {
      final transport = _RecoveringBengleHoldInitTransport()
        ..queueBengleConnect();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      final connecting = bengle.onConnect();
      await transport.initEntered.future;

      expect(bengle.pistonPurgeSupported, isFalse);
      transport.timeoutNextMmrWrite();
      final unrelated = bengle.setFanThreshhold(20);
      await _pumpUntil(
        () =>
            (transport.writesByAddress[MMRItem.appFeatureFlags.address] ?? [])
                .length >=
            2,
        'recovery renegotiation flag write while Bengle init incomplete',
      );
      await pumpEventQueue(times: 10);
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'recovery cannot mark purge ready before Bengle init finishes',
      );
      await expectLater(
        bengle.requestState(MachineState.pistonPurge),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );

      transport.initRelease.complete();
      await connecting;
      await unrelated;
      await pumpEventQueue(times: 10);
      expect(bengle.pistonPurgeSupported, isTrue);
    });

    test(
      'RECOVERY_BENGLE_PRESENCE_FALLBACK_NOT_ERASE_NEGOTIATED_BIT',
      () async {
        final transport = _HoldWriteGuardTransport();
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
        await bengle.onConnect();
        expect(bengle.pistonPurgeSupported, isFalse);
        expect(_flagWrites(transport).map(_flagWord), [1]);

        transport.emitConnectionState(ConnectionState.disconnected);
        await pumpEventQueue();
        transport.emitConnectionState(ConnectionState.connected);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: false),
        );
        transport.writes.clear();
        await bengle.onConnect();
        await _pumpUntil(
          () => _statusReads(transport).isNotEmpty,
          'replacement connect status refresh',
        );
        await pumpEventQueue(times: 5);
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(_flagWrites(transport).map(_flagWord), [5]);
      },
    );

    test('RECOVERY_BENGLE_LEGACY_FALLBACK_BOUND_TO_OLD_GENERATION', () async {
      final transport = _HoldWriteGuardTransport();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextFlagGuard = true;
      final connecting = bengle.onConnect();
      await transport.guardEntered!.future;

      await bengle.onDisconnect();
      transport.emitConnectionState(ConnectionState.connected);
      await pumpEventQueue();
      transport.guardRelease!.complete();
      Object? connectError;
      try {
        await connecting;
      } catch (error) {
        connectError = error;
      }
      await pumpEventQueue(times: 5);
      expect(_flagWrites(transport), isEmpty);
      expect(
        connectError,
        anyOf(isNull, isA<PistonPurgeSessionChangedException>()),
      );
    });
  });

  group('lead audit freshness and status fencing', () {
    test(
      'RECOVERY_RAW_AIR_PURGE_TRANSITION_INVALIDATES_AND_REFRESHES_AFTER_EXIT',
      () async {
        final transport = _HoldWriteGuardTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        final snapshots = <MachineSnapshot>[];
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        transport.writes.clear();

        transport
          ..guardEntered = Completer<void>()
          ..guardRelease = Completer<void>()
          ..holdNextStatusGuard = true;
        transport.emitNotification(Endpoint.stateInfo, [0x14, 0x00]);
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.state.state, MachineState.airPurge);
        expect(
          snapshots.last.pumpPurgeRequired,
          isNull,
          reason: 'entering raw airPurge invalidates stale clear synchronously',
        );
        expect(
          _statusReads(transport),
          isEmpty,
          reason: 'airPurge entry is not a purge status read or command',
        );
        expect(
          transport.writes.where(
            (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
          ),
          isEmpty,
          reason: 'raw airPurge ingress sends no command',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: true, cause: 1),
        );
        transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.state.state, MachineState.idle);
        expect(snapshots.last.state.substate, MachineSubstate.preparingForShot);
        await _pumpUntil(
          () => transport.guardEntered?.isCompleted ?? false,
          'airPurge exit status refresh even to masked Idle',
        );
        transport.guardRelease!.complete();
        await _pumpUntil(
          () => _statusReads(transport).isNotEmpty,
          'airPurge exit status read',
        );
        await pumpEventQueue(times: 5);
        expect(snapshots.last.pumpPurgeRequired, isTrue);
        expect(
          transport.writes.where(
            (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
          ),
          isEmpty,
          reason: 'airPurge observation never sends airPurge or pistonPurge',
        );
      },
    );

    test('RECOVERY_TRANSITION_INVALIDATION_WITHOUT_NEW_SAMPLE', () async {
      final transport = _HoldWriteGuardTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isFalse);
      transport.writes.clear();
      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextStatusGuard = true;
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
      await pumpEventQueue();
      expect(
        snapshots.last.pumpPurgeRequired,
        isNull,
        reason: 'transition invalidates cached clear without a new sample',
      );
      final fresh = await bengle.currentSnapshot.first;
      expect(
        fresh.pumpPurgeRequired,
        isNull,
        reason: 'fresh subscriber sees invalidated value',
      );
      await _pumpUntil(
        () => transport.guardEntered?.isCompleted ?? false,
        'transition status refresh queued',
      );
      transport.guardRelease!.complete();
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'transition status read',
      );
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'status progress publishes true without a new sample',
      );
    });

    test('RECOVERY_PERSISTENT_SUBSCRIBER_SEES_NULL_AND_CONFIRMATION_WITHOUT_NEW_SAMPLE', () async {
      final transport = _HoldWriteGuardTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      expect(snapshots.last.pumpPurgeRequired, isFalse);
      transport.writes.clear();
      transport
        ..guardEntered = Completer<void>()
        ..guardRelease = Completer<void>()
        ..holdNextStatusGuard = true;
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: false),
      );
      final reconnect = bengle.onConnect();
      await _pumpUntil(
        () => transport.guardEntered?.isCompleted ?? false,
        'recovery status refresh held',
      );
      expect(
        snapshots.last.pumpPurgeRequired,
        isNull,
        reason: 'persistent subscriber sees null on a fresh session without a new sample',
      );
      transport.guardRelease!.complete();
      await reconnect;
      await _pumpUntil(
        () => _statusReads(transport).isNotEmpty,
        'recovery status read',
      );
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isFalse,
        reason:
            'confirmed fresh clear publishes without a new sample after null',
      );
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      final status = await bengle.readPistonPurgeStatus();
      expect(status.requiredFlag, isTrue);
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isTrue);
    });

    test(
      'RECOVERY_DETAILED_STATUS_READ_REFUSES_OBSOLETE_TRANSITION_DATA',
      () async {
        final transport = _HoldAfterDispatchStatusTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        final snapshots = <MachineSnapshot>[];
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        transport.writes.clear();
        transport
          ..statusGuardEntered = Completer<void>()
          ..statusGuardRelease = Completer<void>()
          ..holdNextStatusAfterDispatch = true;
        Object? error;
        var firstDone = false;
        final first = bengle.readPistonPurgeStatus().then<void>(
          (_) {
            firstDone = true;
          },
          onError: (Object e, StackTrace stack) {
            error = e;
            firstDone = true;
          },
        );
        await _pumpUntil(
          () => transport.statusGuardEntered?.isCompleted ?? false,
          'status read dispatched before transition',
        );
        transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.pumpPurgeRequired, isNull);
        transport.queueMmrResponseRawSequence(BengleMmr.pumpPurgeStatus, [
          _statusPayload(requiredFlag: false, cause: 5, lastResult: 9),
          _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
          _statusPayload(requiredFlag: false, cause: 4, lastResult: 2),
        ]);
        transport.statusGuardRelease!.complete();
        await _pumpUntil(() => firstDone, 'stale detailed read settles');
        expect(
          error,
          isA<PistonPurgeSessionChangedException>(),
          reason: 'obsolete transition data is refused, not returned clear',
        );
        final fresh = await bengle.readPistonPurgeStatus();
        expect(fresh.requiredFlag, isFalse);
        expect(fresh.lastResult, anyOf(1, 2));
        expect(fresh.lastResult, isNot(9));
        await pumpEventQueue(times: 5);
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        await first;
      },
    );

    test('RECOVERY_MALFORMED_WRONG_ADDRESS_QUARANTINES_STATUS_READS', () async {
      final transport = _ScriptedStatusTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      transport.writes.clear();
      transport.nextStatusFrames.add(
        _statusFrame(
          address: MMRItem.appFeatureFlags.address,
          requiredFlag: false,
        ),
      );
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeProtocolException>()),
        reason: 'first malformed response is reported as protocol failure',
      );
      expect(_statusReads(transport), hasLength(1));
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(
          isA<PistonPurgeStatusUnavailableException>().having(
            (e) => e.quarantined,
            'quarantined',
            isTrue,
          ),
        ),
        reason: 'AMBIGUOUS_STATUS_NO_SECOND_WIRE',
      );
      expect(
        _statusReads(transport),
        hasLength(1),
        reason: 'AMBIGUOUS_STATUS_NO_SECOND_WIRE',
      );
      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, cause: 5),
      );
      await pumpEventQueue(times: 5);
      transport.nextStatusFrames.add(
        _statusFrame(requiredFlag: true, cause: 1),
      );
      final fresh = await bengle.readPistonPurgeStatus();
      expect(fresh.requiredFlag, isTrue);
      expect(fresh.cause, 1);
      expect(_statusReads(transport), hasLength(2));
    });

    test(
      'RECOVERY_MALFORMED_EXACT_ADDRESS_REPORTED_WITHOUT_QUARANTINE',
      () async {
        for (final malformed in [
          _rawStatusFrame(address: _statusAddress, length: 7),
          _statusFrame(requiredFlag: false, flag: 2),
        ]) {
          final transport = _ScriptedStatusTransport();
          final bengle = await _connectBengle(
            transport,
            statusPayload: _statusPayload(requiredFlag: false),
          );
          transport.writes.clear();
          transport.nextStatusFrames.add(malformed);
          await expectLater(
            bengle.readPistonPurgeStatus(),
            throwsA(isA<PistonPurgeProtocolException>()),
          );
          expect(_statusReads(transport), hasLength(1));
          transport.nextStatusFrames.add(
            _statusFrame(requiredFlag: true, cause: 1),
          );
          final fresh = await bengle.readPistonPurgeStatus();
          expect(
            fresh.requiredFlag,
            isTrue,
            reason: 'exact-address malformed frame does not quarantine',
          );
          expect(_statusReads(transport), hasLength(2));
        }
      },
    );

    test(
      'RECOVERY_STATUS_TIMEOUT_BEFORE_DISPATCH_SENDS_NO_STALE_READ',
      () async {
        final transport = _HoldStatusBeforeDispatchFakeAsyncTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();
        transport.writes.clear();
        Object? error;
        var done = false;
        PistonPurgeStatus? fresh;
        var freshDone = false;

        fakeAsync((async) {
          transport
            ..guardEntered = Completer<void>()
            ..guardRelease = Completer<void>()
            ..holdNextStatusGuard = true;
          bengle.readPistonPurgeStatus().then<void>(
            (_) {
              done = true;
            },
            onError: (Object e, StackTrace stack) {
              error = e;
              done = true;
            },
          );
          for (var i = 0; i < 200; i++) {
            async.flushMicrotasks();
            if (transport.guardEntered?.isCompleted ?? false) break;
          }
          expect(
            transport.guardEntered?.isCompleted ?? false,
            isTrue,
            reason: 'status read reached queued dispatch guard',
          );
          async.elapse(const Duration(seconds: 3));
          for (var i = 0; i < 200; i++) {
            async.flushMicrotasks();
            if (done) break;
          }
          expect(
            done,
            isTrue,
            reason: 'STATUS_DEADLINE_BOUNDS_PRE_DISPATCH_WAIT',
          );
          expect(
            error,
            isA<PistonPurgeStatusUnavailableException>().having(
              (e) => e.quarantined,
              'quarantined',
              isFalse,
            ),
            reason: 'EXPIRED_STATUS_NOT_QUARANTINED',
          );
          expect(
            _statusReads(transport),
            isEmpty,
            reason: 'EXPIRED_STATUS_ZERO_WIRE_BEFORE_RELEASE',
          );

          transport.queueMmrResponseRaw(
            BengleMmr.pumpPurgeStatus,
            _statusPayload(requiredFlag: true, cause: 1),
          );
          transport.guardRelease!.complete();
          for (var i = 0; i < 200; i++) {
            async.flushMicrotasks();
          }
          expect(
            _statusReads(transport),
            isEmpty,
            reason: 'EXPIRED_STATUS_NOT_SENT_AFTER_QUEUE_RELEASE',
          );
          bengle.readPistonPurgeStatus().then<void>(
            (status) {
              fresh = status;
              freshDone = true;
            },
            onError: (Object e, StackTrace stack) {
              freshDone = true;
            },
          );
          for (var i = 0; i < 200; i++) {
            async.flushMicrotasks();
            if (freshDone) break;
          }
          expect(freshDone, isTrue);
          expect(
            fresh?.requiredFlag,
            isTrue,
            reason: 'EXPIRED_STATUS_FRESH_CONTROL_READ',
          );
          expect(_statusReads(transport), hasLength(1));
        });
        await pumpEventQueue();
      },
    );

    test(
      'RECOVERY_STATUS_READ_DOES_NOT_CARRY_INTO_REPLACEMENT_SESSION',
      () async {
        final transport = FakeBleTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        await pumpEventQueue();
        transport.writes.clear();
        Object? secondError;
        PistonPurgeStatus? secondStatus;
        var secondDone = false;

        transport.dropNextMmrResponses = 1;
        final first = bengle.readPistonPurgeStatus().then<void>(
          (_) {},
          onError: (Object e, StackTrace st) {},
        );
        await _pumpUntil(
          () => _statusReads(transport).isNotEmpty,
          'session1 status dispatched',
        );
        expect(_statusReads(transport), hasLength(1));

        transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
        await pumpEventQueue();

        final second = bengle.readPistonPurgeStatus().then<void>(
          (status) {
            secondStatus = status;
            secondDone = true;
          },
          onError: (Object e, StackTrace st) {
            secondError = e;
            secondDone = true;
          },
        );
        await pumpEventQueue();

        await bengle.onDisconnect();
        transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
        transport.queueMmrResponseRawSequence(BengleMmr.pumpPurgeStatus, [
          _statusPayload(requiredFlag: true, cause: 1),
          _statusPayload(requiredFlag: true, cause: 4),
        ]);
        await bengle.onConnect();
        await _pumpUntil(
          () => secondDone,
          'pinned status read settles across replacement',
        );
        expect(
          secondError,
          isA<PistonPurgeSessionChangedException>(),
          reason: 'STATUS_READ_DOES_NOT_CARRY_INTO_REPLACEMENT_SESSION',
        );
        expect(secondStatus, isNull);
        expect(bengle.pistonPurgeSupported, isTrue);

        final fresh = await bengle.readPistonPurgeStatus();
        expect(fresh.cause, anyOf(1, 4));
        await first;
        await second;
        await pumpEventQueue(times: 5);
      },
    );

    test(
      'RECOVERY_PREQUEUED_ASYNC_MMR_EVENT_REJECTED_AFTER_DISPATCH',
      () async {
        final transport = _QueuedMmrBeforeDispatchTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        transport.writes.clear();
        transport.queuedStatusFrame = _statusFrame(
          requiredFlag: false,
          cause: 5,
          lastResult: 9,
        );
        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: true, cause: 1, lastResult: 2),
        );
        final status = await bengle.readPistonPurgeStatus();
        expect(
          status.requiredFlag,
          isTrue,
          reason: 'stale pre-dispatch async MMR event cannot qualify',
        );
        expect(status.cause, 1);
        expect(status.lastResult, 2);
      },
    );
  });

  group('panel remediation A1 D1 A5', () {
    test(
      'RECOVERY_COMBINED_FOREIGN_REPLY_HINT_QUARANTINES_BEFORE_SUCCESSOR',
      () async {
        final transport = _ForeignReplyWithHintTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        final snapshots = <MachineSnapshot>[];
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        transport.writes.clear();

        transport.nextForeignStatusReply = _statusFrame(
          requiredFlag: false,
          cause: 5,
          address: MMRItem.appFeatureFlags.address,
        );
        transport.nextHintState = [0x02, 26];
        PistonPurgeStatus? status;
        Object? error;
        var done = false;
        final read = bengle.readPistonPurgeStatus().then<void>(
          (value) {
            status = value;
            done = true;
          },
          onError: (Object e, StackTrace st) {
            error = e;
            done = true;
          },
        );
        await _pumpUntil(() => done, 'combined foreign reply settlement');
        await read;
        expect(
          error,
          isA<PistonPurgeProtocolException>(),
          reason: 'COMBINED_A1_FOREIGN_REPLY_NOT_MASKED',
        );
        expect(status, isNull);
        expect(
          snapshots.last.pumpPurgeRequired,
          isTrue,
          reason: 'COMBINED_A1_HINT_TRUE_PRESERVED',
        );
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'COMBINED_A1_SINGLE_WIRE',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: false, cause: 5),
        );
        Object? quarantinedError;
        var secondDone = false;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            secondDone = true;
          },
          onError: (Object e, StackTrace st) {
            quarantinedError = e;
            secondDone = true;
          },
        );
        await _pumpUntil(() => secondDone, 'quarantined status refusal');
        expect(
          quarantinedError,
          isA<PistonPurgeStatusUnavailableException>().having(
            (e) => e.quarantined,
            'quarantined',
            isTrue,
          ),
          reason: 'COMBINED_A1_QUARANTINE_BEFORE_SUCCESSOR',
        );
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'COMBINED_A1_NO_SECOND_WIRE_UNTIL_DRAIN',
        );

        transport.queueMmrResponseInt(MMRItem.fanThreshold, 22);
        expect(
          await bengle.getFanThreshhold(),
          22,
          reason: 'COMBINED_A1_UNRELATED_MMR_NOT_BLOCKED',
        );
        await bengle.requestState(MachineState.idle);
        expect(_requestedStateBytes(transport), [
          De1StateEnum.idle.hexValue,
        ], reason: 'COMBINED_A1_STOP_NOT_BLOCKED');
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'COMBINED_A1_NO_SECOND_WIRE_BEFORE_DRAIN',
        );

        transport.emitNotification(
          Endpoint.readFromMMR,
          _statusFrame(requiredFlag: false, cause: 0),
        );
        await pumpEventQueue(times: 5);
        _emitSample(transport);
        await pumpEventQueue();
        expect(
          snapshots.last.pumpPurgeRequired,
          isTrue,
          reason: 'COMBINED_A1_DRAINED_LATE_CLEAR_NOT_APPLIED',
        );
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'COMBINED_A1_DRAIN_NO_AUTOMATIC_WIRE',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
        );
        final fresh = await bengle.readPistonPurgeStatus();
        expect(
          fresh.requiredFlag,
          isFalse,
          reason: 'COMBINED_A1_FRESH_CLEAR_CONTROL',
        );
        expect(
          _statusReads(transport),
          hasLength(2),
          reason: 'COMBINED_A1_FRESH_CLEAR_SINGLE_WIRE',
        );
        await pumpEventQueue(times: 5);
        expect(
          snapshots.last.pumpPurgeRequired,
          isFalse,
          reason: 'COMBINED_A1_FRESH_CLEAR_PUBLISHED',
        );
      },
    );

    test(
      'RECOVERY_DUPLICATE_HINT_KEEPS_VALID_TRUE_STATUS_SINGLE_WIRE',
      () async {
        final transport = _DeferredStatusTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        final snapshots = <MachineSnapshot>[];
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: true, cause: 1),
        );
        transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
        _emitSample(transport);
        await _pumpUntil(
          () => _statusReads(transport).length >= 2,
          'initial authoritative hint refresh',
        );
        await pumpEventQueue(times: 5);
        expect(snapshots.last.pumpPurgeRequired, isTrue);
        final readsBefore = _statusReads(transport).length;

        transport.deferNextStatusRead = true;
        PistonPurgeStatus? status;
        Object? error;
        var done = false;
        final read = bengle.readPistonPurgeStatus().then<void>(
          (value) {
            status = value;
            done = true;
          },
          onError: (Object e, StackTrace st) {
            error = e;
            done = true;
          },
        );
        await _pumpUntil(
          () => _statusReads(transport).length == readsBefore + 1,
          'explicit status dispatched before duplicate hint',
        );
        transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
        _emitSample(transport);
        await pumpEventQueue();
        transport.emitNotification(
          Endpoint.readFromMMR,
          _statusFrame(requiredFlag: true, cause: 1),
        );
        await _pumpUntil(() => done, 'valid true status settlement');
        await read;
        expect(
          error,
          isNull,
          reason: 'DUPLICATE_HINT_VALID_TRUE_STATUS_SINGLE_WIRE',
        );
        expect(
          status?.requiredFlag,
          isTrue,
          reason: 'DUPLICATE_HINT_VALID_TRUE_STATUS_SINGLE_WIRE',
        );
        expect(
          _statusReads(transport).length,
          readsBefore + 1,
          reason: 'DUPLICATE_HINT_VALID_TRUE_STATUS_SINGLE_WIRE',
        );
        await pumpEventQueue(times: 5);
        expect(snapshots.last.pumpPurgeRequired, isTrue);
      },
    );

    test('RECOVERY_DUPLICATE_HINT_DELAYED_FALSE_PRESERVES_TRUE', () async {
      final transport = _DeferredStatusTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await _pumpUntil(
        () => _statusReads(transport).length >= 2,
        'initial hint for delayed false',
      );
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isTrue);
      final readsBefore = _statusReads(transport).length;

      transport.deferNextStatusRead = true;
      Object? error;
      var done = false;
      bengle.readPistonPurgeStatus().then<void>(
        (_) {
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          done = true;
        },
      );
      await _pumpUntil(
        () => _statusReads(transport).length == readsBefore + 1,
        'pending status before duplicate hint false',
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, cause: 5),
      );
      await _pumpUntil(() => done, 'delayed false settlement');
      expect(error, isNotNull, reason: 'DUPLICATE_HINT_DELAYED_FALSE_FENCED');
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'DUPLICATE_HINT_DELAYED_FALSE_PRESERVES_TRUE',
      );
      expect(
        _statusReads(transport).length,
        readsBefore + 1,
        reason: 'DUPLICATE_HINT_DELAYED_FALSE_SINGLE_WIRE',
      );
    });

    test('RECOVERY_DUPLICATE_HINT_DELAYED_ERROR_PRESERVES_TRUE', () async {
      final transport = _DeferredStatusTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await _pumpUntil(
        () => _statusReads(transport).length >= 2,
        'initial hint for delayed error',
      );
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isTrue);
      final readsBefore = _statusReads(transport).length;

      transport.deferNextStatusRead = true;
      Object? error;
      var done = false;
      bengle.readPistonPurgeStatus().then<void>(
        (_) {
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          done = true;
        },
      );
      await _pumpUntil(
        () => _statusReads(transport).length == readsBefore + 1,
        'pending status before duplicate hint error',
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, flag: 2),
      );
      await _pumpUntil(() => done, 'delayed error settlement');
      expect(error, isNotNull, reason: 'DUPLICATE_HINT_DELAYED_ERROR_FENCED');
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isTrue,
        reason: 'DUPLICATE_HINT_DELAYED_ERROR_PRESERVES_TRUE',
      );
      expect(
        _statusReads(transport).length,
        readsBefore + 1,
        reason: 'DUPLICATE_HINT_DELAYED_ERROR_SINGLE_WIRE',
      );
    });

    test('RECOVERY_DUPLICATE_HINT_FRESH_CLEAR_CONTROL', () async {
      final transport = _DeferredStatusTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();

      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: true, cause: 1),
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await _pumpUntil(
        () => _statusReads(transport).length >= 2,
        'initial hint for later clear',
      );
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isTrue);
      final readsBefore = _statusReads(transport).length;

      transport.deferNextStatusRead = true;
      var done = false;
      bengle.readPistonPurgeStatus().then<void>(
        (_) {
          done = true;
        },
        onError: (Object e, StackTrace st) {
          done = true;
        },
      );
      await _pumpUntil(
        () => _statusReads(transport).length == readsBefore + 1,
        'pending status before fresh clear control',
      );
      transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.emitNotification(
        Endpoint.readFromMMR,
        _statusFrame(requiredFlag: false, cause: 5),
      );
      await _pumpUntil(() => done, 'stale false before fresh clear');
      await pumpEventQueue(times: 5);
      expect(snapshots.last.pumpPurgeRequired, isTrue);

      transport.emitNotification(Endpoint.stateInfo, [0x02, 0]);
      _emitSample(transport);
      await pumpEventQueue();
      transport.queueMmrResponseRaw(
        BengleMmr.pumpPurgeStatus,
        _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
      );
      final fresh = await bengle.readPistonPurgeStatus();
      expect(
        fresh.requiredFlag,
        isFalse,
        reason: 'DUPLICATE_HINT_FRESH_CLEAR_CONTROL',
      );
      await pumpEventQueue(times: 5);
      expect(
        snapshots.last.pumpPurgeRequired,
        isFalse,
        reason: 'DUPLICATE_HINT_FRESH_CLEAR_CONTROL',
      );
    });

    test('RECOVERY_STATUS_GATE_WAIT_BOUNDED_NO_WIRE_NO_QUARANTINE', () async {
      final transport = _HeldGateFakeAsyncTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      final snapshots = <MachineSnapshot>[];
      final sub = bengle.currentSnapshot.listen(snapshots.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      _emitSample(transport);
      await pumpEventQueue();
      PistonPurgeStatus? fresh;
      Object? freshError;
      var freshDone = false;

      fakeAsync((async) {
        transport.writes.clear();
        transport
          ..heldReadAddress = MMRItem.fanThreshold.address
          ..heldEntered = Completer<void>()
          ..heldRelease = Completer<void>()
          ..holdOnce = true;
        transport.queueMmrResponseInt(MMRItem.fanThreshold, 22);
        Object? fanError;
        var fanDone = false;
        bengle.getFanThreshhold().then<void>(
          (_) {
            fanDone = true;
          },
          onError: (Object e, StackTrace st) {
            fanError = e;
            fanDone = true;
          },
        );
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
          if (transport.heldEntered!.isCompleted) break;
        }
        expect(
          transport.heldEntered!.isCompleted,
          isTrue,
          reason: 'STATUS_GATE_HELD_FAN_READ_ENTERED',
        );

        final statusReadsBefore = _statusReads(transport).length;
        Object? error;
        var done = false;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            done = true;
          },
          onError: (Object e, StackTrace st) {
            error = e;
            done = true;
          },
        );
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(
          _statusReads(transport).length,
          statusReadsBefore,
          reason: 'STATUS_GATE_HELD_ZERO_PREMATURE_WIRE',
        );
        async.elapse(const Duration(milliseconds: 1500));
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(
          done,
          isFalse,
          reason: 'STATUS_GATE_BOUNDED_BEFORE_TOTAL_DEADLINE',
        );
        async.elapse(const Duration(milliseconds: 600));
        for (var i = 0; i < 400; i++) {
          async.flushMicrotasks();
          if (done) break;
        }
        expect(done, isTrue, reason: 'STATUS_GATE_TIMEOUT_BOUNDED_FF');
        expect(
          error,
          isA<PistonPurgeStatusUnavailableException>().having(
            (e) => e.quarantined,
            'quarantined',
            isFalse,
          ),
          reason: 'STATUS_GATE_TIMEOUT_NO_QUARANTINE',
        );
        expect(
          _statusReads(transport).length,
          statusReadsBefore,
          reason: 'STATUS_GATE_EXPIRED_ZERO_WIRE',
        );

        transport.heldRelease!.complete();
        for (var i = 0; i < 400; i++) {
          async.flushMicrotasks();
          if (fanDone) break;
        }
        expect(fanDone, isTrue, reason: 'GATE_HOLD_RELEASED_CONTROL');
        expect(fanError, isNull);
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(
          _statusReads(transport).length,
          statusReadsBefore,
          reason: 'STATUS_GATE_RELEASE_NO_DELAYED_WIRE',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: true, cause: 1),
        );
        bengle.readPistonPurgeStatus().then<void>(
          (value) {
            fresh = value;
            freshDone = true;
          },
          onError: (Object e, StackTrace st) {
            freshError = e;
            freshDone = true;
          },
        );
        for (var i = 0; i < 400; i++) {
          async.flushMicrotasks();
          if (freshDone) break;
        }
        expect(freshDone, isTrue, reason: 'STATUS_GATE_FRESH_CONTROL_DONE');
        expect(
          fresh?.requiredFlag,
          isTrue,
          reason: 'STATUS_GATE_FRESH_CONTROL_SUCCESS',
        );
        expect(
          _statusReads(transport).length,
          statusReadsBefore + 1,
          reason: 'STATUS_GATE_FRESH_CONTROL_SINGLE_WIRE',
        );
        sub.cancel();
      });
      await pumpEventQueue();
      expect(freshError, isNull);
    });

    test('RECOVERY_STATUS_GATE_SINGLE_DEADLINE_BUDGET', () async {
      final transport = _HeldGateFakeAsyncTransport();
      final bengle = await _connectBengle(
        transport,
        statusPayload: _statusPayload(requiredFlag: false),
      );
      await pumpEventQueue();

      fakeAsync((async) {
        transport.writes.clear();
        transport
          ..heldReadAddress = MMRItem.fanThreshold.address
          ..heldEntered = Completer<void>()
          ..heldRelease = Completer<void>()
          ..holdOnce = true;
        transport.queueMmrResponseInt(MMRItem.fanThreshold, 22);
        var fanDone = false;
        bengle.getFanThreshhold().then<void>(
          (_) {
            fanDone = true;
          },
          onError: (Object e, StackTrace st) {
            fanDone = true;
          },
        );
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
          if (transport.heldEntered!.isCompleted) break;
        }
        expect(
          transport.heldEntered!.isCompleted,
          isTrue,
          reason: 'SINGLE_DEADLINE_FAN_HELD',
        );
        final statusReadsBefore = _statusReads(transport).length;
        PistonPurgeStatus? result;
        Object? error;
        var done = false;
        bengle.readPistonPurgeStatus().then<void>(
          (value) {
            result = value;
            done = true;
          },
          onError: (Object e, StackTrace st) {
            error = e;
            done = true;
          },
        );
        async.elapse(const Duration(seconds: 1));
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(
          done,
          isFalse,
          reason: 'SINGLE_DEADLINE_STILL_WAITING_AT_ONE_SECOND',
        );
        transport.heldRelease!.complete();
        for (var i = 0; i < 500; i++) {
          async.flushMicrotasks();
          if (_statusReads(transport).length > statusReadsBefore) break;
        }
        expect(
          _statusReads(transport).length,
          statusReadsBefore + 1,
          reason: 'SINGLE_DEADLINE_RELEASED_STATUS_SENT',
        );
        expect(fanDone, isTrue, reason: 'SINGLE_DEADLINE_FAN_RELEASED');
        async.elapse(const Duration(milliseconds: 1100));
        for (var i = 0; i < 500; i++) {
          async.flushMicrotasks();
          if (done) break;
        }
        expect(done, isTrue, reason: 'STATUS_GATE_SINGLE_DEADLINE_TOTAL');
        expect(
          error,
          isA<PistonPurgeStatusUnavailableException>(),
          reason: 'STATUS_GATE_SINGLE_DEADLINE_TIMEOUT',
        );
        expect(result, isNull);
        expect(
          _statusReads(transport).length,
          statusReadsBefore + 1,
          reason: 'STATUS_GATE_SINGLE_DEADLINE_SINGLE_WIRE',
        );
      });
      await pumpEventQueue();
    });
  });

  group('panel remediation 2 status freshness and attribution', () {
    for (final (label, transitionBytes, expectedState) in [
      ('PURGE', [0x17, 0x01], MachineState.pistonPurge),
      ('AIRPURGE', [0x14, 0x00], MachineState.airPurge),
    ]) {
      test(
        'RECOVERY_QUARANTINE_AFTER_${label}_TRANSITION_PUBLISHES_NULL',
        () async {
          final transport = _PendingStatusFakeAsyncTransport();
          final bengle = await _connectBengle(
            transport,
            statusPayload: _statusPayload(requiredFlag: true, cause: 1),
          );
          final snapshots = <MachineSnapshot>[];
          Object? readError;
          var readDone = false;
          Object? followUpError;
          var followUpDone = false;
          PistonPurgeStatus? fresh;
          var freshDone = false;

          fakeAsync((async) {
            final sub = bengle.currentSnapshot.listen(snapshots.add);
            async.flushMicrotasks();
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.pumpPurgeRequired,
              isTrue,
              reason: '${label}_START_TRUE',
            );
            transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.state.substate,
              MachineSubstate.preparingForShot,
            );
            expect(
              snapshots.last.pumpPurgeRequired,
              isTrue,
              reason: '${label}_MASKED_TRUE',
            );
            transport.writes.clear();
            transport
              ..holdNextStatusRead = true
              ..heldStatusEntered = Completer<void>();
            bengle.readPistonPurgeStatus().then<void>(
              (_) {
                readDone = true;
              },
              onError: (Object error, StackTrace stack) {
                readError = error;
                readDone = true;
              },
            );
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (transport.heldStatusEntered!.isCompleted) break;
            }
            expect(
              transport.heldStatusEntered!.isCompleted,
              isTrue,
              reason: '${label}_STATUS_A_DISPATCHED',
            );
            expect(_statusReads(transport), hasLength(1));

            transport.emitNotification(Endpoint.stateInfo, transitionBytes);
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.state.state,
              expectedState,
              reason: '${label}_TRANSITION_STATE',
            );
            expect(
              snapshots.last.pumpPurgeRequired,
              isTrue,
              reason: '${label}_TRANSITION_KEEPS_TRUE',
            );
            async.elapse(const Duration(seconds: 3));
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (readDone) break;
            }
            expect(readDone, isTrue, reason: '${label}_A_SETTLED');
            expect(
              readError,
              isA<PistonPurgeStatusUnavailableException>(),
              reason: '${label}_A_UNAVAILABLE',
            );
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.pumpPurgeRequired,
              isNull,
              reason: '${label}_QUARANTINE_PUBLISHES_NULL',
            );
            expect(snapshots.last.state.state, expectedState);
            expect(
              _statusReads(transport),
              hasLength(1),
              reason: '${label}_NO_AUTOMATIC_REFRESH',
            );
            expect(
              _requestedStateBytes(transport),
              isEmpty,
              reason: '${label}_NO_AUTOMATIC_ACTION',
            );

            bengle.readPistonPurgeStatus().then<void>(
              (_) {
                followUpDone = true;
              },
              onError: (Object error, StackTrace stack) {
                followUpError = error;
                followUpDone = true;
              },
            );
            for (var i = 0; i < 100; i++) {
              async.flushMicrotasks();
              if (followUpDone) break;
            }
            expect(followUpDone, isTrue);
            expect(
              followUpError,
              isA<PistonPurgeStatusUnavailableException>().having(
                (e) => e.quarantined,
                'quarantined',
                isTrue,
              ),
              reason: '${label}_QUARANTINED',
            );
            expect(
              _statusReads(transport),
              hasLength(1),
              reason: '${label}_QUARANTINE_NO_SECOND_WIRE',
            );

            transport.emitNotification(
              Endpoint.readFromMMR,
              _statusFrame(requiredFlag: false, cause: 5),
            );
            for (var i = 0; i < 50; i++) {
              async.flushMicrotasks();
            }
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.pumpPurgeRequired,
              isNull,
              reason: '${label}_DRAIN_NO_APPLY',
            );

            transport.queueMmrResponseRaw(
              BengleMmr.pumpPurgeStatus,
              _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
            );
            bengle.readPistonPurgeStatus().then<void>(
              (status) {
                fresh = status;
                freshDone = true;
              },
              onError: (Object error, StackTrace stack) {
                freshDone = true;
              },
            );
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (freshDone) break;
            }
            expect(freshDone, isTrue);
            expect(fresh?.requiredFlag, isFalse);
            expect(
              _statusReads(transport),
              hasLength(2),
              reason: '${label}_FRESH_SINGLE_WIRE',
            );
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.pumpPurgeRequired,
              isFalse,
              reason: '${label}_FRESH_PUBLISHED',
            );
            sub.cancel();
          });
          await pumpEventQueue();
        },
      );

      test(
        'RECOVERY_QUARANTINE_AFTER_${label}_FOREIGN_REPLY_PUBLISHES_NULL',
        () async {
          final transport = _PendingStatusFakeAsyncTransport();
          final bengle = await _connectBengle(
            transport,
            statusPayload: _statusPayload(requiredFlag: true, cause: 1),
          );
          final snapshots = <MachineSnapshot>[];
          Object? readError;
          var readDone = false;
          PistonPurgeStatus? fresh;
          var freshDone = false;

          fakeAsync((async) {
            final sub = bengle.currentSnapshot.listen(snapshots.add);
            async.flushMicrotasks();
            _emitSample(transport);
            async.flushMicrotasks();
            expect(snapshots.last.pumpPurgeRequired, isTrue);
            transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
            _emitSample(transport);
            async.flushMicrotasks();
            expect(snapshots.last.pumpPurgeRequired, isTrue);
            transport.writes.clear();
            transport
              ..holdNextStatusRead = true
              ..heldStatusEntered = Completer<void>();
            bengle.readPistonPurgeStatus().then<void>(
              (_) {
                readDone = true;
              },
              onError: (Object error, StackTrace stack) {
                readError = error;
                readDone = true;
              },
            );
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (transport.heldStatusEntered!.isCompleted) break;
            }
            expect(transport.heldStatusEntered!.isCompleted, isTrue);
            transport.emitNotification(Endpoint.stateInfo, transitionBytes);
            _emitSample(transport);
            async.flushMicrotasks();
            expect(snapshots.last.state.state, expectedState);
            expect(snapshots.last.pumpPurgeRequired, isTrue);

            transport.emitNotification(
              Endpoint.readFromMMR,
              _statusFrame(
                requiredFlag: false,
                cause: 5,
                address: MMRItem.appFeatureFlags.address,
              ),
            );
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (readDone) break;
            }
            expect(readDone, isTrue);
            expect(
              readError,
              isA<PistonPurgeProtocolException>(),
              reason: '${label}_FOREIGN_MALFORMED_UNCHANGED',
            );
            _emitSample(transport);
            async.flushMicrotasks();
            expect(
              snapshots.last.pumpPurgeRequired,
              isNull,
              reason: '${label}_FOREIGN_QUARANTINE_PUBLISHES_NULL',
            );
            expect(
              _statusReads(transport),
              hasLength(1),
              reason: '${label}_FOREIGN_NO_AUTOMATIC_REFRESH',
            );
            expect(_requestedStateBytes(transport), isEmpty);

            transport.emitNotification(
              Endpoint.readFromMMR,
              _statusFrame(requiredFlag: false, cause: 5),
            );
            for (var i = 0; i < 50; i++) {
              async.flushMicrotasks();
            }
            transport.queueMmrResponseRaw(
              BengleMmr.pumpPurgeStatus,
              _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
            );
            bengle.readPistonPurgeStatus().then<void>(
              (status) {
                fresh = status;
                freshDone = true;
              },
              onError: (Object error, StackTrace stack) {
                freshDone = true;
              },
            );
            for (var i = 0; i < 300; i++) {
              async.flushMicrotasks();
              if (freshDone) break;
            }
            expect(freshDone, isTrue);
            expect(fresh?.requiredFlag, isFalse);
            expect(_statusReads(transport), hasLength(2));
            sub.cancel();
          });
          await pumpEventQueue();
        },
      );
    }

    test(
      'RECOVERY_QUARANTINE_AFTER_TRANSITION_KEEPS_NEWER_HINT_TRUE',
      () async {
        final transport = _PendingStatusFakeAsyncTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: true, cause: 1),
        );
        final snapshots = <MachineSnapshot>[];
        Object? readError;
        var readDone = false;
        Object? quarantinedError;
        var quarantinedDone = false;

        fakeAsync((async) {
          final sub = bengle.currentSnapshot.listen(snapshots.add);
          async.flushMicrotasks();
          _emitSample(transport);
          async.flushMicrotasks();
          expect(snapshots.last.pumpPurgeRequired, isTrue);
          transport.emitNotification(Endpoint.stateInfo, [0x02, 0x01]);
          _emitSample(transport);
          async.flushMicrotasks();
          expect(snapshots.last.pumpPurgeRequired, isTrue);
          transport.writes.clear();
          transport
            ..holdNextStatusRead = true
            ..heldStatusEntered = Completer<void>();
          bengle.readPistonPurgeStatus().then<void>(
            (_) {
              readDone = true;
            },
            onError: (Object error, StackTrace stack) {
              readError = error;
              readDone = true;
            },
          );
          for (var i = 0; i < 300; i++) {
            async.flushMicrotasks();
            if (transport.heldStatusEntered!.isCompleted) break;
          }
          expect(transport.heldStatusEntered!.isCompleted, isTrue);
          transport.emitNotification(Endpoint.stateInfo, [0x17, 0x01]);
          _emitSample(transport);
          async.flushMicrotasks();
          transport.emitNotification(Endpoint.stateInfo, [0x02, 26]);
          _emitSample(transport);
          async.flushMicrotasks();
          expect(
            snapshots.last.pumpPurgeRequired,
            isTrue,
            reason: 'NEW_HINT_PUBLISHES_TRUE',
          );
          async.elapse(const Duration(seconds: 3));
          for (var i = 0; i < 300; i++) {
            async.flushMicrotasks();
            if (readDone) break;
          }
          expect(readDone, isTrue);
          expect(readError, isA<PistonPurgeStatusUnavailableException>());
          _emitSample(transport);
          async.flushMicrotasks();
          expect(
            snapshots.last.pumpPurgeRequired,
            isTrue,
            reason: 'NEW_HINT_PROTECTS_TRUE_ON_QUARANTINE',
          );
          expect(_statusReads(transport), hasLength(1));
          expect(_requestedStateBytes(transport), isEmpty);

          bengle.readPistonPurgeStatus().then<void>(
            (_) {
              quarantinedDone = true;
            },
            onError: (Object error, StackTrace stack) {
              quarantinedError = error;
              quarantinedDone = true;
            },
          );
          for (var i = 0; i < 100; i++) {
            async.flushMicrotasks();
            if (quarantinedDone) break;
          }
          expect(quarantinedDone, isTrue);
          expect(
            quarantinedError,
            isA<PistonPurgeStatusUnavailableException>().having(
              (e) => e.quarantined,
              'quarantined',
              isTrue,
            ),
            reason: 'NEW_HINT_QUARANTINE_STILL_BLOCKS_FRESH_READ',
          );
          expect(_statusReads(transport), hasLength(1));

          transport.emitNotification(
            Endpoint.readFromMMR,
            _statusFrame(requiredFlag: false, cause: 5),
          );
          for (var i = 0; i < 50; i++) {
            async.flushMicrotasks();
          }
          _emitSample(transport);
          async.flushMicrotasks();
          expect(
            snapshots.last.pumpPurgeRequired,
            isTrue,
            reason: 'NEW_HINT_DRAIN_DOES_NOT_CLEAR_TRUE',
          );
          sub.cancel();
        });
        await pumpEventQueue();
      },
    );

    test(
      'RECOVERY_ACK_ERROR_OBSERVED_MATCHING_REPLY_ALLOWS_FRESH_READ',
      () async {
        final transport = _AckErrorStatusTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: false),
        );
        final snapshots = <MachineSnapshot>[];
        final sub = bengle.currentSnapshot.listen(snapshots.add);
        addTearDown(sub.cancel);
        await pumpEventQueue();
        _emitSample(transport);
        await pumpEventQueue();
        expect(snapshots.last.pumpPurgeRequired, isFalse);
        transport.writes.clear();

        transport.armAckError = true;
        Object? error;
        var done = false;
        final read = bengle.readPistonPurgeStatus().then<void>(
          (_) {
            done = true;
          },
          onError: (Object e, StackTrace stack) {
            error = e;
            done = true;
          },
        );
        await _pumpUntil(() => done, 'ack error status settlement');
        await read;
        expect(
          error,
          isA<PistonPurgeStatusUnavailableException>(),
          reason: 'ACK_ERROR_UNAVAILABLE_UNCHANGED',
        );
        expect(_statusReads(transport), hasLength(1));
        await pumpEventQueue(times: 5);
        expect(
          snapshots.last.pumpPurgeRequired,
          isNull,
          reason: 'ACK_ERROR_DISCARDED_MATCHING_NOT_APPLIED',
        );

        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
        );
        final fresh = await bengle.readPistonPurgeStatus();
        expect(
          fresh.requiredFlag,
          isFalse,
          reason: 'ACK_ERROR_MATCHING_OBSERVED_FRESH_READ',
        );
        expect(fresh.cause, 4);
        expect(
          _statusReads(transport),
          hasLength(2),
          reason: 'ACK_ERROR_FRESH_SINGLE_WIRE_NO_SECOND_DRAIN',
        );
        await pumpEventQueue(times: 5);
        expect(snapshots.last.pumpPurgeRequired, isFalse);
      },
    );

    test(
      'RECOVERY_PRE_DISPATCH_MATCHING_REPLY_NOT_ATTRIBUTED_TO_STATUS',
      () async {
        final transport = _PreDispatchForeignStatusTransport();
        final bengle = await _connectBengle(
          transport,
          statusPayload: _statusPayload(requiredFlag: true, cause: 1),
        );
        await pumpEventQueue();
        transport.writes.clear();
        transport.armPreDispatch = true;

        Object? error;
        var done = false;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            done = true;
          },
          onError: (Object e, StackTrace stack) {
            error = e;
            done = true;
          },
        );
        await _pumpUntil(() => done, 'pre-dispatch foreign settlement');
        expect(
          error,
          isA<PistonPurgeProtocolException>(),
          reason: 'PREDISPATCH_FOREIGN_MALFORMED_UNCHANGED',
        );
        expect(_statusReads(transport), hasLength(1));

        Object? secondError;
        var secondDone = false;
        bengle.readPistonPurgeStatus().then<void>(
          (_) {
            secondDone = true;
          },
          onError: (Object e, StackTrace stack) {
            secondError = e;
            secondDone = true;
          },
        );
        await _pumpUntil(() => secondDone, 'pre-dispatch quarantine refusal');
        expect(
          secondError,
          isA<PistonPurgeStatusUnavailableException>().having(
            (e) => e.quarantined,
            'quarantined',
            isTrue,
          ),
          reason: 'PREDISPATCH_MATCHING_NOT_ATTRIBUTED_QUARANTINES',
        );
        expect(
          _statusReads(transport),
          hasLength(1),
          reason: 'PREDISPATCH_QUARANTINE_NO_SECOND_WIRE',
        );

        transport.emitNotification(
          Endpoint.readFromMMR,
          _statusFrame(requiredFlag: false, cause: 5),
        );
        await pumpEventQueue(times: 5);
        transport.queueMmrResponseRaw(
          BengleMmr.pumpPurgeStatus,
          _statusPayload(requiredFlag: false, cause: 4, lastResult: 1),
        );
        final fresh = await bengle.readPistonPurgeStatus();
        expect(fresh.requiredFlag, isFalse);
        expect(_statusReads(transport), hasLength(2));
      },
    );
  });
}
