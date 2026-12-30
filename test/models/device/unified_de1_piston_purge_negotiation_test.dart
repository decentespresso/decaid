import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/pump_shaping.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle.dart';
import 'package:reaprime/src/models/device/impl/bengle/bengle_mmr.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/piston_purge.dart';
import 'package:reaprime/src/models/device/transport/ble_timeout_exception.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/recovering_firmware_transport.dart';

const int _featureCapsAddress = 0x00803970;
const int _statusAddress = 0x00803994;
const int _curveShaperLatchedAddress = 0x00803974;

int _mmrAddress(FakeBleWrite write) =>
    (write.data[1] << 16) | (write.data[2] << 8) | write.data[3];

int _mmrAddressOf(Uint8List data) => (data[1] << 16) | (data[2] << 8) | data[3];

List<FakeBleWrite> _mmrReads(FakeBleTransport transport) => transport.writes
    .where((w) => w.characteristicUUID == Endpoint.readFromMMR.uuid)
    .toList();

List<FakeBleWrite> _mmrWrites(FakeBleTransport transport) => transport.writes
    .where((w) => w.characteristicUUID == Endpoint.writeToMMR.uuid)
    .toList();

int _writeValue(FakeBleWrite write) =>
    ByteData.sublistView(write.data, 4, 8).getUint32(0, Endian.little);

List<int> _frame(
  int address,
  List<int> payload, {
  int header = 0x04,
  int length = 20,
}) {
  final bytes = Uint8List(length);
  if (length > 0) bytes[0] = header;
  if (length > 1) bytes[1] = (address >> 16) & 0xFF;
  if (length > 2) bytes[2] = (address >> 8) & 0xFF;
  if (length > 3) bytes[3] = address & 0xFF;
  for (var i = 0; i < payload.length && 4 + i < length; i++) {
    bytes[4 + i] = payload[i] & 0xFF;
  }
  return bytes.toList();
}

List<int> _capsFrame(int mask, {int header = 0x04, int length = 20}) => _frame(
  _featureCapsAddress,
  [mask & 0xFF, (mask >> 8) & 0xFF, (mask >> 16) & 0xFF, (mask >> 24) & 0xFF],
  header: header,
  length: length,
);

List<int> _statusFrame({
  int requiredFlag = 0,
  int cause = 0,
  int stage = 0,
  int lastResult = 0,
  int address = _statusAddress,
  int header = 0x04,
  int length = 20,
}) => _frame(
  address,
  [requiredFlag, cause, stage, lastResult],
  header: header,
  length: length,
);

class _ScriptedBleTransport extends FakeBleTransport {
  bool Function(Uint8List request)? onMmrRead;
  bool Function(Uint8List request)? onMmrWrite;

  int? holdWriteAddress;
  Completer<void>? holdWriteDispatched;
  Completer<void>? holdWriteRelease;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.writeToMMR.uuid &&
        holdWriteAddress != null &&
        data.length >= 4 &&
        _mmrAddressOf(data) == holdWriteAddress) {
      holdWriteAddress = null;
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: withResponse,
      ));
      if (holdWriteDispatched != null && !holdWriteDispatched!.isCompleted) {
        holdWriteDispatched!.complete();
      }
      await holdWriteRelease?.future;
      return;
    }
    if (characteristicUUID == Endpoint.readFromMMR.uuid) {
      if (onMmrRead?.call(data) ?? false) {
        writes.add((
          characteristicUUID: characteristicUUID,
          data: Uint8List.fromList(data),
          withResponse: withResponse,
        ));
        return;
      }
    } else if (characteristicUUID == Endpoint.writeToMMR.uuid) {
      if (onMmrWrite?.call(data) ?? false) {
        writes.add((
          characteristicUUID: characteristicUUID,
          data: Uint8List.fromList(data),
          withResponse: withResponse,
        ));
        return;
      }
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

class _StaleOnListenTransport extends FakeBleTransport {
  List<int>? staleFrame;

  @override
  Stream<ConnectionState> get connectionState {
    final source = super.connectionState;
    final frame = staleFrame;
    if (frame == null) return source;
    return Stream.multi((controller) {
      final callback = subscribers[Endpoint.readFromMMR.uuid];
      if (callback != null) {
        callback(Uint8List.fromList(frame));
      }
      // ignore: cancel_subscriptions
      final subscription = source.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = subscription.cancel;
    });
  }
}

class _FailBengleSubscribeTransport extends FakeBleTransport {
  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {
    if (characteristicUUID == Endpoint.bengleShotSample.uuid) {
      throw StateError('simulated Bengle init failure');
    }
    return super.subscribe(serviceUUID, characteristicUUID, callback);
  }
}

class _RecoveringBengleTransport extends RecoveringFirmwareTransport {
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

class _InitialGhcInfoTimeoutTransport extends _RecoveringBengleTransport {
  bool timedOut = false;
  int probes = 0;
  bool loseDuplicate = false;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.readFromMMR.uuid) {
      final address = _mmrAddressOf(data);
      if (address == MMRItem.ghcInfo.address && !timedOut) {
        timedOut = true;
        throw BleTimeoutException('initial ghcInfo');
      }
      if (address == _featureCapsAddress) {
        if (++probes == 2 && loseDuplicate) return;
        queueMmrResponseInt(BengleMmr.featureCaps, 2);
      }
      if (address == MMRItem.calFlowEst.address) {
        queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      }
    }
    await super.write(
      serviceUUID,
      characteristicUUID,
      data,
      withResponse: withResponse,
      timeout: timeout,
    );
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
      () =>
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _statusAddress)
              .isNotEmpty,
      'connect status refresh',
    );
    await pumpEventQueue(times: 5);
  }
  return bengle;
}

Future<void> _pumpUntil(bool Function() condition, String label) async {
  for (var turn = 0; turn < 1000; turn++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('condition not met: $label');
}

class _TimeoutFeatureCapsBleTransport extends FakeBleTransport {
  int featureCapsTimeoutsRemaining = 1;
  int featureCapsWrites = 0;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == _featureCapsAddress &&
        featureCapsTimeoutsRemaining > 0) {
      featureCapsTimeoutsRemaining--;
      featureCapsWrites++;
      beforeDispatch();
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: true,
      ));
      throw BleTimeoutException('featureCaps probe timed out');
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

class _FlagWriteTimeoutTransport extends FakeBleTransport {
  int flagWriteAttempts = 0;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (characteristicUUID == Endpoint.writeToMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == MMRItem.appFeatureFlags.address) {
      flagWriteAttempts++;
      beforeDispatch();
      throw BleTimeoutException('appFeatureFlags write timed out');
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

class _RecoveryFlagTimeoutTransport extends _RecoveringBengleTransport {
  bool armFlagTimeout = false;
  int armedFlagWriteAttempts = 0;
  final flagAttemptSeen = Completer<void>();

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (armFlagTimeout &&
        characteristicUUID == Endpoint.writeToMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == MMRItem.appFeatureFlags.address) {
      armFlagTimeout = false;
      armedFlagWriteAttempts++;
      if (!flagAttemptSeen.isCompleted) flagAttemptSeen.complete();
      throw BleTimeoutException('recovery appFeatureFlags write timed out');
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

class _ResumedStaleFeatureCapsTransport extends _ScriptedBleTransport {
  bool staleOnce = false;

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (staleOnce &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == _featureCapsAddress) {
      staleOnce = false;
      subscriberForReadFromMmr?.call(Uint8List.fromList(_capsFrame(2)));
    }
    await super.writeGuarded(
      serviceUUID,
      characteristicUUID,
      data,
      timeout: timeout,
      beforeDispatch: beforeDispatch,
    );
  }

  void Function(Uint8List)? get subscriberForReadFromMmr =>
      subscribers[Endpoint.readFromMMR.uuid];
}

class _HeldGateProbeTransport extends FakeBleTransport {
  @override
  Stream<ConnectionState> get connectionState => Stream.multi((controller) {
    controller.add(ConnectionState.connected);
  });

  void Function()? onRefillKitWrite;
  bool holdFanRead = false;
  Completer<void>? fanEntered;
  Completer<void>? fanRelease;
  int featureCapsWrites = 0;

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.writeToMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == MMRItem.refillKitPresent.address) {
      await super.write(
        serviceUUID,
        characteristicUUID,
        data,
        withResponse: withResponse,
        timeout: timeout,
      );
      final callback = onRefillKitWrite;
      onRefillKitWrite = null;
      callback?.call();
      return;
    }
    if (holdFanRead &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == MMRItem.fanThreshold.address) {
      holdFanRead = false;
      if (fanEntered != null && !fanEntered!.isCompleted) {
        fanEntered!.complete();
      }
      await fanRelease?.future;
    }
    if (characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == _featureCapsAddress) {
      featureCapsWrites++;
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

class _CurveShaperGateTransport extends FakeBleTransport {
  @override
  Stream<ConnectionState> get connectionState => Stream.multi((controller) {
    controller.add(ConnectionState.connected);
  });

  int? heldReadAddress;
  Completer<void>? heldEntered;
  Completer<void>? heldRelease;
  bool holdOnce = true;
  bool deferCurveShaperRead = false;
  final List<FakeBleWrite> curveShaperWrites = [];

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
        _mmrAddressOf(data) == heldReadAddress) {
      holdOnce = false;
      if (heldEntered != null && !heldEntered!.isCompleted) {
        heldEntered!.complete();
      }
      await heldRelease?.future;
    }
    if (deferCurveShaperRead &&
        characteristicUUID == Endpoint.readFromMMR.uuid &&
        data.length >= 4 &&
        _mmrAddressOf(data) == _curveShaperLatchedAddress) {
      deferCurveShaperRead = false;
      final write = (
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: withResponse,
      );
      writes.add(write);
      curveShaperWrites.add(write);
      return;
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

Profile _curveShaperProfile() => Profile(
  version: '2',
  title: 'CurveShaper gate timeout control',
  notes: '',
  author: 'test',
  beverageType: BeverageType.espresso,
  steps: const [
    ProfileStepPressure(
      name: 'pour',
      transition: TransitionType.fast,
      volume: 0,
      seconds: 10,
      temperature: 92,
      sensor: TemperatureSensor.coffee,
      pressure: 9,
    ),
  ],
  targetVolumeCountStart: 0,
  tankTemperature: 93,
  pumpShaping: PumpShaping(
    pumpCurve: PumpCurve([
      PumpCurvePoint(pressure: 1, flow: 20),
      PumpCurvePoint(pressure: 3, flow: 12),
    ]),
    smoothing: StepSmoothing(
      fastFlowTimeConstant: 0.5,
      fastPressureTimeConstant: 0.5,
      smoothPressureRamp: 0.5,
      smoothFlowRamp: 0.5,
    ),
  ),
);

List<int> _curveShaperFrame() {
  final bytes = Uint8List(20);
  bytes[0] = 0x04;
  bytes[1] = (_curveShaperLatchedAddress >> 16) & 0xFF;
  bytes[2] = (_curveShaperLatchedAddress >> 8) & 0xFF;
  bytes[3] = _curveShaperLatchedAddress & 0xFF;
  return bytes.toList();
}

class _OverlapConnectTransport extends FakeBleTransport {
  _OverlapConnectTransport({this.failSecondBengleSampleSubscribe = false});

  final bool failSecondBengleSampleSubscribe;
  final aDiscoverEntered = Completer<void>();
  final aDiscoverRelease = Completer<void>();
  final bInitEntered = Completer<void>();
  final bInitRelease = Completer<void>();
  int _discoverCalls = 0;
  int _bengleSampleSubscribes = 0;

  @override
  Future<List<String>> discoverServices() async {
    if (_discoverCalls++ == 0) {
      aDiscoverEntered.complete();
      await aDiscoverRelease.future;
    }
    return [de1ServiceUUID];
  }

  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {
    if (characteristicUUID == Endpoint.bengleShotSample.uuid) {
      _bengleSampleSubscribes++;
      if (_bengleSampleSubscribes == 1) {
        bInitEntered.complete();
        await bInitRelease.future;
      } else if (failSecondBengleSampleSubscribe) {
        throw StateError('simulated overlap Bengle init failure');
      }
    }
    return super.subscribe(serviceUUID, characteristicUUID, callback);
  }

  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    if (characteristicUUID == Endpoint.readFromMMR.uuid && data.length >= 4) {
      final address = _mmrAddressOf(data);
      writes.add((
        characteristicUUID: characteristicUUID,
        data: Uint8List.fromList(data),
        withResponse: withResponse,
      ));
      final values = <int, int>{
        MMRItem.v13Model.address: 128,
        MMRItem.ghcInfo.address: 0,
        MMRItem.serialN.address: 12345,
        MMRItem.cpuFirmwareBuild.address: 1300,
        MMRItem.heaterV.address: 230,
        MMRItem.refillKitPresent.address: 0,
        MMRItem.calFlowEst.address: 1000,
        BengleMmr.featureCaps.address: 2,
        BengleMmr.pumpPurgeStatus.address: 0,
        0x00803898: 0,
        0x0080389C: 0,
        0x008038A0: 0,
        0x008038A4: 0,
      };
      final value = values[address] ?? 0;
      final response = _frame(address, [
        value & 0xFF,
        (value >> 8) & 0xFF,
        (value >> 16) & 0xFF,
        (value >> 24) & 0xFF,
      ]);
      final callback = subscribers[Endpoint.readFromMMR.uuid];
      if (callback != null) {
        scheduleMicrotask(() => callback(Uint8List.fromList(response)));
      }
      return;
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
  group('FeatureCaps negotiation per live session', () {
    for (final mask in [0, 1, 2, 3]) {
      final supported = (mask & 0x02) != 0;
      test(
        'mask $mask requests one word and composes flags as ${supported ? 5 : 1}',
        () async {
          final transport = FakeBleTransport();
          final bengle = await _connectBengle(transport, featureCaps: mask);

          final capReads = _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress)
              .toList();
          expect(capReads, hasLength(1));
          expect(capReads.single.data[0], 0, reason: 'single-word request');
          expect(capReads.single.data.sublist(1, 4), [0x80, 0x39, 0x70]);

          final flagWrites = _mmrWrites(transport)
              .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
              .toList();
          expect(flagWrites, hasLength(1));
          expect(_writeValue(flagWrites.single), supported ? 5 : 1);
          expect(bengle.pistonPurgeSupported, supported);

          final statusReads = _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _statusAddress)
              .toList();
          if (supported) {
            expect(statusReads, hasLength(1));
            expect(
              statusReads.single.data[0],
              0,
              reason: 'single-word request',
            );
            expect(statusReads.single.data.sublist(1, 4), [0x80, 0x39, 0x94]);
          } else {
            expect(statusReads, isEmpty);
          }
          expect(
            transport.writes.where(
              (w) => w.characteristicUUID == Endpoint.requestedState.uuid,
            ),
            isEmpty,
          );

          if (!supported) {
            final before = _mmrReads(transport).length;
            await expectLater(
              bengle.readPistonPurgeStatus(),
              throwsA(isA<PistonPurgeUnsupportedException>()),
            );
            expect(_mmrReads(transport).length, before);
          }
        },
      );
    }

    test(
      'header byte 0 is not treated as a word count or capability flag',
      () async {
        final supportedTransport = FakeBleTransport();
        supportedTransport.queueOnConnectResponses(v13Model: 128);
        supportedTransport.queuePaletteHydrationResponses();
        supportedTransport.queueMmrResponseRaw(BengleMmr.featureCaps, [
          2,
          0,
          0,
          0,
        ]);
        final supported = Bengle(transport: supportedTransport);
        addTearDown(supported.dispose);
        await supported.onConnect();
        expect(supported.pistonPurgeSupported, isTrue);

        final legacyTransport = _ScriptedBleTransport();
        legacyTransport.queueOnConnectResponses(v13Model: 128);
        legacyTransport.queuePaletteHydrationResponses();
        legacyTransport.onMmrRead = (request) {
          if (_mmrAddressOf(request) != _featureCapsAddress) return false;
          final frame = _capsFrame(0, header: 0x02);
          scheduleMicrotask(() {
            legacyTransport.subscribers[Endpoint.readFromMMR.uuid]?.call(
              Uint8List.fromList(frame),
            );
          });
          return true;
        };
        final legacy = Bengle(transport: legacyTransport);
        addTearDown(legacy.dispose);
        await legacy.onConnect();
        expect(legacy.pistonPurgeSupported, isFalse);
      },
    );

    test(
      'malformed short FeatureCaps response keeps legacy operation',
      () async {
        final transport = _ScriptedBleTransport();
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();
        transport.onMmrRead = (request) {
          if (_mmrAddressOf(request) != _featureCapsAddress) return false;
          final frame = _frame(_featureCapsAddress, [2, 0, 0, 0], length: 7);
          scheduleMicrotask(() {
            transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
              Uint8List.fromList(frame),
            );
          });
          return true;
        };
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();

        expect(bengle.pistonPurgeSupported, isFalse);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(1),
        );
        final flagWrites = _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
        expect(flagWrites, hasLength(1));
        expect(_writeValue(flagWrites.single), 1);
      },
    );

    test(
      'FeatureCaps response from a foreign address does not authorize',
      () async {
        final transport = _ScriptedBleTransport();
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();
        transport.onMmrRead = (request) {
          if (_mmrAddressOf(request) != _featureCapsAddress) return false;
          final frame = _frame(MMRItem.appFeatureFlags.address, [2, 0, 0, 0]);
          scheduleMicrotask(() {
            transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
              Uint8List.fromList(frame),
            );
          });
          return true;
        };
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();

        expect(bengle.pistonPurgeSupported, isFalse);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(1),
        );
        final flagWrites = _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
        expect(flagWrites, hasLength(1));
        expect(_writeValue(flagWrites.single), 1);
      },
    );

    test(
      'FeatureCaps timeout is bounded, single attempt and legacy-safe',
      () async {
        final transport = _ScriptedBleTransport();
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();
        transport.onMmrRead = (request) =>
            _mmrAddressOf(request) == _featureCapsAddress;
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();

        expect(bengle.pistonPurgeSupported, isFalse);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(1),
        );
        final flagWrites = _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
        expect(flagWrites, hasLength(1));
        expect(_writeValue(flagWrites.single), 1);
      },
    );

    test('failed AppFeatureFlags write does not negotiate support', () async {
      final transport = FakeBleTransport();
      transport.failMmrWritesForAddresses.add(MMRItem.appFeatureFlags.address);
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await expectLater(bengle.onConnect(), throwsA(isA<StateError>()));

      expect(bengle.pistonPurgeSupported, isFalse);
      final readsBefore = _mmrReads(transport).length;
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      expect(_mmrReads(transport).length, readsBefore);
    });

    test('control is not exposed before the flag write succeeds', () async {
      final transport = _ScriptedBleTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      final dispatched = Completer<void>();
      final release = Completer<void>();
      transport
        ..holdWriteAddress = MMRItem.appFeatureFlags.address
        ..holdWriteDispatched = dispatched
        ..holdWriteRelease = release;
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
      final connecting = bengle.onConnect();
      await dispatched.future;
      await pumpEventQueue();
      expect(bengle.pistonPurgeSupported, isFalse);
      release.complete();
      await connecting;
      await pumpEventQueue(times: 5);
      expect(bengle.pistonPurgeSupported, isTrue);
    });

    test('responses predating request dispatch cannot authorize', () async {
      final transport = _StaleOnListenTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
      transport.staleFrame = _capsFrame(2);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await bengle.onConnect();

      expect(bengle.pistonPurgeSupported, isFalse);
      final flagWrites = _mmrWrites(transport)
          .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
      expect(flagWrites, hasLength(1));
      expect(_writeValue(flagWrites.single), 1);
    });

    test(
      'ordinary DE1 has no extra FeatureCaps, status reads or changed presence',
      () async {
        final transport = FakeBleTransport()
          ..queueOnConnectResponses(v13Model: 1);
        final de1 = UnifiedDe1(transport: transport);
        addTearDown(de1.dispose);
        await de1.onConnect();

        expect(de1, isNot(isA<PistonPurgeCapability>()));
        expect(
          _mmrReads(transport).where(
            (w) =>
                _mmrAddress(w) == _featureCapsAddress ||
                _mmrAddress(w) == _statusAddress,
          ),
          isEmpty,
        );
        final flagWrites = _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
        expect(flagWrites, hasLength(1));
        expect(_writeValue(flagWrites.single), 1);
      },
    );

    test('later presence writes keep the piston purge flag', () async {
      final supportedTransport = FakeBleTransport();
      final supported = await _connectBengle(
        supportedTransport,
        featureCaps: 2,
      );
      supportedTransport.writes.clear();
      await supported.enableUserPresenceFeature();
      final supportedWrites = _mmrWrites(supportedTransport)
          .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
      expect(supportedWrites, hasLength(1));
      expect(_writeValue(supportedWrites.single), 5);

      final legacyTransport = FakeBleTransport();
      final legacy = await _connectBengle(legacyTransport, featureCaps: 0);
      legacyTransport.writes.clear();
      await legacy.enableUserPresenceFeature();
      final legacyWrites = _mmrWrites(legacyTransport)
          .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
      expect(legacyWrites, hasLength(1));
      expect(_writeValue(legacyWrites.single), 1);
    });

    test('BENGLE_LATER_PRESENCE_QUEUED_BEHIND_OPT_IN_ACK_WRITES_5', () async {
      final transport = _ScriptedBleTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
      final dispatched = Completer<void>();
      final release = Completer<void>();
      transport
        ..holdWriteAddress = MMRItem.appFeatureFlags.address
        ..holdWriteDispatched = dispatched
        ..holdWriteRelease = release;
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      final connecting = bengle.onConnect();
      await dispatched.future;
      final presence = bengle.enableUserPresenceFeature();
      await pumpEventQueue();

      release.complete();
      await connecting;
      await presence;
      await pumpEventQueue(times: 5);

      final flagWrites = _mmrWrites(transport)
          .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
          .toList();
      expect(flagWrites.map(_writeValue), [5, 5]);
    });
  });

  group('session invalidation and re-negotiation', () {
    test(
      'cached-info reconnect re-probes, clears and can re-enable support',
      () async {
        final transport = FakeBleTransport();
        final bengle = await _connectBengle(transport, featureCaps: 2);
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(1),
        );

        transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
        await bengle.onConnect();
        expect(bengle.pistonPurgeSupported, isFalse);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(2),
        );
        expect(
          _mmrWrites(transport)
              .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address),
          hasLength(1),
        );

        transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
        transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
        await bengle.onConnect();
        await _pumpUntil(
          () =>
              _mmrReads(transport)
                  .where((w) => _mmrAddress(w) == _statusAddress)
                  .length >=
              2,
          'cached reconnect status refresh',
        );
        await pumpEventQueue(times: 5);
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(3),
        );
        final flagWrites = _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address);
        expect(flagWrites, hasLength(2));
        expect(flagWrites.map(_writeValue), [5, 5]);
      },
    );

    test('failed Bengle final init clears negotiated support', () async {
      final transport = _FailBengleSubscribeTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await expectLater(bengle.onConnect(), throwsA(isA<StateError>()));

      expect(bengle.pistonPurgeSupported, isFalse);
      final readsBefore = _mmrReads(transport).length;
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      expect(_mmrReads(transport).length, readsBefore);
    });

    test(
      'disconnect clears support immediately and reconnect re-probes',
      () async {
        final transport = FakeBleTransport();
        final bengle = await _connectBengle(transport, featureCaps: 2);
        expect(bengle.pistonPurgeSupported, isTrue);

        transport.emitConnectionState(ConnectionState.disconnected);
        await pumpEventQueue();
        expect(bengle.pistonPurgeSupported, isFalse);

        transport.emitConnectionState(ConnectionState.connected);
        transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
        transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
        await bengle.onConnect();
        await _pumpUntil(
          () =>
              _mmrReads(transport)
                  .where((w) => _mmrAddress(w) == _statusAddress)
                  .length >=
              2,
          'reconnect status refresh',
        );
        await pumpEventQueue(times: 5);
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(2),
        );
      },
    );

    test(
      'unrelated operation BLE recovery invalidates and re-negotiates support',
      () async {
        final transport = _RecoveringBengleTransport();
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(transport.readCounts[BengleMmr.featureCaps.address], 1);

        transport.holdNextConnect = true;
        transport.timeoutNextMmrWrite();
        final outcome = bengle.setFanThreshhold(20);
        await transport.connectEntered.future;
        expect(bengle.pistonPurgeSupported, isFalse);
        final statusReadsBefore = transport.readCounts[_statusAddress] ?? 0;
        await expectLater(
          bengle.readPistonPurgeStatus(),
          throwsA(isA<PistonPurgeUnsupportedException>()),
        );
        expect(transport.readCounts[_statusAddress] ?? 0, statusReadsBefore);

        transport.releaseConnect();
        await outcome;
        await _pumpUntil(
          () => bengle.pistonPurgeSupported,
          'recovery renegotiation',
        );
        expect(transport.reconnectAttempts, 1);
        expect(
          transport.readCounts[BengleMmr.featureCaps.address],
          greaterThan(1),
        );
        expect(transport.writesByAddress[MMRItem.appFeatureFlags.address], [
          5,
          5,
        ]);
      },
    );

    test(
      'recovery renegotiation keeps support off when caps are absent',
      () async {
        final transport = _RecoveringBengleTransport();
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();
        expect(bengle.pistonPurgeSupported, isTrue);

        transport.connectCaps = 0;
        transport.timeoutNextMmrWrite();
        await bengle.setFanThreshhold(20);
        await _pumpUntil(
          () => (transport.readCounts[BengleMmr.featureCaps.address] ?? 0) > 1,
          'recovery FeatureCaps probe',
        );
        await pumpEventQueue(times: 20);
        expect(bengle.pistonPurgeSupported, isFalse);
        expect(transport.writesByAddress[MMRItem.appFeatureFlags.address], [5]);
      },
    );

    for (final dropDuplicate in [false, true]) {
      test(
        'INITIAL_GHCINFO_TIMEOUT_SINGLE_NEGOTIATION_DROP_$dropDuplicate',
        () async {
          final transport = _InitialGhcInfoTimeoutTransport()
            ..loseDuplicate = dropDuplicate;
          final bengle = Bengle(transport: transport);
          addTearDown(bengle.dispose);
          await bengle.onConnect();
          await pumpEventQueue();

          expect(
            transport.reconnectAttempts,
            1,
            reason: 'INITIAL_GHCINFO_RECOVERY_RECONNECT_DROP_$dropDuplicate',
          );
          expect(
            transport.probes,
            1,
            reason: 'INITIAL_GHCINFO_SINGLE_PROBE_DROP_$dropDuplicate',
          );
          expect(transport.writesByAddress[MMRItem.appFeatureFlags.address], [
            5,
          ], reason: 'INITIAL_GHCINFO_SINGLE_FLAG_WRITE_DROP_$dropDuplicate');
          expect(
            bengle.pistonPurgeSupported,
            isTrue,
            reason: 'INITIAL_GHCINFO_SUPPORT_MATCHES_FLAGS_DROP_$dropDuplicate',
          );
        },
      );
    }

    test('late old response cannot authorize a replacement session', () async {
      final transport = _ScriptedBleTransport();
      final bengle = await _connectBengle(transport, featureCaps: 2);
      expect(bengle.pistonPurgeSupported, isTrue);
      final oldCallback = transport.subscribers[Endpoint.readFromMMR.uuid]!;

      transport.emitConnectionState(ConnectionState.disconnected);
      await pumpEventQueue();
      transport.emitConnectionState(ConnectionState.connected);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
      await bengle.onConnect();
      expect(bengle.pistonPurgeSupported, isFalse);

      oldCallback(Uint8List.fromList(_capsFrame(2)));
      await pumpEventQueue();
      expect(bengle.pistonPurgeSupported, isFalse);
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address),
        hasLength(1),
      );
      expect(
        _mmrReads(transport)
            .where((w) => _mmrAddress(w) == _featureCapsAddress),
        hasLength(2),
      );
    });
  });

  group('typed fresh PumpPurgeStatus read', () {
    test(
      'decodes all bytes little-endian and preserves high result byte',
      () async {
        final transport = FakeBleTransport();
        final bengle = await _connectBengle(transport, featureCaps: 2);
        transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [
          0x01,
          0x01,
          0x02,
          0x0D,
        ]);
        transport.writes.clear();

        final status = await bengle.readPistonPurgeStatus();

        expect(status.requiredFlag, isTrue);
        expect(status.cause, 1);
        expect(status.stage, 2);
        expect(status.lastResult, 13);
        expect(status.toJson(), {
          'required': true,
          'cause': 1,
          'stage': 2,
          'lastResult': 13,
        });
        final statusReads = _mmrReads(transport)
            .where((w) => _mmrAddress(w) == _statusAddress)
            .toList();
        expect(statusReads, hasLength(1));
        expect(statusReads.single.data[0], 0, reason: 'single-word request');
      },
    );

    test('unknown cause, stage and result codes are preserved', () async {
      final transport = FakeBleTransport();
      final bengle = await _connectBengle(transport, featureCaps: 2);
      transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [
        0x00,
        0x7F,
        0xFE,
        0xFF,
      ]);

      final status = await bengle.readPistonPurgeStatus();
      expect(status.requiredFlag, isFalse);
      expect(status.cause, 0x7F);
      expect(status.stage, 0xFE);
      expect(status.lastResult, 0xFF);
    });

    test(
      'short, foreign-address and invalid-flag frames are rejected',
      () async {
        for (final frame in [
          _statusFrame(requiredFlag: 0, length: 7),
          _statusFrame(
            requiredFlag: 1,
            address: MMRItem.appFeatureFlags.address,
          ),
          _statusFrame(requiredFlag: 2),
          _statusFrame(requiredFlag: 0xFF),
        ]) {
          final transport = _ScriptedBleTransport();
          final bengle = await _connectBengle(transport, featureCaps: 2);
          transport.onMmrRead = (request) {
            if (_mmrAddressOf(request) != _statusAddress) return false;
            scheduleMicrotask(() {
              transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
                Uint8List.fromList(frame),
              );
            });
            return true;
          };
          await expectLater(
            bengle.readPistonPurgeStatus(),
            throwsA(isA<PistonPurgeProtocolException>()),
          );
        }
      },
    );

    test(
      'status header byte is ignored and does not set the required flag',
      () async {
        final transport = _ScriptedBleTransport();
        final bengle = await _connectBengle(transport, featureCaps: 2);
        transport.onMmrRead = (request) {
          if (_mmrAddressOf(request) != _statusAddress) return false;
          final frame = _statusFrame(
            requiredFlag: 0,
            cause: 4,
            stage: 0,
            lastResult: 8,
            header: 0x02,
          );
          scheduleMicrotask(() {
            transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
              Uint8List.fromList(frame),
            );
          });
          return true;
        };

        final status = await bengle.readPistonPurgeStatus();
        expect(status.requiredFlag, isFalse);
        expect(status.cause, 4);
        expect(status.lastResult, 8);
      },
    );

    test('each status read is fresh and not cached', () async {
      final transport = _ScriptedBleTransport();
      final bengle = await _connectBengle(transport, featureCaps: 2);
      transport.writes.clear();
      final responses = [
        _statusFrame(requiredFlag: 1, cause: 1, stage: 2, lastResult: 1),
        _statusFrame(requiredFlag: 0, cause: 4, stage: 0, lastResult: 8),
      ];
      var responseIndex = 0;
      transport.onMmrRead = (request) {
        if (_mmrAddressOf(request) != _statusAddress) return false;
        final frame = responses[responseIndex++];
        scheduleMicrotask(() {
          transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
            Uint8List.fromList(frame),
          );
        });
        return true;
      };

      final first = await bengle.readPistonPurgeStatus();
      final second = await bengle.readPistonPurgeStatus();

      expect(first.requiredFlag, isTrue);
      expect(first.lastResult, 1);
      expect(second.requiredFlag, isFalse);
      expect(second.cause, 4);
      expect(second.lastResult, 8);
      expect(
        _mmrReads(transport).where((w) => _mmrAddress(w) == _statusAddress),
        hasLength(2),
      );
    });

    test('responses predating status dispatch are ignored', () async {
      final transport = _StaleOnListenTransport();
      final bengle = await _connectBengle(transport, featureCaps: 2);
      transport.staleFrame = _statusFrame(
        requiredFlag: 0,
        cause: 0,
        stage: 0,
        lastResult: 0,
      );
      transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [
        0x01,
        0x05,
        0x03,
        0x09,
      ]);

      final status = await bengle.readPistonPurgeStatus();

      expect(status.requiredFlag, isTrue);
      expect(status.cause, 5);
      expect(status.stage, 3);
      expect(status.lastResult, 9);
    });

    test('late old status response rejects its ended session and cannot opt in replacement', () async {
      final transport = _ScriptedBleTransport();
      final bengle = await _connectBengle(transport, featureCaps: 2);
      var statusRequests = 0;
      transport.onMmrRead = (request) {
        if (_mmrAddressOf(request) != _statusAddress) return false;
        statusRequests++;
        return true;
      };

      final oldStatus = bengle.readPistonPurgeStatus();
      await pumpEventQueue();
      expect(statusRequests, 1);

      await bengle.onDisconnect();
      expect(bengle.pistonPurgeSupported, isFalse);

      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
      final replacement = bengle.onConnect();
      await pumpEventQueue();

      transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
        Uint8List.fromList(
          _statusFrame(requiredFlag: 1, cause: 1, stage: 2, lastResult: 1),
        ),
      );
      await expectLater(
        oldStatus,
        throwsA(isA<PistonPurgeSessionChangedException>()),
      );
      await replacement;

      expect(bengle.pistonPurgeSupported, isFalse);
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address),
        hasLength(1),
      );
    });

    test('unnegotiated or disconnected sessions read no status', () async {
      final transport = FakeBleTransport();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      expect(_mmrReads(transport), isEmpty);

      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      await bengle.onConnect();
      await bengle.onDisconnect();
      expect(bengle.pistonPurgeSupported, isFalse);
      final readsAfterDisconnect = _mmrReads(transport).length;
      await expectLater(
        bengle.readPistonPurgeStatus(),
        throwsA(isA<PistonPurgeUnsupportedException>()),
      );
      expect(_mmrReads(transport).length, readsAfterDisconnect);
    });
  });

  group('panel remediation A2 A5 probe boundaries', () {
    test('FEATURE_CAPS_BLE_TIMEOUT_NO_RECOVERY_SINGLE_PROBE_LEGACY', () async {
      final transport = _TimeoutFeatureCapsBleTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await bengle.onConnect();
      await pumpEventQueue(times: 20);
      expect(
        transport.connectCalls,
        1,
        reason: 'FEATURE_CAPS_TIMEOUT_NO_TRANSPORT_RECOVERY',
      );
      expect(
        transport.featureCapsWrites,
        1,
        reason: 'FEATURE_CAPS_TIMEOUT_SINGLE_PROBE',
      );
      expect(
        _mmrReads(transport)
            .where((w) => _mmrAddress(w) == _featureCapsAddress),
        hasLength(1),
        reason: 'FEATURE_CAPS_TIMEOUT_SINGLE_PROBE_WIRE',
      );
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'FEATURE_CAPS_TIMEOUT_LEGACY',
      );
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
            .map(_writeValue),
        [1],
        reason: 'FEATURE_CAPS_TIMEOUT_PRESENCE_1',
      );
      expect(
        _mmrReads(transport).where((w) => _mmrAddress(w) == _statusAddress),
        isEmpty,
        reason: 'FEATURE_CAPS_TIMEOUT_NO_STATUS',
      );
      transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
        Uint8List.fromList(_capsFrame(2)),
      );
      await pumpEventQueue(times: 10);
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'STALE_INITIAL_FEATURE_CAPS_CANNOT_OPT_IN',
      );
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
            .map(_writeValue),
        [1],
        reason: 'STALE_INITIAL_FEATURE_CAPS_NO_OPT_IN_FLAG',
      );
    });

    test('INITIAL_FLAG_WRITE_BLE_TIMEOUT_NO_RECOVERY_NO_OPT_IN', () async {
      final transport = _FlagWriteTimeoutTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await expectLater(
        bengle.onConnect(),
        throwsA(isA<BleTimeoutException>()),
      );
      await pumpEventQueue(times: 20);
      expect(
        transport.connectCalls,
        1,
        reason: 'INITIAL_FLAG_TIMEOUT_NO_TRANSPORT_RECOVERY',
      );
      expect(
        transport.flagWriteAttempts,
        1,
        reason: 'INITIAL_FLAG_TIMEOUT_SINGLE_ATTEMPT',
      );
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'INITIAL_FLAG_TIMEOUT_NO_OPT_IN',
      );
      expect(
        _mmrReads(transport)
            .where((w) => _mmrAddress(w) == _featureCapsAddress),
        hasLength(1),
        reason: 'INITIAL_FLAG_TIMEOUT_ONE_PROBE',
      );
      expect(
        _mmrReads(transport).where((w) => _mmrAddress(w) == _statusAddress),
        isEmpty,
        reason: 'INITIAL_FLAG_TIMEOUT_NO_STATUS',
      );
    });

    test(
      'RECOVERY_FLAG_WRITE_BLE_TIMEOUT_NO_RECOVERY_LOOP_NO_OPT_IN',
      () async {
        final transport = _RecoveryFlagTimeoutTransport();
        final bengle = Bengle(transport: transport);
        addTearDown(bengle.dispose);
        await bengle.onConnect();
        expect(bengle.pistonPurgeSupported, isTrue);
        expect(transport.reconnectAttempts, 0);

        transport.armFlagTimeout = true;
        transport.timeoutNextMmrWrite();
        await bengle.setFanThreshhold(20).timeout(const Duration(seconds: 2));
        await transport.flagAttemptSeen.future.timeout(
          const Duration(seconds: 2),
        );
        await pumpEventQueue(times: 30);
        expect(
          transport.reconnectAttempts,
          1,
          reason: 'RECOVERY_FLAG_WRITE_NO_TRANSPORT_RECOVERY',
        );
        expect(
          transport.armedFlagWriteAttempts,
          1,
          reason: 'RECOVERY_FLAG_WRITE_SINGLE_ATTEMPT',
        );
        expect(
          bengle.pistonPurgeSupported,
          isFalse,
          reason: 'RECOVERY_FLAG_WRITE_NO_OPT_IN',
        );
        expect(
          _mmrReads(transport)
              .where((w) => _mmrAddress(w) == _featureCapsAddress),
          hasLength(2),
          reason: 'RECOVERY_FLAG_WRITE_ONE_RECOVERY_PROBE',
        );
      },
    );

    test('STALE_AND_RESUMED_FEATURE_CAPS_CANNOT_OPT_IN', () async {
      final transport = _ResumedStaleFeatureCapsTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      var caps = 0;
      transport.onMmrRead = (request) {
        if (_mmrAddressOf(request) != _featureCapsAddress) return false;
        final value = caps;
        scheduleMicrotask(() {
          transport.subscribers[Endpoint.readFromMMR.uuid]?.call(
            Uint8List.fromList(_capsFrame(value)),
          );
        });
        return true;
      };
      transport.staleOnce = true;
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      await bengle.onConnect();
      await pumpEventQueue(times: 10);
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'STALE_INITIAL_FEATURE_CAPS_CANNOT_OPT_IN',
      );
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
            .map(_writeValue),
        [1],
        reason: 'STALE_INITIAL_FEATURE_CAPS_PRESENCE_1',
      );

      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queuePaletteHydrationResponses();
      transport.staleOnce = true;
      transport.writes.clear();
      await bengle.onConnect();
      await pumpEventQueue(times: 10);
      expect(
        bengle.pistonPurgeSupported,
        isFalse,
        reason: 'STALE_RESUMED_FEATURE_CAPS_CANNOT_OPT_IN',
      );
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address),
        isEmpty,
        reason: 'STALE_RESUMED_FEATURE_CAPS_NO_OPT_IN_FLAG',
      );

      caps = 2;
      transport.queueMmrResponseInt(MMRItem.calFlowEst, 1000);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseRaw(BengleMmr.pumpPurgeStatus, [0, 0, 0, 0]);
      await bengle.onConnect();
      await _pumpUntil(
        () =>
            _mmrReads(transport)
                .where((w) => _mmrAddress(w) == _statusAddress)
                .isNotEmpty,
        'resumed stale control status refresh',
      );
      await pumpEventQueue(times: 5);
      expect(
        bengle.pistonPurgeSupported,
        isTrue,
        reason: 'RESUMED_FEATURE_CAPS_FRESH_CONTROL',
      );
      expect(
        _mmrWrites(transport)
            .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
            .map(_writeValue),
        [5],
        reason: 'RESUMED_FEATURE_CAPS_FRESH_CONTROL_FLAG',
      );
    });

    test('PROBE_GATE_WAIT_BOUNDED_LEGACY_NO_DELAYED_WIRE', () async {
      final transport = _HeldGateProbeTransport();
      transport.queueOnConnectResponses(v13Model: 128);
      transport.queuePaletteHydrationResponses();
      transport.queueMmrResponseInt(BengleMmr.featureCaps, 2);
      transport.queueMmrResponseInt(MMRItem.fanThreshold, 22);
      final bengle = Bengle(transport: transport);
      addTearDown(bengle.dispose);
      var done = false;
      Object? error;

      fakeAsync((async) {
        transport.fanEntered = Completer<void>();
        transport.fanRelease = Completer<void>();
        transport.onRefillKitWrite = () {
          transport.holdFanRead = true;
          unawaited(
            bengle.getFanThreshhold().then<void>(
              (_) {},
              onError: (Object e, StackTrace st) {},
            ),
          );
        };
        bengle.onConnect().then<void>(
          (_) {
            done = true;
          },
          onError: (Object e, StackTrace st) {
            error = e;
            done = true;
          },
        );
        for (var i = 0; i < 600; i++) {
          async.flushMicrotasks();
          if (transport.fanEntered!.isCompleted) break;
        }
        expect(
          transport.fanEntered!.isCompleted,
          isTrue,
          reason: 'PROBE_GATE_FAN_READ_ENTERED',
        );
        async.elapse(const Duration(milliseconds: 600));
        for (var i = 0; i < 400; i++) {
          async.flushMicrotasks();
        }
        expect(
          transport.featureCapsWrites,
          0,
          reason: 'PROBE_GATE_TIMED_OUT_NO_SUBMISSION',
        );
        transport.fanRelease!.complete();
        for (var i = 0; i < 1200; i++) {
          async.flushMicrotasks();
          if (done) break;
        }
        expect(done, isTrue, reason: 'PROBE_GATE_CONNECT_COMPLETED');
        expect(error, isNull, reason: 'PROBE_GATE_LEGACY_SAFE');
        expect(
          transport.featureCapsWrites,
          0,
          reason: 'PROBE_GATE_NO_DELAYED_WIRE',
        );
        expect(
          bengle.pistonPurgeSupported,
          isFalse,
          reason: 'PROBE_GATE_NO_LATE_OPT_IN',
        );
        expect(
          _mmrWrites(transport)
              .where((w) => _mmrAddress(w) == MMRItem.appFeatureFlags.address)
              .map(_writeValue),
          [1],
          reason: 'PROBE_GATE_LEGACY_PRESENCE_1',
        );
        expect(
          _mmrReads(transport).where((w) => _mmrAddress(w) == _statusAddress),
          isEmpty,
          reason: 'PROBE_GATE_NO_STATUS_READS',
        );
        transport.queueMmrResponseInt(MMRItem.fanThreshold, 23);
        int? normalValue;
        Object? normalError;
        var normalDone = false;
        bengle.getFanThreshhold().then<void>(
          (value) {
            normalValue = value;
            normalDone = true;
          },
          onError: (Object e, StackTrace st) {
            normalError = e;
            normalDone = true;
          },
        );
        for (var i = 0; i < 800; i++) {
          async.flushMicrotasks();
          if (normalDone) break;
        }
        expect(
          normalDone,
          isTrue,
          reason: 'PROBE_GATE_SUBSEQUENT_NORMAL_CONTROL',
        );
        expect(
          normalError,
          isNull,
          reason: 'PROBE_GATE_SUBSEQUENT_NORMAL_CONTROL',
        );
        expect(normalValue, 23, reason: 'PROBE_GATE_SUBSEQUENT_NORMAL_CONTROL');
      });
      await pumpEventQueue();
    });

    test('CURVE_SHAPER_GATE_WAIT_PRESERVES_FULL_PER_REQUEST_TIMEOUT', () async {
      final transport = _CurveShaperGateTransport();
      Bengle? bengle;
      addTearDown(() async {
        await bengle?.dispose();
      });
      final profile = _curveShaperProfile();
      Object? profileError;
      var profileDone = false;

      fakeAsync((async) {
        transport.queueOnConnectResponses(v13Model: 128);
        transport.queuePaletteHydrationResponses();
        transport.queueMmrResponseInt(BengleMmr.featureCaps, 0);
        bengle = Bengle(transport: transport);
        var connected = false;
        Object? connectError;
        bengle!.onConnect().then<void>(
          (_) {
            connected = true;
          },
          onError: (Object e, StackTrace st) {
            connectError = e;
            connected = true;
          },
        );
        for (var i = 0; i < 800; i++) {
          async.flushMicrotasks();
          if (connected) break;
        }
        expect(connected, isTrue, reason: 'CURVE_SHAPER_CONNECTED');
        expect(connectError, isNull, reason: 'CURVE_SHAPER_CONNECTED');
        final device = bengle!;

        transport
          ..writes.clear()
          ..heldReadAddress = MMRItem.fanThreshold.address
          ..heldEntered = Completer<void>()
          ..heldRelease = Completer<void>()
          ..holdOnce = true
          ..deferCurveShaperRead = true;
        transport.queueMmrResponseInt(MMRItem.fanThreshold, 22);
        var fanDone = false;
        device.getFanThreshhold().then<void>(
          (_) {
            fanDone = true;
          },
          onError: (Object e, StackTrace st) {
            fanDone = true;
          },
        );
        for (var i = 0; i < 500; i++) {
          async.flushMicrotasks();
          if (transport.heldEntered!.isCompleted) break;
        }
        expect(
          transport.heldEntered!.isCompleted,
          isTrue,
          reason: 'CURVE_SHAPER_GATE_HELD',
        );

        device
            .setProfile(profile)
            .then<void>(
              (_) {
                profileDone = true;
              },
              onError: (Object e, StackTrace st) {
                profileError = e;
                profileDone = true;
              },
            );
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(profileDone, isFalse, reason: 'CURVE_SHAPER_WAITING_GATE');
        expect(
          transport.curveShaperWrites,
          isEmpty,
          reason: 'CURVE_SHAPER_WAITING_GATE',
        );

        async.elapse(const Duration(milliseconds: 1500));
        for (var i = 0; i < 400; i++) {
          async.flushMicrotasks();
        }
        expect(
          profileDone,
          isFalse,
          reason: 'CURVE_SHAPER_GATE_WAIT_EXCEEDS_PROBE_TIMEOUT',
        );
        expect(
          profileError,
          isNull,
          reason: 'CURVE_SHAPER_GATE_WAIT_NOT_TIMED_OUT',
        );
        expect(
          transport.curveShaperWrites,
          isEmpty,
          reason: 'CURVE_SHAPER_NO_EARLY_WIRE',
        );

        transport.heldRelease!.complete();
        for (var i = 0; i < 800; i++) {
          async.flushMicrotasks();
          if (transport.curveShaperWrites.isNotEmpty) break;
        }
        expect(fanDone, isTrue, reason: 'CURVE_SHAPER_GATE_HOLD_RELEASED');
        expect(
          transport.curveShaperWrites,
          hasLength(1),
          reason: 'CURVE_SHAPER_PROBE_DISPATCHED_AFTER_GATE',
        );

        async.elapse(const Duration(milliseconds: 900));
        for (var i = 0; i < 300; i++) {
          async.flushMicrotasks();
        }
        expect(
          profileDone,
          isFalse,
          reason: 'CURVE_SHAPER_FULL_TIMEOUT_STILL_ACTIVE',
        );
        expect(
          profileError,
          isNull,
          reason: 'CURVE_SHAPER_FULL_TIMEOUT_NOT_TRUNCATED',
        );

        transport.emitNotification(Endpoint.readFromMMR, _curveShaperFrame());
        for (var i = 0; i < 500; i++) {
          async.flushMicrotasks();
        }
        async.elapse(const Duration(milliseconds: 600));
        for (var i = 0; i < 1200; i++) {
          async.flushMicrotasks();
          if (profileDone) break;
        }
        expect(profileDone, isTrue, reason: 'CURVE_SHAPER_PROFILE_COMPLETED');
        expect(
          profileError,
          isNull,
          reason: 'CURVE_SHAPER_FULL_TIMEOUT_AFTER_GATE_RELEASE',
        );
        expect(
          transport.curveShaperWrites,
          hasLength(1),
          reason: 'CURVE_SHAPER_SINGLE_PROBE',
        );
      });
      await pumpEventQueue();
      expect(profileError, isNull);
    });
  });

  group('panel remediation 2 overlapped same-object connect', () {
    test(
      'BENGLE_OVERLAP_ON_CONNECT_SUPERSEDED_A_CANNOT_MARK_B_READY',
      () async {
        final transport = _OverlapConnectTransport();
        transport.queueRead(
          Endpoint.stateInfo.uuid,
          Uint8List.fromList([0x02, 0x00]),
        );
        transport.queueRead(
          Endpoint.stateInfo.uuid,
          Uint8List.fromList([0x02, 0x00]),
        );
        final bengle = Bengle(transport: transport);
        addTearDown(() {
          if (!transport.aDiscoverRelease.isCompleted) {
            transport.aDiscoverRelease.complete();
          }
          if (!transport.bInitRelease.isCompleted) {
            transport.bInitRelease.complete();
          }
          return bengle.dispose();
        });

        Object? aOutcome;
        var aDone = false;
        final aConnect = bengle.onConnect().then<void>(
          (_) {
            aDone = true;
          },
          onError: (Object error, StackTrace stack) {
            aOutcome = error;
            aDone = true;
          },
        );
        await transport.aDiscoverEntered.future;

        Object? bOutcome;
        var bDone = false;
        final bConnect = bengle.onConnect().then<void>(
          (_) {
            bDone = true;
          },
          onError: (Object error, StackTrace stack) {
            bOutcome = error;
            bDone = true;
          },
        );
        await transport.bInitEntered.future;
        expect(
          bengle.pistonPurgeSupported,
          isFalse,
          reason: 'OVERLAP_B_NOT_READY_WHILE_INIT_PENDING',
        );

        transport.aDiscoverRelease.complete();
        await _pumpUntil(() => aDone, 'superseded A connect settles');
        await aConnect;
        expect(
          aOutcome,
          anyOf(isNull, isA<PistonPurgeSessionChangedException>()),
          reason: 'OVERLAP_A_SUPERSEDED_OUTCOME',
        );
        expect(
          bengle.pistonPurgeSupported,
          isFalse,
          reason: 'OVERLAP_A_CANNOT_MARK_B_READY',
        );

        transport.bInitRelease.complete();
        await _pumpUntil(() => bDone, 'current B connect settles');
        await bConnect;
        expect(bOutcome, isNull, reason: 'OVERLAP_B_COMPLETES');
        expect(
          bengle.pistonPurgeSupported,
          isTrue,
          reason: 'OVERLAP_B_READY_AFTER_OWN_INIT',
        );
      },
    );

    test(
      'BENGLE_OVERLAP_ON_CONNECT_SUPERSEDED_A_CANNOT_INVALIDATE_B',
      () async {
        final transport = _OverlapConnectTransport(
          failSecondBengleSampleSubscribe: true,
        );
        transport.queueRead(
          Endpoint.stateInfo.uuid,
          Uint8List.fromList([0x02, 0x00]),
        );
        transport.queueRead(
          Endpoint.stateInfo.uuid,
          Uint8List.fromList([0x02, 0x00]),
        );
        final bengle = Bengle(transport: transport);
        addTearDown(() {
          if (!transport.aDiscoverRelease.isCompleted) {
            transport.aDiscoverRelease.complete();
          }
          if (!transport.bInitRelease.isCompleted) {
            transport.bInitRelease.complete();
          }
          return bengle.dispose();
        });

        Object? aOutcome;
        var aDone = false;
        final aConnect = bengle.onConnect().then<void>(
          (_) {
            aDone = true;
          },
          onError: (Object error, StackTrace stack) {
            aOutcome = error;
            aDone = true;
          },
        );
        await transport.aDiscoverEntered.future;

        Object? bOutcome;
        var bDone = false;
        final bConnect = bengle.onConnect().then<void>(
          (_) {
            bDone = true;
          },
          onError: (Object error, StackTrace stack) {
            bOutcome = error;
            bDone = true;
          },
        );
        await transport.bInitEntered.future;
        expect(
          bengle.pistonPurgeSupported,
          isFalse,
          reason: 'OVERLAP_FAIL_B_NOT_READY_WHILE_INIT_PENDING',
        );

        transport.aDiscoverRelease.complete();
        await _pumpUntil(() => aDone, 'superseded A failure settles');
        await aConnect;

        transport.bInitRelease.complete();
        await _pumpUntil(
          () => bDone,
          'current B connect settles after overlap',
        );
        await bConnect;
        expect(bOutcome, isNull, reason: 'OVERLAP_FAIL_B_COMPLETES');
        expect(
          bengle.pistonPurgeSupported,
          isTrue,
          reason: 'OVERLAP_FAIL_A_CANNOT_INVALIDATE_B',
        );
        expect(
          aOutcome,
          isA<PistonPurgeSessionChangedException>(),
          reason: 'OVERLAP_FAIL_A_SUPERSEDED_REJECTED',
        );
      },
    );
  });
}
