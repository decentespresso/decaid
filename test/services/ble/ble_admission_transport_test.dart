import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/errors.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/models/device/transport/ble_transport.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/services/ble/ble_admission_transport.dart';

import '../../helpers/fake_ble_transport.dart';
import '../../helpers/plugin_ble_fixture.dart';

class _RawNameFixtureTransport extends PluginBleFixtureTransport {
  _RawNameFixtureTransport(super.physicalId, {required this.rawName});

  @override
  final String rawName;
}

class _DeferredGuardTransport extends FakeBleTransport {
  final entered = Completer<void>();
  Completer<void>? gate;
  Completer<void>? teardown;

  @override
  Future<void> disconnectConfirmed() async {
    final pending = teardown;
    if (pending != null) await pending.future;
    await disconnect();
  }

  @override
  Future<void> writeGuarded(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    Duration? timeout,
    required void Function() beforeDispatch,
  }) async {
    if (!entered.isCompleted) entered.complete();
    final pending = gate;
    if (pending != null) await pending.future;
    beforeDispatch();
    await write(serviceUUID, characteristicUUID, data, timeout: timeout);
  }
}

class _UnguardedBleTransport extends BLETransport {
  int writes = 0;

  @override
  String get id => 'unguarded-ble';
  @override
  String get name => 'Unguarded BLE';
  @override
  Stream<ConnectionState> get connectionState =>
      Stream.value(ConnectionState.connected);
  @override
  Future<void> connect() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<void> disconnectConfirmed() async {}
  @override
  Future<void> dispose() async {}
  @override
  Future<List<String>> discoverServices() async => const [];
  @override
  Future<ConnectionState> getConnectionState() async =>
      ConnectionState.connected;
  @override
  Future<Uint8List> read(
    String serviceUUID,
    String characteristicUUID, {
    Duration? timeout,
  }) async => Uint8List(0);
  @override
  Future<void> write(
    String serviceUUID,
    String characteristicUUID,
    Uint8List data, {
    bool withResponse = true,
    Duration? timeout,
  }) async {
    writes++;
  }

  @override
  Future<void> subscribe(
    String serviceUUID,
    String characteristicUUID,
    void Function(Uint8List) callback,
  ) async {}
  @override
  Future<void> setTransportPriority(bool prioritized) async {}
}

void main() {
  test('admission transport forwards the raw advertised name', () async {
    final registry = PluginBleRegistry();
    final raw = _RawNameFixtureTransport(
      'AA:BB',
      rawName: ' LUNAR-1\u2010TEST ',
    );
    final transport = BleAdmissionTransport(
      transport: raw,
      reserve: () => registry.reserveNative(raw.id),
      release: (claim) => registry.releaseNative(raw.id, claim),
    );
    addTearDown(() async {
      await transport.dispose();
      await registry.dispose();
    });

    expect(transport.name, 'FakeBle');
    expect(transport.rawName, ' LUNAR-1\u2010TEST ');
  });

  test('admission transport raw name defaults to the transport name', () async {
    final registry = PluginBleRegistry();
    final raw = PluginBleFixtureTransport('AA:BB');
    final transport = BleAdmissionTransport(
      transport: raw,
      reserve: () => registry.reserveNative(raw.id),
      release: (claim) => registry.releaseNative(raw.id, claim),
    );
    addTearDown(() async {
      await transport.dispose();
      await registry.dispose();
    });

    expect(raw.rawName, raw.name);
    expect(transport.rawName, 'FakeBle');
  });

  test(
    'native exclusion lasts until confirmed teardown and stale writes fail',
    () async {
      final registry = PluginBleRegistry();
      final raw = PluginBleFixtureTransport('AA:BB');
      final transport = BleAdmissionTransport(
        transport: raw,
        reserve: () => registry.reserveNative(raw.id),
        release: (claim) => registry.releaseNative(raw.id, claim),
      );
      addTearDown(() async {
        await transport.dispose();
        await registry.dispose();
      });
      await transport.disconnect();
      expect(raw.states.value.name, 'discovered');
      await transport.connect();
      final confirmation = Completer<void>();
      raw.teardown = confirmation;
      final closing = transport.disconnect();
      await Future<void>.delayed(Duration.zero);
      expect(registry.isClaimed(raw.id), isTrue);
      expect(() => registry.reserveNative(raw.id), throwsStateError);
      confirmation.complete();
      await closing;
      expect(registry.isClaimed(raw.id), isFalse);
      await expectLater(
        transport.write('180f', '2a19', Uint8List.fromList([1])),
        throwsA(isA<DeviceNotConnectedException>()),
      );
      expect(raw.writes, isEmpty);
      await transport.connect();
      expect(raw.connectCalls, 2);
      expect(registry.isClaimed(raw.id), isTrue);
    },
  );

  test(
    'guarded write forwards while open and fails closed at close boundary',
    () async {
      final registry = PluginBleRegistry();
      final raw = _DeferredGuardTransport();
      final transport = BleAdmissionTransport(
        transport: raw,
        reserve: () => registry.reserveNative(raw.id),
        release: (claim) => registry.releaseNative(raw.id, claim),
      );
      addTearDown(() async {
        if (raw.gate != null && !raw.gate!.isCompleted) raw.gate!.complete();
        if (raw.teardown != null && !raw.teardown!.isCompleted) {
          raw.teardown!.complete();
        }
        await transport.dispose();
        await registry.dispose();
      });
      await transport.connect();

      raw.gate = Completer<void>();
      raw.teardown = Completer<void>();
      var userGuardRan = false;
      final queued = transport
          .writeGuarded(
            '180f',
            '2a19',
            Uint8List.fromList([0x17]),
            beforeDispatch: () => userGuardRan = true,
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      await raw.entered.future;

      final closing = transport.disconnect();
      await pumpEventQueue();
      raw.gate!.complete();
      expect(
        await queued,
        isA<BleGuardedWriteCancelledException>(),
        reason:
            'ADMISSION_CLOSING_GUARDED_WRITE_CANCELLED_AT_BOUNDARY: closing '
            'claim must fail the guarded write before dispatch',
      );
      expect(
        userGuardRan,
        isFalse,
        reason: 'ADMISSION_CLOSING_SKIPS_USER_GUARD',
      );
      expect(raw.writes, isEmpty);

      raw.teardown!.complete();
      await closing;
      expect(registry.isClaimed(raw.id), isFalse);

      raw.gate = null;
      raw.teardown = null;
      await transport.connect();
      var controlGuardRan = false;
      await transport.writeGuarded(
        '180f',
        '2a19',
        Uint8List.fromList([0x18]),
        beforeDispatch: () => controlGuardRan = true,
      );
      expect(controlGuardRan, isTrue);
      expect(raw.writes.single.data, [
        0x18,
      ], reason: 'ADMISSION_FORWARDED_CONTROL_SINGLE_UNDERLYING_WRITE');
    },
  );

  test(
    'disposal cancels queued guarded write at underlying boundary',
    () async {
      final registry = PluginBleRegistry();
      final raw = _DeferredGuardTransport();
      final transport = BleAdmissionTransport(
        transport: raw,
        reserve: () => registry.reserveNative(raw.id),
        release: (claim) => registry.releaseNative(raw.id, claim),
      );
      addTearDown(() async {
        if (raw.gate != null && !raw.gate!.isCompleted) raw.gate!.complete();
        await transport.dispose();
        await registry.dispose();
      });
      await transport.connect();

      raw.gate = Completer<void>();
      var userGuardRan = false;
      final queued = transport
          .writeGuarded(
            '180f',
            '2a19',
            Uint8List.fromList([0x17]),
            beforeDispatch: () => userGuardRan = true,
          )
          .then<Object?>((_) => null, onError: (Object error) => error);
      await raw.entered.future;

      await transport.dispose();
      raw.gate!.complete();
      expect(
        await queued,
        isA<BleGuardedWriteCancelledException>(),
        reason: 'ADMISSION_DISPOSED_GUARDED_WRITE_CANCELLED_AT_BOUNDARY',
      );
      expect(userGuardRan, isFalse);
      expect(raw.writes, isEmpty);
    },
  );

  test(
    'guarded write without ownership and without adapter support fails closed',
    () async {
      final registry = PluginBleRegistry();
      final raw = _DeferredGuardTransport();
      final transport = BleAdmissionTransport(
        transport: raw,
        reserve: () => registry.reserveNative(raw.id),
        release: (claim) => registry.releaseNative(raw.id, claim),
      );
      addTearDown(() async {
        await transport.dispose();
        await registry.dispose();
      });

      await expectLater(
        transport.writeGuarded(
          '180f',
          '2a19',
          Uint8List.fromList([0x17]),
          beforeDispatch: () {},
        ),
        throwsA(isA<DeviceNotConnectedException>()),
        reason: 'ADMISSION_NO_CLAIM_GUARDED_WRITE_REJECTED',
      );
      expect(raw.writes, isEmpty);

      final unguarded = _UnguardedBleTransport();
      final fallback = BleAdmissionTransport(
        transport: unguarded,
        reserve: () => registry.reserveNative('unguarded-1'),
        release: (claim) => registry.releaseNative('unguarded-1', claim),
      );
      addTearDown(fallback.dispose);
      await fallback.connect();
      await expectLater(
        fallback.writeGuarded(
          '180f',
          '2a19',
          Uint8List.fromList([0x17]),
          beforeDispatch: () {},
        ),
        throwsA(isA<UnsupportedError>()),
        reason: 'ADMISSION_UNSUPPORTED_GUARDED_WRITE_FAILS_CLOSED',
      );
      expect(unguarded.writes, 0);
    },
  );
}
